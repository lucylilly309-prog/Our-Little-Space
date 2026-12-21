
-- ---------- shared couple extras (additive migration; preserves existing rooms/messages) ----------
create table if not exists public.room_features (
  id uuid primary key default gen_random_uuid(),
  room_id uuid not null references public.couple_rooms(id) on delete cascade,
  created_by uuid not null references public.room_members(id) on delete cascade,
  feature text not null check (feature in ('question','letter','wish','date')),
  payload jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists room_features_room_created_idx on public.room_features(room_id, created_at desc);
alter table public.room_features enable row level security;
revoke all on public.room_features from anon, authenticated;

create or replace function public.get_room_features(p_room_id uuid, p_member_token text)
returns table(id uuid, created_by uuid, creator_name text, feature text, payload jsonb, created_at timestamptz)
language plpgsql stable security definer set search_path = public, extensions, pg_temp as $$
begin
  if public._member_id(p_room_id,p_member_token) is null then raise exception 'This device is not authorized for that room.'; end if;
  return query select f.id,f.created_by,m.display_name,f.feature,f.payload,f.created_at
    from public.room_features f join public.room_members m on m.id=f.created_by
    where f.room_id=p_room_id order by f.created_at desc limit 250;
end; $$;

create or replace function public.save_room_feature(p_room_id uuid, p_member_token text, p_feature text, p_payload jsonb)
returns uuid language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare v_member uuid; v_id uuid;
begin
  v_member := public._member_id(p_room_id,p_member_token);
  if v_member is null then raise exception 'This device is not authorized for that room.'; end if;
  if p_feature not in ('question','letter','wish','date') then raise exception 'Unknown feature.'; end if;
  if jsonb_typeof(coalesce(p_payload,'{}'::jsonb)) <> 'object' or length(p_payload::text) > 5000 then raise exception 'Invalid or too long content.'; end if;
  insert into public.room_features(room_id,created_by,feature,payload)
    values(p_room_id,v_member,p_feature,coalesce(p_payload,'{}'::jsonb)) returning id into v_id;
  return v_id;
end; $$;

create or replace function public.delete_room_feature(p_room_id uuid, p_member_token text, p_feature_id uuid)
returns boolean language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare v_member uuid; v_count integer;
begin
  v_member := public._member_id(p_room_id,p_member_token);
  if v_member is null then raise exception 'This device is not authorized for that room.'; end if;
  delete from public.room_features where id=p_feature_id and room_id=p_room_id and created_by=v_member;
  get diagnostics v_count = row_count;
  return v_count > 0;
end; $$;

revoke all on function public.get_room_features(uuid,text) from public;
revoke all on function public.save_room_feature(uuid,text,text,jsonb) from public;
revoke all on function public.delete_room_feature(uuid,text,uuid) from public;
grant execute on function public.get_room_features(uuid,text) to anon, authenticated;
grant execute on function public.save_room_feature(uuid,text,text,jsonb) to anon, authenticated;
grant execute on function public.delete_room_feature(uuid,text,uuid) to anon, authenticated;
