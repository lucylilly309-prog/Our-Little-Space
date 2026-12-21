-- Our Little Space v2 — no sign-in edition, with photos / videos / voice notes and long-distance features.
-- Run the WHOLE script in Supabase SQL Editor on a NEW project (it replaces the earlier tables and functions).
-- A random per-device member token authorizes access; only its SHA-256 hash is stored.

create extension if not exists pgcrypto with schema extensions;

drop function if exists public.create_couple_room(text) cascade;
drop function if exists public.create_couple_room(text,text) cascade;
drop function if exists public.join_couple_room(text,text) cascade;
drop function if exists public.join_couple_room(text,text,text) cascade;
drop function if exists public.get_couple_room(uuid,text) cascade;
drop function if exists public.couple_state(uuid,text,text) cascade;
drop function if exists public.set_my_status(uuid,text,text,text,double precision,double precision) cascade;
drop function if exists public.set_room_dates(uuid,text,date,date,text) cascade;
drop function if exists public.get_couple_messages(uuid,text) cascade;
drop function if exists public.get_couple_messages(uuid,text,timestamptz) cascade;
drop function if exists public.send_couple_message(uuid,text,text) cascade;
drop function if exists public.send_couple_message(uuid,text,text,text,text,text,integer) cascade;
drop function if exists public.get_couple_meta(uuid,text,boolean,boolean) cascade;
drop function if exists public.react_message(uuid,text,uuid,text) cascade;
drop function if exists public.delete_message(uuid,text,uuid) cascade;
drop function if exists public.get_daily(uuid,text) cascade;
drop function if exists public.answer_daily(uuid,text,text) cascade;
drop function if exists public.list_wishes(uuid,text) cascade;
drop function if exists public.add_wish(uuid,text,text) cascade;
drop function if exists public.toggle_wish(uuid,text,uuid) cascade;
drop function if exists public.delete_wish(uuid,text,uuid) cascade;
drop function if exists public.send_couple_message(uuid,text,text,text,text,text,integer,uuid) cascade;
drop function if exists public.recover_access(text) cascade;
drop function if exists public.new_recovery_code(uuid,text) cascade;
drop function if exists public._issue_recovery(uuid) cascade;
drop function if exists public.storage_room_ok(text) cascade;
drop function if exists public._member_id(uuid,text) cascade;
drop table if exists public.wishes cascade;
drop table if exists public.daily_answers cascade;
drop table if exists public.message_reactions cascade;
drop table if exists public.messages cascade;
drop table if exists public.room_members cascade;
drop table if exists public.couple_rooms cascade;

create table public.couple_rooms (
  id uuid primary key default gen_random_uuid(),
  invite_code text not null unique,
  invite_used_at timestamptz,
  together_since date,
  next_meet_at date,
  next_meet_label text check (char_length(next_meet_label) <= 60),
  created_at timestamptz not null default now()
);
create table public.room_members (
  id uuid primary key default gen_random_uuid(),
  room_id uuid not null references public.couple_rooms(id) on delete cascade,
  display_name text not null check (char_length(display_name) between 1 and 24),
  token_hash text not null unique,
  recovery_hash text unique,
  timezone text check (char_length(timezone) <= 64),
  last_seen_at timestamptz,
  last_read_at timestamptz,
  typing_at timestamptz,
  status_emoji text check (char_length(status_emoji) <= 8),
  status_text text check (char_length(status_text) <= 60),
  lat double precision check (lat between -90 and 90),
  lng double precision check (lng between -180 and 180),
  created_at timestamptz not null default now()
);
create index room_members_room_idx on public.room_members(room_id);
create table public.messages (
  id uuid primary key default gen_random_uuid(),
  room_id uuid not null references public.couple_rooms(id) on delete cascade,
  sender_member_id uuid not null references public.room_members(id) on delete cascade,
  kind text not null default 'text' check (kind in ('text','image','video','audio','nudge')),
  body text not null default '' check (char_length(body) <= 2000),
  media_path text,
  media_type text,
  duration_ms integer check (duration_ms is null or duration_ms between 0 and 3600000),
  reply_to uuid references public.messages(id) on delete set null,
  deleted_at timestamptz,
  created_at timestamptz not null default now(),
  check ((kind in ('text','nudge') and media_path is null) or (kind in ('image','video','audio') and media_path is not null))
);
create index messages_room_created_idx on public.messages(room_id,created_at);

