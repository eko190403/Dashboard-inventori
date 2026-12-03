-- Owner-only account management.
-- Listing and role changes run here with security definer; creating accounts
-- needs the Auth admin API and is handled by the create-user Edge Function.

create or replace function public.list_users()
returns table (
  user_id uuid,
  email text,
  role text,
  created_at timestamptz,
  last_sign_in_at timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $function$
begin
  if not public.is_owner() then
    raise exception 'Hanya owner yang dapat melihat daftar akun.'
      using errcode = '42501';
  end if;

  return query
    select u.id, u.email::text, r.role, u.created_at, u.last_sign_in_at
    from auth.users u
    join public.user_roles r on r.user_id = u.id
    order by r.role, u.email;
end;
$function$;

create or replace function public.set_user_role(p_user_id uuid, p_role text)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $function$
begin
  if not public.is_owner() then
    raise exception 'Hanya owner yang dapat mengubah peran akun.'
      using errcode = '42501';
  end if;

  if p_role not in ('owner', 'viewer') then
    raise exception 'Peran harus owner atau viewer.' using errcode = '22023';
  end if;

  if p_user_id = (select auth.uid()) then
    raise exception 'Anda tidak dapat mengubah peran akun sendiri.'
      using errcode = '42501';
  end if;

  -- Serialize role changes so two owners cannot demote each other at once.
  lock table public.user_roles in share row exclusive mode;

  update public.user_roles
  set role = p_role
  where user_id = p_user_id;

  if not found then
    raise exception 'Akun tidak ditemukan.' using errcode = 'P0002';
  end if;

  if not exists (select 1 from public.user_roles where role = 'owner') then
    raise exception 'Minimal harus ada satu owner.' using errcode = '23514';
  end if;
end;
$function$;

revoke all on function public.list_users() from public, anon;
grant execute on function public.list_users() to authenticated;
revoke all on function public.set_user_role(uuid, text) from public, anon;
grant execute on function public.set_user_role(uuid, text) to authenticated;
