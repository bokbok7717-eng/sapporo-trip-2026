begin;
create table if not exists sapporo_private.slot_attachments (
  slot_id text primary key references public.sapporo_slots (id) on delete cascade,
  signed_url text not null
);
alter table sapporo_private.slot_attachments enable row level security;
revoke all on sapporo_private.slot_attachments from public, anon, authenticated;

create or replace function public.sapporo_read_attachment(share_key text, requested_slot text)
returns text language plpgsql stable security definer set search_path = '' as $$
begin
  perform sapporo_private.require_share_key(share_key);
  return (select a.signed_url from sapporo_private.slot_attachments a where a.slot_id = requested_slot);
end;
$$;

revoke all on function public.sapporo_read_attachment(text,text) from public, anon, authenticated;
grant execute on function public.sapporo_read_attachment(text,text) to anon;
commit;
notify pgrst, 'reload schema';