create table public.message_reactions (
  message_id uuid not null references public.messages(id) on delete cascade,
  room_id uuid not null references public.couple_rooms(id) on delete cascade,
  member_id uuid not null references public.room_members(id) on delete cascade,
  emoji text not null check (char_length(emoji) between 1 and 8),
  created_at timestamptz not null default now(),
  primary key (message_id, member_id)
);
create index message_reactions_room_idx on public.message_reactions(room_id);
create table public.daily_answers (
  room_id uuid not null references public.couple_rooms(id) on delete cascade,
  day date not null,
  member_id uuid not null references public.room_members(id) on delete cascade,
  answer text not null check (char_length(answer) between 1 and 500),
  created_at timestamptz not null default now(),
  primary key (room_id, day, member_id)
);
create table public.wishes (
  id uuid primary key default gen_random_uuid(),
  room_id uuid not null references public.couple_rooms(id) on delete cascade,
  body text not null check (char_length(body) between 1 and 120),
  done boolean not null default false,
  created_by uuid references public.room_members(id) on delete set null,
  created_at timestamptz not null default now()
);
create index wishes_room_idx on public.wishes(room_id);

alter table public.couple_rooms enable row level security;
alter table public.room_members enable row level security;
alter table public.messages enable row level security;
alter table public.message_reactions enable row level security;
alter table public.daily_answers enable row level security;
alter table public.wishes enable row level security;
revoke all on public.couple_rooms, public.room_members, public.messages, public.message_reactions, public.daily_answers, public.wishes from anon, authenticated;

-- ---------- helpers ----------
create function public._member_id(p_room uuid, p_token text) returns uuid
language sql stable security definer set search_path = public, extensions, pg_temp as $$
  select id from public.room_members
  where room_id = p_room and token_hash = encode(extensions.digest(coalesce(p_token,''),'sha256'),'hex');
$$;
revoke all on function public._member_id(uuid,text) from public, anon, authenticated;


-- Recovery codes: XXXX-XXXX-XXXX-XXXX (80 bits). Only the hash is stored; a new code replaces the old one.
create function public._issue_recovery(p_member uuid) returns text
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare v_alpha text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'; v_bytes bytea := extensions.gen_random_bytes(16); v_code text := ''; i int;
begin
  for i in 0..15 loop
    v_code := v_code || substr(v_alpha, (get_byte(v_bytes,i) % 32) + 1, 1);
    if i in (3,7,11) then v_code := v_code || '-'; end if;
  end loop;
  update public.room_members set recovery_hash = encode(extensions.digest(replace(v_code,'-',''),'sha256'),'hex') where id = p_member;
  return v_code;
end; $$;
revoke all on function public._issue_recovery(uuid) from public, anon, authenticated;

-- ---------- rooms ----------
create function public.create_couple_room(p_display_name text, p_timezone text default null)
returns jsonb language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare v_room uuid; v_member uuid; v_code text; v_token text;
begin
  if char_length(trim(coalesce(p_display_name,''))) not between 1 and 24 then raise exception 'Nickname must be 1–24 characters.'; end if;
  v_code := upper(encode(extensions.gen_random_bytes(8),'hex'));
  v_token := encode(extensions.gen_random_bytes(32),'hex');
  insert into public.couple_rooms(invite_code) values(v_code) returning id into v_room;
  insert into public.room_members(room_id,display_name,token_hash,timezone,last_seen_at)
    values(v_room,trim(p_display_name),encode(extensions.digest(v_token,'sha256'),'hex'),left(p_timezone,64),now()) returning id into v_member;
  return jsonb_build_object('room_id',v_room,'member_id',v_member,'member_token',v_token,'invite_code',v_code,'recovery_code',public._issue_recovery(v_member));
