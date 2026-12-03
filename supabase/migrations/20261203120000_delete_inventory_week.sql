-- Owner-only hard delete of one week slot and its entire revision history.
-- This cannot be undone.

create or replace function public.delete_inventory_week(p_slot_id uuid)
returns void
language plpgsql
volatile
security definer
set search_path = ''
as $function$
begin
  if (select auth.uid()) is null or not public.is_owner() then
    raise exception 'Hanya owner yang dapat menghapus data.'
      using errcode = '42501';
  end if;

  -- Lock the slot so a concurrent save cannot add a revision mid-delete.
  perform 1 from public.week_slots where id = p_slot_id for update;
  if not found then
    raise exception 'Data tidak ditemukan. Muat ulang halaman.'
      using errcode = 'P0002';
  end if;

  delete from public.inventory_revisions where slot_id = p_slot_id;
  delete from public.week_slots where id = p_slot_id;
end;
$function$;

revoke all on function public.delete_inventory_week(uuid) from public, anon;
grant execute on function public.delete_inventory_week(uuid) to authenticated;
