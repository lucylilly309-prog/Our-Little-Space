-- Our Little Space: UPGRADE to v3 (keeps all existing rooms, messages and files).
-- Run this ONCE in Supabase SQL Editor if your project already runs v2.
-- (A brand-new project should run supabase-schema.sql instead.)

alter table public.room_members add column if not exists last_read_at timestamptz;
alter table public.room_members add column if not exists typing_at timestamptz;
alter table public.messages add column if not exists reply_to uuid references public.messages(id) on delete set null;
alter table public.messages add column if not exists deleted_at timestamptz;

create table if not exists public.message_reactions (
  message_id uuid not null references public.messages(id) on delete cascade,
  room_id uuid not null references public.couple_rooms(id) on delete cascade,
  member_id uuid not null references public.room_members(id) on delete cascade,
  emoji text not null check (char_length(emoji) between 1 and 8),
  created_at timestamptz not null default now(),
  primary key (message_id, member_id)
);
create index if not exists message_reactions_room_idx on public.message_reactions(room_id);
create table if not exists public.daily_answers (
  room_id uuid not null references public.couple_rooms(id) on delete cascade,
  day date not null,
  member_id uuid not null references public.room_members(id) on delete cascade,
  answer text not null check (char_length(answer) between 1 and 500),
  created_at timestamptz not null default now(),
  primary key (room_id, day, member_id)
);
create table if not exists public.wishes (
  id uuid primary key default gen_random_uuid(),
  room_id uuid not null references public.couple_rooms(id) on delete cascade,
  body text not null check (char_length(body) between 1 and 120),
  done boolean not null default false,
  created_by uuid references public.room_members(id) on delete set null,
  created_at timestamptz not null default now()
);
create index if not exists wishes_room_idx on public.wishes(room_id);

alter table public.message_reactions enable row level security;
alter table public.daily_answers enable row level security;
alter table public.wishes enable row level security;
revoke all on public.message_reactions, public.daily_answers, public.wishes from anon, authenticated;

-- these two change shape, so the old versions are replaced
drop function if exists public.get_couple_messages(uuid,text,timestamptz);
drop function if exists public.send_couple_message(uuid,text,text,text,text,text,integer);
drop function if exists public.send_couple_message(uuid,text,text,text,text,text,integer,uuid);
drop function if exists public.get_couple_meta(uuid,text,boolean,boolean);
drop function if exists public.react_message(uuid,text,uuid,text);
drop function if exists public.delete_message(uuid,text,uuid);
drop function if exists public.get_daily(uuid,text);
drop function if exists public.answer_daily(uuid,text,text);
drop function if exists public.list_wishes(uuid,text);
drop function if exists public.add_wish(uuid,text,text);
drop function if exists public.toggle_wish(uuid,text,uuid);
drop function if exists public.delete_wish(uuid,text,uuid);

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


revoke all on function public.get_couple_messages(uuid,text,timestamptz) from public;
grant execute on function public.get_couple_messages(uuid,text,timestamptz) to anon, authenticated;
revoke all on function public.send_couple_message(uuid,text,text,text,text,text,integer,uuid) from public;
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


notify pgrst, 'reload schema';