end; $$;

create function public.join_couple_room(p_invite_code text, p_display_name text, p_timezone text default null)
returns jsonb language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare v_room uuid; v_member uuid; v_token text; v_count integer;
begin
  if char_length(trim(coalesce(p_display_name,''))) not between 1 and 24 then raise exception 'Nickname must be 1–24 characters.'; end if;
  select id into v_room from public.couple_rooms where invite_code=upper(trim(p_invite_code)) and invite_used_at is null for update;
  if v_room is null then raise exception 'Invitation code not found or already used.'; end if;
  select count(*) into v_count from public.room_members where room_id=v_room;
  if v_count >= 2 then raise exception 'This little space already has two people.'; end if;
  v_token := encode(extensions.gen_random_bytes(32),'hex');
  insert into public.room_members(room_id,display_name,token_hash,timezone,last_seen_at)
    values(v_room,trim(p_display_name),encode(extensions.digest(v_token,'sha256'),'hex'),left(p_timezone,64),now()) returning id into v_member;
  update public.couple_rooms set invite_used_at=now() where id=v_room;
  return jsonb_build_object('room_id',v_room,'member_id',v_member,'member_token',v_token,'recovery_code',public._issue_recovery(v_member));
end; $$;

-- Heartbeat + state: records "last seen" for me and returns everything the UI needs about both of us.
create function public.couple_state(p_room_id uuid, p_member_token text, p_timezone text default null)
returns jsonb language plpgsql volatile security definer set search_path = public, extensions, pg_temp as $$
declare v_me public.room_members%rowtype; v_p public.room_members%rowtype; v_r public.couple_rooms%rowtype;
begin
  select * into v_me from public.room_members where id = public._member_id(p_room_id,p_member_token);
  if v_me.id is null then raise exception 'This device is not authorized for that room.'; end if;
  update public.room_members set last_seen_at = now(), timezone = coalesce(left(p_timezone,64), timezone) where id = v_me.id
    returning * into v_me;
  select * into v_p from public.room_members where room_id=p_room_id and id<>v_me.id limit 1;
  select * into v_r from public.couple_rooms where id=p_room_id;
  return jsonb_build_object(
    'invite_code', case when v_r.invite_used_at is null then v_r.invite_code end,
    'together_since', v_r.together_since, 'next_meet_at', v_r.next_meet_at, 'next_meet_label', v_r.next_meet_label,
    'server_time', now(),
    'me', jsonb_build_object('name',v_me.display_name,'timezone',v_me.timezone,'status_emoji',v_me.status_emoji,'status_text',v_me.status_text,'lat',v_me.lat,'lng',v_me.lng),
    'partner', case when v_p.id is null then null else jsonb_build_object('name',v_p.display_name,'timezone',v_p.timezone,'last_seen_at',v_p.last_seen_at,'status_emoji',v_p.status_emoji,'status_text',v_p.status_text,'lat',v_p.lat,'lng',v_p.lng) end
  );
end; $$;

create function public.set_my_status(p_room_id uuid, p_member_token text, p_emoji text, p_text text, p_lat double precision default null, p_lng double precision default null)
returns void language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare v_me uuid;
begin
  v_me := public._member_id(p_room_id,p_member_token);
  if v_me is null then raise exception 'This device is not authorized for that room.'; end if;
  update public.room_members set status_emoji=nullif(left(trim(coalesce(p_emoji,'')),8),''), status_text=nullif(left(trim(coalesce(p_text,'')),60),''),
    lat=round(p_lat::numeric,1)::double precision, lng=round(p_lng::numeric,1)::double precision  -- ~11 km precision, on purpose
  where id=v_me;
end; $$;

