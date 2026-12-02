create or replace function public.iso_week_start(p_iso_year integer, p_iso_week integer)
returns date
language sql
immutable
strict
set search_path = ''
as $function$
  select case
    when p_iso_year between 2000 and 2100 and p_iso_week between 1 and 53
    then pg_catalog.date_trunc(
      'week',
      pg_catalog.make_date(p_iso_year, 1, 4)::timestamp
    )::date + ((p_iso_week - 1) * 7)
    else null
  end;
$function$;

create table public.user_roles (
  user_id uuid primary key references auth.users(id) on delete restrict,
  role text not null check (role in ('owner', 'viewer')),
  created_at timestamptz not null default now()
);

create table public.week_slots (
  id uuid primary key default gen_random_uuid(),
  dataset text not null check (dataset in ('main', 'archive')),
  iso_year integer not null check (iso_year between 2000 and 2100),
  iso_week integer not null,
  color text not null check (color in ('Putih', 'Kuning', 'Abu')),
  created_by uuid not null references auth.users(id) on delete restrict,
  created_at timestamptz not null default now(),
  constraint week_slots_valid_iso_week check (
    iso_week between 1 and 53
    and public.iso_week_start(iso_year, iso_week) is not null
    and extract(isoyear from public.iso_week_start(iso_year, iso_week)) = iso_year
    and extract(week from public.iso_week_start(iso_year, iso_week)) = iso_week
  ),
  constraint week_slots_natural_key unique (dataset, iso_year, iso_week, color)
);

create table public.inventory_revisions (
  id uuid primary key default gen_random_uuid(),
  slot_id uuid not null references public.week_slots(id) on delete restrict,
  revision_no integer not null check (revision_no >= 1),
  opening_stock bigint not null check (opening_stock >= 0),
  incoming_amount bigint not null check (incoming_amount >= 0),
  reject_amount bigint not null check (reject_amount >= 0),
  planned_total bigint not null check (planned_total >= 0),
  planned_pg1 bigint check (planned_pg1 >= 0),
  planned_pg2 bigint check (planned_pg2 >= 0),
  change_reason text,
  created_by uuid not null references auth.users(id) on delete restrict,
  created_at timestamptz not null default now(),
  constraint inventory_revisions_unique_number unique (slot_id, revision_no),
  constraint inventory_revisions_reject_within_stock check (
    reject_amount <= opening_stock + incoming_amount
  ),
  constraint inventory_revisions_pg_pair check (
    (planned_pg1 is null) = (planned_pg2 is null)
    and (
      planned_pg1 is null
      or planned_pg1 + planned_pg2 = planned_total
    )
  ),
  constraint inventory_revisions_correction_reason check (
    revision_no = 1 or nullif(pg_catalog.btrim(change_reason), '') is not null
  )
);

create or replace function public.is_owner()
returns boolean
language sql
stable
security definer
set search_path = ''
as $function$
  select exists (
    select 1
    from public.user_roles
    where user_id = (select auth.uid())
      and role = 'owner'
  );
$function$;

revoke all on function public.iso_week_start(integer, integer) from public, anon;
grant execute on function public.iso_week_start(integer, integer) to authenticated;
revoke all on function public.is_owner() from public, anon;
grant execute on function public.is_owner() to authenticated;

alter table public.user_roles enable row level security;
alter table public.week_slots enable row level security;
alter table public.inventory_revisions enable row level security;

create policy user_roles_read_own
  on public.user_roles
  for select
  to authenticated
  using (user_id = (select auth.uid()));

create policy week_slots_read_authenticated
  on public.week_slots
  for select
  to authenticated
  using (true);

create policy inventory_revisions_read_authenticated
  on public.inventory_revisions
  for select
  to authenticated
  using (true);

revoke all on table public.user_roles, public.week_slots, public.inventory_revisions
  from anon, authenticated;
grant select on table public.user_roles, public.week_slots, public.inventory_revisions
  to authenticated;

create or replace function public.add_viewer_role_for_new_user()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  insert into public.user_roles (user_id, role)
  values (new.id, 'viewer')
  on conflict (user_id) do nothing;
  return new;
end;
$function$;

revoke all on function public.add_viewer_role_for_new_user() from public, anon, authenticated;

insert into public.user_roles (user_id, role)
select id, 'viewer'
from auth.users
on conflict (user_id) do nothing;

create trigger on_auth_user_created_add_viewer_role
  after insert on auth.users
  for each row execute function public.add_viewer_role_for_new_user();

