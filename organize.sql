begin;

alter table public.sapporo_slots add column if not exists manual_order integer;

create or replace function sapporo_private.clear_slot_order() returns trigger
language plpgsql set search_path = '' as $$
begin
  if (new.day_index, new.start_min) is distinct from (old.day_index, old.start_min) then
    new.manual_order := null;
  end if;
  return new;
end;
$$;
drop trigger if exists sapporo_clear_slot_order on public.sapporo_slots;
create trigger sapporo_clear_slot_order before update of day_index, start_min on public.sapporo_slots
for each row execute function sapporo_private.clear_slot_order();

create or replace function public.sapporo_read_shared(share_key text)
returns setof public.sapporo_slots
language plpgsql stable security definer set search_path = '' as $$
begin
  perform sapporo_private.require_share_key(share_key);
  return query select s.* from public.sapporo_slots s
  order by s.day_index,
    -- Place a new or retimed slot before the first manually placed later slot.
    coalesce(s.manual_order, (
      select min(r.manual_order) - 0.5 from public.sapporo_slots r
      where r.day_index = s.day_index and r.manual_order is not null
        and (coalesce(r.start_min, r.sort_min), r.sort_order, r.id)
          > (coalesce(s.start_min, s.sort_min), s.sort_order, s.id)
    ), 2147483647),
    coalesce(s.start_min, s.sort_min), s.sort_order, s.id;
end;
$$;

create or replace function public.sapporo_delete_slot(
  share_key text, slot_id text, expected_revision integer
) returns boolean language plpgsql security definer set search_path = '' as $$
begin
  perform sapporo_private.require_share_key(share_key);
  delete from public.sapporo_slots s where s.id = slot_id and s.revision = expected_revision;
  return found;
end;
$$;

create or replace function public.sapporo_order_day(
  share_key text, day_number integer, ordered_slots jsonb
) returns boolean language plpgsql security definer set search_path = '' as $$
declare
  natural_ids text[];
  submitted_ids text[];
begin
  perform sapporo_private.require_share_key(share_key);
  if day_number is null or day_number not between 0 and 3
    or jsonb_typeof(ordered_slots) is distinct from 'array' then return false; end if;

  -- Serialize with concurrent adds, deletes and edits before checking the snapshot.
  lock table public.sapporo_slots in share row exclusive mode;
  select array_agg(s.id order by coalesce(s.start_min, s.sort_min), s.sort_order, s.id)
    into natural_ids from public.sapporo_slots s where s.day_index = day_number;
  if coalesce(cardinality(natural_ids), 0) < 2
    or cardinality(natural_ids) <> jsonb_array_length(ordered_slots) then return false; end if;

  select array_agg(entry->>'id' order by position) into submitted_ids
    from jsonb_array_elements(ordered_slots) with ordinality as submitted(entry, position);
  if (select count(distinct id) from unnest(submitted_ids) as slot(id)) <> cardinality(natural_ids)
    or exists (
      select 1 from jsonb_array_elements(ordered_slots) as submitted(entry)
      where not exists (select 1 from public.sapporo_slots s where s.day_index = day_number
        and s.id = entry->>'id' and to_jsonb(s.revision) = entry->'revision')
    ) then return false; end if;

  update public.sapporo_slots s set manual_order = desired.rank
  from (
    select id, case when natural_ids <> submitted_ids then position::integer end as rank
    from unnest(submitted_ids) with ordinality as slots(id, position)
  ) desired
  where s.id = desired.id and s.manual_order is distinct from desired.rank;
  return true;
end;
$$;

revoke all on function public.sapporo_delete_slot(text,text,integer) from public, anon, authenticated;
revoke all on function public.sapporo_order_day(text,integer,jsonb) from public, anon, authenticated;
grant execute on function public.sapporo_delete_slot(text,text,integer) to anon;
grant execute on function public.sapporo_order_day(text,integer,jsonb) to anon;
commit;
notify pgrst, 'reload schema';