create function public.set_room_dates(p_room_id uuid, p_member_token text, p_together_since date, p_next_meet_at date, p_next_meet_label text)
returns void language plpgsql security definer set search_path = public, extensions, pg_temp as $$
begin
  if public._member_id(p_room_id,p_member_token) is null then raise exception 'This device is not authorized for that room.'; end if;
  update public.couple_rooms set together_since=p_together_since, next_meet_at=p_next_meet_at, next_meet_label=nullif(left(trim(coalesce(p_next_meet_label,'')),60),'')
  where id=p_room_id;
end; $$;

-- Lost device? Trade the recovery code for a fresh device token (the old token stops working) and a new recovery code.
create function public.recover_access(p_recovery_code text)
returns jsonb language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare v_m public.room_members%rowtype; v_token text;
begin
  select * into v_m from public.room_members
    where recovery_hash = encode(extensions.digest(regexp_replace(upper(coalesce(p_recovery_code,'')),'[^A-Z0-9]','','g'),'sha256'),'hex');
  if v_m.id is null then raise exception 'Recovery code not found.'; end if;
  v_token := encode(extensions.gen_random_bytes(32),'hex');
  update public.room_members set token_hash = encode(extensions.digest(v_token,'sha256'),'hex') where id = v_m.id;
  return jsonb_build_object('room_id',v_m.room_id,'member_id',v_m.id,'member_token',v_token,'display_name',v_m.display_name,'recovery_code',public._issue_recovery(v_m.id));
end; $$;

create function public.new_recovery_code(p_room_id uuid, p_member_token text) returns text
language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare v_me uuid := public._member_id(p_room_id,p_member_token);
begin
  if v_me is null then raise exception 'This device is not authorized for that room.'; end if;
  return public._issue_recovery(v_me);
end; $$;

-- ---------- messages ----------
-- p_after is null: newest 300 messages. Otherwise: only messages newer than p_after. Unsent messages are never returned.
create function public.get_couple_messages(p_room_id uuid, p_member_token text, p_after timestamptz default null)
returns table(id uuid, sender_member_id uuid, sender_name text, kind text, body text, media_path text, media_type text, duration_ms integer, reply_to uuid, created_at timestamptz)
language plpgsql stable security definer set search_path = public, extensions, pg_temp as $$
begin
  if public._member_id(p_room_id,p_member_token) is null then raise exception 'This device is not authorized for that room.'; end if;
  return query select t.id,t.sender_member_id,t.display_name,t.kind,t.body,t.media_path,t.media_type,t.duration_ms,t.reply_to,t.created_at from (
    select m.id,m.sender_member_id,rm.display_name,m.kind,m.body,m.media_path,m.media_type,m.duration_ms,m.reply_to,m.created_at
    from public.messages m join public.room_members rm on rm.id=m.sender_member_id
    where m.room_id=p_room_id and m.deleted_at is null and (p_after is null or m.created_at > p_after)
    order by m.created_at desc limit 300) t order by t.created_at asc;
end; $$;

create function public.send_couple_message(p_room_id uuid, p_member_token text, p_body text default '', p_kind text default 'text', p_media_path text default null, p_media_type text default null, p_duration_ms integer default null, p_reply_to uuid default null)
returns uuid language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare v_member uuid; v_message uuid; v_body text := trim(coalesce(p_body,'')); v_reply uuid;
begin
  v_member := public._member_id(p_room_id,p_member_token);
  if v_member is null then raise exception 'This device is not authorized for that room.'; end if;
  if p_kind not in ('text','image','video','audio','nudge') then raise exception 'Unknown message type.'; end if;
  if char_length(v_body) > 2000 then raise exception 'Message must be at most 2000 characters.'; end if;
  if p_kind = 'text' and v_body = '' then raise exception 'Message cannot be empty.'; end if;
  if p_kind = 'nudge' and v_body = '' then v_body := 'thinking of you'; end if;
  if p_kind in ('image','video','audio') and (p_media_path is null or p_media_path not like p_room_id::text || '/%') then raise exception 'Invalid media file.'; end if;
  select id into v_reply from public.messages where id = p_reply_to and room_id = p_room_id;
  insert into public.messages(room_id,sender_member_id,kind,body,media_path,media_type,duration_ms,reply_to)
    values(p_room_id,v_member,p_kind,v_body,case when p_kind in ('image','video','audio') then p_media_path end,left(p_media_type,80),p_duration_ms,v_reply)
    returning id into v_message;
  update public.room_members set typing_at = null, last_read_at = now() where id = v_member;
  return v_message;