create or replace function public.save_inventory_revision(
  p_dataset text,
  p_iso_year integer,
  p_iso_week integer,
  p_color text,
  p_expected_revision integer,
  p_opening_stock bigint,
  p_incoming_amount bigint,
  p_reject_amount bigint,
  p_planned_total bigint,
  p_planned_pg1 bigint,
  p_planned_pg2 bigint,
  p_change_reason text default null
)
returns table (slot_id uuid, revision_id uuid, revision_no integer)
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_slot_id uuid;
  v_revision_no integer;
  v_revision_id uuid;
begin
  if (select auth.uid()) is null or not public.is_owner() then
    raise exception 'Only an owner can save inventory data'
      using errcode = '42501';
  end if;

  if p_expected_revision is null or p_expected_revision < 0 then
    raise exception 'Expected revision must be zero or greater'
      using errcode = '22023';
  end if;

  insert into public.week_slots (dataset, iso_year, iso_week, color, created_by)
  values (p_dataset, p_iso_year, p_iso_week, p_color, (select auth.uid()))
  on conflict (dataset, iso_year, iso_week, color) do nothing;

  select ws.id
  into v_slot_id
  from public.week_slots as ws
  where ws.dataset = p_dataset
    and ws.iso_year = p_iso_year
    and ws.iso_week = p_iso_week
    and ws.color = p_color
  for update;

  if v_slot_id is null then
    raise exception 'Inventory slot could not be created'
      using errcode = '23503';
  end if;

  select coalesce(max(ir.revision_no), 0)
  into v_revision_no
  from public.inventory_revisions as ir
  where ir.slot_id = v_slot_id;

  if v_revision_no <> p_expected_revision then
    raise exception 'Inventory data changed. Refresh before saving a correction.'
      using errcode = '40001';
  end if;

  v_revision_no := v_revision_no + 1;

  insert into public.inventory_revisions (
    slot_id, revision_no, opening_stock, incoming_amount, reject_amount,
    planned_total, planned_pg1, planned_pg2, change_reason, created_by
  )
  values (
    v_slot_id, v_revision_no, p_opening_stock, p_incoming_amount, p_reject_amount,
    p_planned_total, p_planned_pg1, p_planned_pg2, p_change_reason, (select auth.uid())
  )
  returning id into v_revision_id;

  return query select v_slot_id, v_revision_id, v_revision_no;
end;
$function$;

revoke all on function public.save_inventory_revision(
  text, integer, integer, text, integer, bigint, bigint, bigint,
  bigint, bigint, bigint, text
) from public, anon, authenticated;
grant execute on function public.save_inventory_revision(
  text, integer, integer, text, integer, bigint, bigint, bigint,
  bigint, bigint, bigint, text
) to authenticated;

create view public.current_inventory
with (security_invoker = true)
as
select
  ws.id as slot_id,
  ws.dataset,
  ws.iso_year,
  ws.iso_week,
  ws.color,
  public.iso_week_start(ws.iso_year, ws.iso_week) as week_start,
  public.iso_week_start(ws.iso_year, ws.iso_week) + 6 as week_end,
  ir.id as revision_id,
  ir.revision_no,
  ir.opening_stock,
  ir.incoming_amount,
  ir.reject_amount,
  ir.planned_total,
  ir.planned_pg1,
  ir.planned_pg2,
  ir.change_reason,
  ir.created_by as last_changed_by,
  ir.created_at as last_changed_at,
  case when ir.id is not null then ir.opening_stock + ir.incoming_amount end as total_stock,
  case when ir.id is not null then ir.opening_stock + ir.incoming_amount - ir.reject_amount end as good_stock,
  case when ir.id is not null then greatest(
    ir.planned_total - (ir.opening_stock + ir.incoming_amount - ir.reject_amount),
    0
  ) end as new_netfoam,
  case when ir.id is not null then greatest(
    (ir.opening_stock + ir.incoming_amount - ir.reject_amount) - ir.planned_total,
    0
  ) end as reuse_saved
from public.week_slots as ws
left join lateral (
  select revisions.*
  from public.inventory_revisions as revisions
  where revisions.slot_id = ws.id
  order by revisions.revision_no desc
  limit 1
) as ir on true;

revoke all on table public.current_inventory from public, anon, authenticated;
grant select on table public.current_inventory to authenticated;

comment on table public.week_slots is
  'Scheduled dataset, ISO week, and color. Rows may exist before inventory data is entered.';
comment on table public.inventory_revisions is
  'Append-only snapshots. Corrections add a new revision and never overwrite prior values.';
comment on function public.save_inventory_revision(
  text, integer, integer, text, integer, bigint, bigint, bigint,
  bigint, bigint, bigint, text
) is
  'Owner-only atomic save. Creates or locks a week slot, checks the expected revision, and appends a snapshot.';

-- After inviting the initial owner, promote that account from the Supabase SQL editor:
-- update public.user_roles
-- set role = 'owner'
-- where user_id = (select id from auth.users where email = 'owner@example.com');
