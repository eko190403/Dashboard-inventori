-- Draft vs permanent data.
-- "Simpan data" stores a draft that stays editable and deletable.
-- "Simpan permanen" locks the week: no further saves and no delete.
-- Existing rows start as drafts so the owner can review them before locking.

alter table public.week_slots
  add column locked_at timestamptz,
  add column locked_by uuid references auth.users(id) on delete restrict;

-- Draft edits no longer require a correction reason.
alter table public.inventory_revisions
  drop constraint inventory_revisions_correction_reason;

drop function public.save_inventory_revision(
  text, integer, integer, text, integer, bigint, bigint, bigint,
  bigint, bigint, bigint, text
);

create function public.save_inventory_revision(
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
  p_change_reason text default null,
  p_lock boolean default false
)
returns table (slot_id uuid, revision_id uuid, revision_no integer)
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_slot_id uuid;
  v_locked_at timestamptz;
  v_revision_no integer;
  v_revision_id uuid;
begin
  if (select auth.uid()) is null or not public.is_owner() then
    raise exception 'Hanya owner yang dapat menyimpan data.'
      using errcode = '42501';
  end if;

  if p_expected_revision is null or p_expected_revision < 0 then
    raise exception 'Expected revision must be zero or greater'
      using errcode = '22023';
  end if;

  insert into public.week_slots (dataset, iso_year, iso_week, color, created_by)
  values (p_dataset, p_iso_year, p_iso_week, p_color, (select auth.uid()))
  on conflict (dataset, iso_year, iso_week, color) do nothing;

  select ws.id, ws.locked_at
  into v_slot_id, v_locked_at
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

  if v_locked_at is not null then
    raise exception 'Data ini sudah disimpan permanen dan tidak dapat diubah.'
      using errcode = '42501';
  end if;

  select coalesce(max(ir.revision_no), 0)
  into v_revision_no
  from public.inventory_revisions as ir
  where ir.slot_id = v_slot_id;

  if v_revision_no <> p_expected_revision then
    raise exception 'Data sudah berubah. Muat ulang halaman sebelum menyimpan.'
      using errcode = '40001';
  end if;

  v_revision_no := v_revision_no + 1;

  insert into public.inventory_revisions (
    slot_id, revision_no, opening_stock, incoming_amount, reject_amount,
    planned_total, planned_pg1, planned_pg2, change_reason, created_by
  )
  values (
    v_slot_id, v_revision_no, p_opening_stock, p_incoming_amount, p_reject_amount,
    p_planned_total, p_planned_pg1, p_planned_pg2,
    nullif(pg_catalog.btrim(p_change_reason), ''), (select auth.uid())
  )
  returning id into v_revision_id;

  if p_lock then
    update public.week_slots
    set locked_at = now(), locked_by = (select auth.uid())
    where id = v_slot_id;
  end if;

  return query select v_slot_id, v_revision_id, v_revision_no;
end;
$function$;

revoke all on function public.save_inventory_revision(
  text, integer, integer, text, integer, bigint, bigint, bigint,
  bigint, bigint, bigint, text, boolean
) from public, anon, authenticated;
grant execute on function public.save_inventory_revision(
  text, integer, integer, text, integer, bigint, bigint, bigint,
  bigint, bigint, bigint, text, boolean
) to authenticated;

create or replace function public.delete_inventory_week(p_slot_id uuid)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $function$
declare
  v_locked_at timestamptz;
begin
  if (select auth.uid()) is null or not public.is_owner() then
    raise exception 'Hanya owner yang dapat menghapus data.'
      using errcode = '42501';
  end if;

  -- Lock the slot so a concurrent save cannot add a revision mid-delete.
  select locked_at into v_locked_at
  from public.week_slots where id = p_slot_id for update;
  if not found then
    raise exception 'Data tidak ditemukan. Muat ulang halaman.'
      using errcode = 'P0002';
  end if;

  if v_locked_at is not null then
    raise exception 'Data yang sudah disimpan permanen tidak dapat dihapus.'
      using errcode = '42501';
  end if;

  delete from public.inventory_revisions where slot_id = p_slot_id;
  delete from public.week_slots where id = p_slot_id;
end;
$function$;

-- Same view as before, with the lock columns appended.
create or replace view public.current_inventory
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
  ) end as reuse_saved,
  ws.locked_at,
  ws.locked_by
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