end; $$;

-- Poll for the "live" parts: reactions, unsent messages, partner's read time and typing. Optionally marks me as reading / typing.
create function public.get_couple_meta(p_room_id uuid, p_member_token text, p_read boolean default false, p_typing boolean default false)
returns jsonb language plpgsql volatile security definer set search_path = public, extensions, pg_temp as $$
declare v_me uuid; v_p public.room_members%rowtype;
begin
  v_me := public._member_id(p_room_id,p_member_token);
  if v_me is null then raise exception 'This device is not authorized for that room.'; end if;
  if p_read then update public.room_members set last_read_at = now() where id = v_me; end if;
  if p_typing then update public.room_members set typing_at = now() where id = v_me; end if;
  select * into v_p from public.room_members where room_id = p_room_id and id <> v_me limit 1;
  return jsonb_build_object(
    'server_time', now(),
    'partner_read_at', v_p.last_read_at,
    'partner_typing', coalesce(v_p.typing_at > now() - interval '6 seconds', false),
    'reactions', coalesce((select jsonb_agg(jsonb_build_object('m',message_id,'u',member_id,'e',emoji)) from public.message_reactions where room_id = p_room_id), '[]'::jsonb),
    'deleted', coalesce((select jsonb_agg(id) from (select id from public.messages where room_id = p_room_id and deleted_at is not null order by deleted_at desc limit 200) d), '[]'::jsonb)
  );
end; $$;

-- Tap the same emoji again to remove it; a different emoji replaces yours.
create function public.react_message(p_room_id uuid, p_member_token text, p_message_id uuid, p_emoji text)
returns void language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare v_me uuid; v_old text; v_e text := left(trim(coalesce(p_emoji,'')),8);
begin
  v_me := public._member_id(p_room_id,p_member_token);
  if v_me is null then raise exception 'This device is not authorized for that room.'; end if;
  if v_e = '' then raise exception 'Pick an emoji.'; end if;
  if not exists (select 1 from public.messages where id = p_message_id and room_id = p_room_id and deleted_at is null) then raise exception 'Message not found.'; end if;
  select emoji into v_old from public.message_reactions where message_id = p_message_id and member_id = v_me;
  if v_old = v_e then delete from public.message_reactions where message_id = p_message_id and member_id = v_me;
  else insert into public.message_reactions(message_id,room_id,member_id,emoji) values(p_message_id,p_room_id,v_me,v_e)
       on conflict (message_id,member_id) do update set emoji = excluded.emoji, created_at = now();
  end if;
end; $$;

-- Unsend: only your own messages. (Photos/videos/voice files stay in storage but are no longer shown.)
create function public.delete_message(p_room_id uuid, p_member_token text, p_message_id uuid)
returns void language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare v_me uuid;
begin
  v_me := public._member_id(p_room_id,p_member_token);
  if v_me is null then raise exception 'This device is not authorized for that room.'; end if;
  update public.messages set deleted_at = now(), body = '' where id = p_message_id and room_id = p_room_id and sender_member_id = v_me;
  delete from public.message_reactions where message_id = p_message_id;
end; $$;

