begin;

alter table public.sapporo_slots drop constraint sapporo_slots_reservation_check;
alter table public.sapporo_slots add constraint sapporo_slots_reservation_check
  check (reservation in ('unknown', 'none', 'pending', 'available', 'confirmed', 'unavailable'));

create or replace function public.sapporo_save_plan(
  share_key text, slot_id text, expected_revision integer, day_number integer,
  starts integer, ends integer, new_title text, new_details text, new_place text,
  new_reservation text, is_tentative boolean
) returns boolean
language plpgsql security definer set search_path = '' as $$
declare
  clock_label text;
begin
  perform sapporo_private.require_share_key(share_key);
  if day_number is null or day_number not between 0 and 3
    or new_title is null or length(new_title)>120
    or new_details is null or length(new_details)>1200
    or new_place is null or length(new_place)>240
    or new_reservation is null or new_reservation not in ('pending','available','confirmed','unavailable')
    or is_tentative is null
    or (starts is not null and starts not between 0 and 1439)
    or (ends is not null and (starts is null or ends not between starts and 1439))
  then return false; end if;
  if starts is not null then
    clock_label := to_char(make_time(starts/60, starts%60, 0), 'HH24:MI');
    if ends is not null then
      clock_label := clock_label || '–' || to_char(make_time(ends/60, ends%60, 0), 'HH24:MI');
    end if;
  end if;
  if expected_revision is null then
    if slot_id is null or slot_id !~ '^user-[a-f0-9-]{36}$' or starts is null or btrim(new_title)='' then return false; end if;
    insert into public.sapporo_slots
      (id,day_index,sort_order,time_label,title,details,plan_label,reservation,editable,map_query,start_min,end_min,sort_min,tentative)
    values (slot_id,day_number,100,clock_label,new_title,new_details,'사용자 일정',new_reservation,true,nullif(new_place,''),starts,ends,starts,is_tentative)
    on conflict (id) do nothing;
    return found or exists (
      select 1 from public.sapporo_slots s where s.id=slot_id and s.revision=0
        and (s.day_index,s.start_min,s.end_min,s.title,s.details,coalesce(s.map_query,''),s.reservation,s.tentative)
          is not distinct from (day_number,starts,ends,new_title,new_details,new_place,new_reservation,is_tentative)
    );
  end if;
  update public.sapporo_slots s set
    day_index=day_number,
    time_label=case when (s.start_min,s.end_min) is not distinct from (starts,ends) then s.time_label
      else coalesce(clock_label,'시간 미정') end,
    sort_min=coalesce(starts,s.sort_min), start_min=starts, end_min=ends,
    title=new_title, details=new_details, map_query=nullif(new_place,''),
    map_origin=case when coalesce(s.map_query,'')=new_place then s.map_origin end,
    reservation=new_reservation, tentative=is_tentative
  where s.id=slot_id and s.revision=expected_revision;
  return found;
end;
$$;

commit;