-- Question of the day: you see your person's answer only after you answered too.
create function public.get_daily(p_room_id uuid, p_member_token text)
returns jsonb language plpgsql stable security definer set search_path = public, extensions, pg_temp as $$
declare v_me uuid; v_day date := (now() at time zone 'utc')::date; v_mine text; v_part text; v_has boolean;
begin
  v_me := public._member_id(p_room_id,p_member_token);
  if v_me is null then raise exception 'This device is not authorized for that room.'; end if;
  select answer into v_mine from public.daily_answers where room_id = p_room_id and day = v_day and member_id = v_me;
  select exists(select 1 from public.daily_answers where room_id = p_room_id and day = v_day and member_id <> v_me) into v_has;
  if v_mine is not null then select answer into v_part from public.daily_answers where room_id = p_room_id and day = v_day and member_id <> v_me; end if;
  return jsonb_build_object('day', v_day, 'mine', v_mine, 'partner', v_part, 'partner_answered', v_has);
end; $$;

create function public.answer_daily(p_room_id uuid, p_member_token text, p_answer text)
returns void language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare v_me uuid;
begin
  v_me := public._member_id(p_room_id,p_member_token);
  if v_me is null then raise exception 'This device is not authorized for that room.'; end if;
  if char_length(trim(coalesce(p_answer,''))) not between 1 and 500 then raise exception 'Answer must be 1–500 characters.'; end if;
  insert into public.daily_answers(room_id,day,member_id,answer) values(p_room_id,(now() at time zone 'utc')::date,v_me,trim(p_answer))
    on conflict (room_id,day,member_id) do update set answer = excluded.answer;
end; $$;

-- Shared bucket list
create function public.list_wishes(p_room_id uuid, p_member_token text)
returns jsonb language plpgsql stable security definer set search_path = public, extensions, pg_temp as $$
begin
  if public._member_id(p_room_id,p_member_token) is null then raise exception 'This device is not authorized for that room.'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id',w.id,'body',w.body,'done',w.done,'by',rm.display_name) order by w.done, w.created_at)
    from public.wishes w left join public.room_members rm on rm.id = w.created_by where w.room_id = p_room_id), '[]'::jsonb);
end; $$;

create function public.add_wish(p_room_id uuid, p_member_token text, p_body text)
returns uuid language plpgsql security definer set search_path = public, extensions, pg_temp as $$
declare v_me uuid; v_id uuid;
begin
  v_me := public._member_id(p_room_id,p_member_token);
  if v_me is null then raise exception 'This device is not authorized for that room.'; end if;
  if char_length(trim(coalesce(p_body,''))) not between 1 and 120 then raise exception 'A wish must be 1–120 characters.'; end if;
  if (select count(*) from public.wishes where room_id = p_room_id) >= 100 then raise exception 'Your list is full (100 wishes) — tick some off first!'; end if;
  insert into public.wishes(room_id,body,created_by) values(p_room_id,trim(p_body),v_me) returning id into v_id;
  return v_id;
end; $$;

create function public.toggle_wish(p_room_id uuid, p_member_token text, p_wish_id uuid)
returns void language plpgsql security definer set search_path = public, extensions, pg_temp as $$
begin
  if public._member_id(p_room_id,p_member_token) is null then raise exception 'This device is not authorized for that room.'; end if;
  update public.wishes set done = not done where id = p_wish_id and room_id = p_room_id;
end; $$;

create function public.delete_wish(p_room_id uuid, p_member_token text, p_wish_id uuid)
returns void language plpgsql security definer set search_path = public, extensions, pg_temp as $$
begin
  if public._member_id(p_room_id,p_member_token) is null then raise exception 'This device is not authorized for that room.'; end if;
  delete from public.wishes where id = p_wish_id and room_id = p_room_id;
end; $$;

-- ---------- private media storage ----------
-- Files live at  <room_id>/<random>.<ext>. The browser sends its member token in the "x-member-token"
-- header; the storage policy only allows access to a room's folder when that token belongs to the room.
create function public.storage_room_ok(p_path text) returns boolean
language plpgsql stable security definer set search_path = public, extensions, pg_temp as $$
declare v_room uuid; v_tok text;
begin
  begin v_room := ((string_to_array(p_path,'/'))[1])::uuid; exception when others then return false; end;
  begin v_tok := coalesce((current_setting('request.headers', true)::json) ->> 'x-member-token','');
  exception when others then return false; end;
  return exists (select 1 from public.room_members where room_id=v_room and token_hash=encode(extensions.digest(v_tok,'sha256'),'hex'));
end; $$;
revoke all on function public.storage_room_ok(text) from public;
grant execute on function public.storage_room_ok(text) to anon, authenticated;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('couple-media','couple-media',false,52428800,array['image/*','video/*','audio/*'])
on conflict (id) do update set public=false, file_size_limit=52428800, allowed_mime_types=array['image/*','video/*','audio/*'];

drop policy if exists "couple media read" on storage.objects;
drop policy if exists "couple media upload" on storage.objects;
create policy "couple media read" on storage.objects for select to anon, authenticated
  using (bucket_id = 'couple-media' and public.storage_room_ok(name));
create policy "couple media upload" on storage.objects for insert to anon, authenticated
  with check (bucket_id = 'couple-media' and public.storage_room_ok(name));

-- ---------- grants ----------
revoke all on function public.create_couple_room(text,text) from public;
revoke all on function public.join_couple_room(text,text,text) from public;
revoke all on function public.couple_state(uuid,text,text) from public;
revoke all on function public.set_my_status(uuid,text,text,text,double precision,double precision) from public;
revoke all on function public.set_room_dates(uuid,text,date,date,text) from public;
revoke all on function public.recover_access(text) from public;
revoke all on function public.new_recovery_code(uuid,text) from public;
revoke all on function public.get_couple_messages(uuid,text,timestamptz) from public;
revoke all on function public.send_couple_message(uuid,text,text,text,text,text,integer,uuid) from public;
grant execute on function public.create_couple_room(text,text) to anon, authenticated;
grant execute on function public.join_couple_room(text,text,text) to anon, authenticated;
grant execute on function public.couple_state(uuid,text,text) to anon, authenticated;
grant execute on function public.set_my_status(uuid,text,text,text,double precision,double precision) to anon, authenticated;
grant execute on function public.set_room_dates(uuid,text,date,date,text) to anon, authenticated;
grant execute on function public.recover_access(text) to anon, authenticated;
grant execute on function public.new_recovery_code(uuid,text) to anon, authenticated;
grant execute on function public.get_couple_messages(uuid,text,timestamptz) to anon, authenticated;
grant execute on function public.send_couple_message(uuid,text,text,text,text,text,integer,uuid) to anon, authenticated;

revoke all on function public.get_couple_meta(uuid,text,boolean,boolean) from public;
grant execute on function public.get_couple_meta(uuid,text,boolean,boolean) to anon, authenticated;
revoke all on function public.react_message(uuid,text,uuid,text) from public;
grant execute on function public.react_message(uuid,text,uuid,text) to anon, authenticated;
revoke all on function public.delete_message(uuid,text,uuid) from public;
grant execute on function public.delete_message(uuid,text,uuid) to anon, authenticated;
revoke all on function public.get_daily(uuid,text) from public;
grant execute on function public.get_daily(uuid,text) to anon, authenticated;
revoke all on function public.answer_daily(uuid,text,text) from public;
grant execute on function public.answer_daily(uuid,text,text) to anon, authenticated;
revoke all on function public.list_wishes(uuid,text) from public;
grant execute on function public.list_wishes(uuid,text) to anon, authenticated;
revoke all on function public.add_wish(uuid,text,text) from public;
grant execute on function public.add_wish(uuid,text,text) to anon, authenticated;
revoke all on function public.toggle_wish(uuid,text,uuid) from public;
grant execute on function public.toggle_wish(uuid,text,uuid) to anon, authenticated;
revoke all on function public.delete_wish(uuid,text,uuid) from public;
grant execute on function public.delete_wish(uuid,text,uuid) to anon, authenticated;

-- Make the API pick up the new functions immediately.
notify pgrst, 'reload schema';
