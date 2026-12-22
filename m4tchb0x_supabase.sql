-- ============================================================
-- M4TCHB0X : complete Supabase setup
-- Run the whole file in the SQL Editor. Safe to re-run, BUT it
-- DELETES all M4TCHB0X tables and match data first.
-- ============================================================
begin;

-- 0. RESET (including the earlier M4TCHB0X schema) -------------
drop function if exists public.join_room(text,text), public.sync(uuid,real,real,int),
  public.act(uuid,text,uuid,int), public.advance(text);
drop table if exists public.votes, public.round_actions, public.signs, public.positions,
  public.player_secrets, public.game_state, public.players, public.rooms cascade;
create schema if not exists private;

-- 1. TABLES ----------------------------------------------------
create table public.rooms (
  id uuid primary key default gen_random_uuid(),
  code text not null unique check (code ~ '^[A-Z2-9]{6}$'),
  host_id uuid not null,
  status text not null default 'lobby' check (status in ('lobby','playing','finished')),
  created_at timestamptz not null default now()
);
create table public.players (
  room_id uuid not null references public.rooms on delete cascade,
  user_id uuid not null,
  seat smallint not null check (seat between 1 and 4),
  display_name text not null check (char_length(display_name) between 1 and 12),
  is_ready boolean not null default false,
  is_alive boolean not null default true,
  revealed_until timestamptz,
  last_seen timestamptz not null default now(),
  primary key (room_id, user_id),
  unique (room_id, seat)
);
create table public.positions (
  room_id uuid not null,
  user_id uuid not null,
  x real not null default 140,
  y real not null default 100,
  warp int not null default 0,
  updated_at timestamptz not null default now(),
  primary key (room_id, user_id),
  foreign key (room_id, user_id) references public.players on delete cascade
);
create table public.player_secrets (
  room_id uuid not null,
  user_id uuid not null,
  role text check (role in ('spark','medic','civilian')),
  ability_used boolean not null default false,
  swap_used boolean not null default false,
  arrow_used boolean not null default false,
  signs_left smallint not null default 3 check (signs_left between 0 and 3),
  note text not null default '',
  primary key (room_id, user_id),
  foreign key (room_id, user_id) references public.players on delete cascade
);
create table public.game_state (
  room_id uuid primary key references public.rooms on delete cascade,
  phase text not null default 'lobby' check (phase in ('lobby','action','meeting','voting','finished')),
  round smallint not null default 0 check (round between 0 and 2),
  phase_ends_at timestamptz,
  last_result text not null default '',
  vote_tally jsonb,
  winner text check (winner in ('spark','town')),
  final_roles jsonb
);
-- Hidden marks and saves. Never readable by any browser.
create table public.round_actions (
  room_id uuid not null references public.rooms on delete cascade,
  round smallint not null,
  kind text not null check (kind in ('mark','save')),
  actor_id uuid not null,
  target_id uuid not null,
  primary key (room_id, kind)
);
create table public.votes (
  room_id uuid not null references public.rooms on delete cascade,
  round smallint not null,
  voter_id uuid not null,
  target_id uuid not null,
  primary key (room_id, round, voter_id),
  check (voter_id <> target_id)
);
create table public.signs (
  id bigint generated always as identity primary key,
  room_id uuid not null references public.rooms on delete cascade,
  user_id uuid not null,
  x real not null,
  y real not null,
  message_id smallint not null check (message_id between 0 and 5),
  expires_at timestamptz not null default now() + interval '60 seconds'
);
create index on public.players (user_id);
create index on public.signs (room_id);

-- 2. PRIVATE HELPERS -------------------------------------------
create or replace function private.is_member(p_room uuid) returns boolean
language sql stable security definer set search_path = public, pg_temp as $$
  select exists (select 1 from players where room_id = p_room and user_id = auth.uid());
$$;

-- Same geometry as the game map: 10 rooms (5 x 2), doorways and obstacles.
create or replace function private.point_open(px double precision, py double precision) returns boolean
language plpgsql immutable as $$
declare i int; j int; lx real; ly real;
begin
  if px < 0 or px >= 2000 or py < 0 or py >= 800 then return false; end if;
  i := floor(px / 400); j := floor(py / 400); lx := px - i * 400; ly := py - j * 400;
  if not (
       (lx between 30 and 370 and ly between 30 and 370)
    or (ly between 165 and 235 and ((lx >= 350 and i < 4) or (lx <= 50 and i > 0)))
    or (lx between 165 and 235 and ((ly >= 350 and j = 0) or (ly <= 50 and j = 1)))
  ) then return false; end if;
  return not exists (select 1 from (values
    (0,150,150,100,100),(1,90,70,220,24),
    (2,80,90,90,30),(2,230,90,90,30),(2,80,280,90,30),(2,230,280,90,30),
    (3,80,80,60,45),(3,260,110,45,70),(3,110,270,75,40),
    (4,80,90,110,40),(4,250,270,70,50),
    (5,90,90,160,18),(5,292,90,18,160),(5,150,292,160,18),(5,90,150,18,160),(5,160,160,80,18),
    (6,100,130,200,40),(6,100,240,200,40),
    (7,60,60,70,70),(7,270,60,70,70),(7,270,270,70,70),
    (8,90,100,24,36),(8,190,100,24,36),(8,290,100,24,36),(8,140,260,24,36),(8,250,260,24,36),
    (9,170,170,60,60)
  ) o(cell,ox,oy,w,h)
  where o.cell = j * 5 + i and lx between o.ox and o.ox + o.w and ly between o.oy and o.oy + o.h);
end $$;

create or replace function private.walkable(px real, py real) returns boolean
language sql immutable as $$
  select private.point_open(px-8,py-8) and private.point_open(px+8,py-8)
     and private.point_open(px-8,py+8) and private.point_open(px+8,py+8);
$$;

-- Match progression. The caller must already hold the room lock.
create or replace function private.advance(p_room uuid) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare g game_state; v_target uuid; v_name text; v_role text; v_msg text; v_tally jsonb; v_winner text;
begin
  select * into g from game_state where room_id = p_room;
  if g.phase not in ('action','meeting','voting') or now() < g.phase_ends_at then return; end if;

  if g.phase = 'action' then
    select target_id into v_target from round_actions where room_id = p_room and kind = 'mark' and round = g.round;
    if v_target is null then
      v_msg := 'Nobody was eliminated.';
    elsif exists (select 1 from round_actions where room_id = p_room and kind = 'save'
                  and round = g.round and target_id = v_target) then
      v_msg := 'Someone was marked, but survived.';
      update player_secrets set note = 'Your save worked.' where room_id = p_room and role = 'medic';
    else
      update players set is_alive = false where room_id = p_room and user_id = v_target
        returning display_name into v_name;
      v_msg := v_name || ' was eliminated.';
    end if;
    delete from round_actions where room_id = p_room;
    update game_state set phase = 'meeting', phase_ends_at = now() + interval '60 seconds',
      last_result = v_msg, vote_tally = null where room_id = p_room;

  elsif g.phase = 'meeting' then
    update game_state set phase = 'voting', phase_ends_at = now() + interval '60 seconds' where room_id = p_room;

  else
    select coalesce(jsonb_object_agg(target_id, n), '{}') into v_tally from
      (select target_id, count(*) n from votes where room_id = p_room and round = g.round group by target_id) t;
    -- Eliminate only a single clear leader. Ties eliminate nobody.
    select case when count(*) = 1 then min(target_id::text)::uuid end into v_target from
      (select target_id, rank() over (order by count(*) desc) place from votes
       where room_id = p_room and round = g.round group by target_id) t where place = 1;
    if v_target is null then
      v_msg := 'No clear majority. Nobody was voted out.';
    else
      update players set is_alive = false where room_id = p_room and user_id = v_target
        returning display_name into v_name;
      v_msg := v_name || ' was voted out.';
      select role into v_role from player_secrets where room_id = p_room and user_id = v_target;
      if v_role = 'spark' then v_winner := 'town'; end if;
    end if;
    if v_winner is null and g.round = 2 then v_winner := 'spark'; end if;

    if v_winner is null then
      update game_state set phase = 'action', round = 2, phase_ends_at = now() + interval '180 seconds',
        last_result = v_msg, vote_tally = v_tally where room_id = p_room;
    else
      update game_state set phase = 'finished', phase_ends_at = null, last_result = v_msg,
        vote_tally = v_tally, winner = v_winner,
        final_roles = (select jsonb_object_agg(user_id, role) from player_secrets where room_id = p_room)
        where room_id = p_room;
      update rooms set status = 'finished' where id = p_room;
    end if;
  end if;
end $$;

-- Checks membership, locks the room (prevents races), applies any due phase change.
create or replace function private.enter(p_room uuid) returns public.game_state
language plpgsql security definer set search_path = public, pg_temp as $$
declare g game_state;
begin
  if not private.is_member(p_room) then raise exception 'You are not in this room'; end if;
  perform 1 from rooms where id = p_room for update;
  perform private.advance(p_room);
  select * into g from game_state where room_id = p_room;
  return g;
end $$;

create or replace function private.add_player(p_room uuid, p_name text) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare v_name text := left(btrim(regexp_replace(coalesce(p_name,''), '[[:cntrl:]<>]', '', 'g')), 12);
  v_seat int;
begin
  if v_name = '' then raise exception 'Enter a name'; end if;
  select s into v_seat from generate_series(1,4) s
    where s not in (select seat from players where room_id = p_room) order by s limit 1;
  if v_seat is null then raise exception 'That room is full'; end if;
  insert into players (room_id, user_id, seat, display_name) values (p_room, auth.uid(), v_seat, v_name);
  insert into positions (room_id, user_id, x) values (p_room, auth.uid(), 80 + v_seat * 60);
  insert into player_secrets (room_id, user_id) values (p_room, auth.uid());
end $$;

-- 3. LOBBY FUNCTIONS -------------------------------------------
create or replace function public.create_room(p_name text) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare v_id uuid; v_code text; a constant text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
begin
  if auth.uid() is null then raise exception 'Sign in first'; end if;
  delete from rooms where created_at < now() - interval '1 day';
  loop
    select string_agg(substr(a, 1 + floor(random() * 32)::int, 1), '') into v_code from generate_series(1,6);
    insert into rooms (code, host_id) values (v_code, auth.uid())
      on conflict (code) do nothing returning id into v_id;
    exit when v_id is not null;
  end loop;
  insert into game_state (room_id) values (v_id);
  perform private.add_player(v_id, p_name);
  return jsonb_build_object('room_id', v_id, 'code', v_code);
end $$;

-- Also used to reconnect: a member gets their room back even mid-match.
create or replace function public.join_room(p_code text, p_name text) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare r rooms;
begin
  if auth.uid() is null then raise exception 'Sign in first'; end if;
  select * into r from rooms where code = upper(btrim(p_code)) for update;
  if not found then raise exception 'No room has that code'; end if;
  if not private.is_member(r.id) then
    if r.status <> 'lobby' then raise exception 'That match already started'; end if;
    delete from players where room_id = r.id and last_seen < now() - interval '2 minutes';
    perform private.add_player(r.id, p_name);
  end if;
  return jsonb_build_object('room_id', r.id, 'code', r.code);
end $$;

create or replace function public.leave_room(p_room uuid) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare g game_state := private.enter(p_room);
begin
  if g.phase not in ('lobby','finished') then raise exception 'You cannot leave during a match'; end if;
  delete from players where room_id = p_room and user_id = auth.uid();
  if not exists (select 1 from players where room_id = p_room) then
    delete from rooms where id = p_room;
  else
    update rooms set host_id = (select user_id from players where room_id = p_room order by seat limit 1)
      where id = p_room and host_id = auth.uid();
  end if;
end $$;

create or replace function public.set_ready(p_room uuid, p_ready boolean) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare g game_state := private.enter(p_room);
begin
  if g.phase <> 'lobby' then raise exception 'Not in the lobby'; end if;
  update players set is_ready = p_ready, last_seen = now() where room_id = p_room and user_id = auth.uid();
end $$;

-- 4. START (role assignment) AND REMATCH -----------------------
create or replace function public.start_match(p_room uuid) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare g game_state := private.enter(p_room);
begin
  if g.phase <> 'lobby' then raise exception 'The match already started'; end if;
  if not exists (select 1 from rooms where id = p_room and host_id = auth.uid()) then
    raise exception 'Only the host can start'; end if;
  if (select count(*) from players where room_id = p_room and is_ready
      and last_seen > now() - interval '15 seconds') <> 4 then
    raise exception 'Four ready players are needed'; end if;

  update player_secrets s set role = q.role, ability_used = false, swap_used = false,
    arrow_used = false, signs_left = 3, note = ''
  from (select user_id, (array['spark','medic','civilian','civilian'])
          [row_number() over (order by gen_random_uuid())] as role
        from players where room_id = p_room) q
  where s.room_id = p_room and s.user_id = q.user_id;

  update players set is_alive = true, revealed_until = null where room_id = p_room;
  update positions o set x = 80 + p.seat * 60, y = 100, warp = o.warp + 1, updated_at = now()
    from players p where p.room_id = p_room and o.room_id = p_room and o.user_id = p.user_id;
  delete from round_actions where room_id = p_room;
  delete from votes where room_id = p_room;
  delete from signs where room_id = p_room;
  update game_state set phase = 'action', round = 1, phase_ends_at = now() + interval '180 seconds',
    last_result = '', vote_tally = null, winner = null, final_roles = null where room_id = p_room;
  update rooms set status = 'playing' where id = p_room;
end $$;

create or replace function public.rematch(p_room uuid) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare g game_state := private.enter(p_room);
begin
  if g.phase <> 'finished' then raise exception 'The match is not over'; end if;
  if not exists (select 1 from rooms where id = p_room and host_id = auth.uid()) then
    raise exception 'Only the host can restart'; end if;
  update players set is_ready = false, is_alive = true, revealed_until = null where room_id = p_room;
  update player_secrets set role = null, note = '' where room_id = p_room;
  update game_state set phase = 'lobby', round = 0, last_result = '', vote_tally = null,
    winner = null, final_roles = null where room_id = p_room;
  update rooms set status = 'lobby' where id = p_room;
end $$;

-- 5. IN-MATCH FUNCTIONS ----------------------------------------
-- Call every 5 s, and when the countdown hits zero. Returns server time.
create or replace function public.heartbeat(p_room uuid) returns timestamptz
language plpgsql security definer set search_path = public, pg_temp as $$
declare g game_state := private.enter(p_room);
begin
  update players set last_seen = now() where room_id = p_room and user_id = auth.uid();
  if g.phase = 'lobby' then
    delete from players where room_id = p_room and last_seen < now() - interval '2 minutes';
  end if;
  if g.phase in ('lobby','finished') then
    update rooms set host_id = auth.uid() where id = p_room and not exists (
      select 1 from players p where p.room_id = p_room and p.user_id = rooms.host_id
        and p.last_seen > now() - interval '30 seconds');
  end if;
  return now();
end $$;

-- Server checks speed (max 220 px/s) and walls along the whole path.
create or replace function public.move(p_room uuid, p_x real, p_y real, p_warp int) returns jsonb
language plpgsql security definer set search_path = public, pg_temp as $$
declare g game_state := private.enter(p_room); o positions; d double precision; k double precision;
  steps int; i int; nx real; ny real; tx real; ty real;
begin
  select * into o from positions where room_id = p_room and user_id = auth.uid();
  if g.phase = 'action' and p_warp = o.warp
     and exists (select 1 from players where room_id = p_room and user_id = auth.uid() and is_alive)
     and p_x between 0 and 2000 and p_y between 0 and 800 then
    d := sqrt((p_x - o.x)^2 + (p_y - o.y)^2);
    k := least(1, (220 * least(extract(epoch from now() - o.updated_at), 1) + 4) / greatest(d, 0.001));
    nx := o.x; ny := o.y;
    steps := greatest(1, ceil(d * k / 8));
    for i in 1..steps loop
      tx := o.x + (p_x - o.x) * k * i / steps; ty := o.y + (p_y - o.y) * k * i / steps;
      exit when not private.walkable(tx, ty);
      nx := tx; ny := ty;
    end loop;
    if nx <> o.x or ny <> o.y then
      update positions set x = nx, y = ny, updated_at = now() where room_id = p_room and user_id = auth.uid();
      o.x := nx; o.y := ny;
    end if;
  end if;
  return jsonb_build_object('x', o.x, 'y', o.y, 'warp', o.warp);
end $$;

-- Spark: mark. Medic: save. Once per match, on an adjacent player.
create or replace function public.use_ability(p_room uuid, p_target uuid) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare g game_state := private.enter(p_room); s player_secrets;
begin
  select * into s from player_secrets where room_id = p_room and user_id = auth.uid();
  if g.phase <> 'action' or s.role is null or s.role not in ('spark','medic') or s.ability_used
     or not exists (select 1 from players where room_id = p_room and user_id = auth.uid() and is_alive)
  then raise exception 'You cannot use that now'; end if;
  if p_target = auth.uid() or not exists (
    select 1 from players p join positions a on a.room_id = p.room_id and a.user_id = p.user_id
      join positions me on me.room_id = p.room_id and me.user_id = auth.uid()
    where p.room_id = p_room and p.user_id = p_target and p.is_alive
      and sqrt((a.x - me.x)^2 + (a.y - me.y)^2) <= 80)
  then raise exception 'Stand next to another player'; end if;
  insert into round_actions values (p_room, g.round,
    case s.role when 'spark' then 'mark' else 'save' end, auth.uid(), p_target);
  update player_secrets set ability_used = true where room_id = p_room and user_id = auth.uid();
end $$;

create or replace function public.spark_swap(p_room uuid) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare g game_state := private.enter(p_room); a positions; b positions;
begin
  if g.phase <> 'action' or not exists (
    select 1 from player_secrets s join players p using (room_id, user_id)
    where s.room_id = p_room and s.user_id = auth.uid() and s.role = 'spark'
      and not s.swap_used and p.is_alive)
  then raise exception 'You cannot swap now'; end if;
  select * into a from positions where room_id = p_room and user_id = auth.uid();
  select o.* into b from positions o join players p using (room_id, user_id)
    where o.room_id = p_room and o.user_id <> auth.uid() and p.is_alive order by random() limit 1;
  if b.user_id is null then raise exception 'Nobody to swap with'; end if;
  update positions set x = b.x, y = b.y, warp = warp + 1, updated_at = now()
    where room_id = p_room and user_id = a.user_id;
  update positions set x = a.x, y = a.y, warp = warp + 1, updated_at = now()
    where room_id = p_room and user_id = b.user_id;
  update player_secrets set swap_used = true where room_id = p_room and user_id = auth.uid();
end $$;

-- One arrow each. A hit reveals the target's nametag for 10 seconds.
create or replace function public.fire_arrow(p_room uuid, p_target uuid) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare g game_state := private.enter(p_room);
begin
  if g.phase <> 'action' or not exists (
    select 1 from player_secrets s join players p using (room_id, user_id)
    where s.room_id = p_room and s.user_id = auth.uid() and not s.arrow_used and p.is_alive)
  then raise exception 'You cannot fire now'; end if;
  if p_target = auth.uid() or not exists (
    select 1 from players p join positions a using (room_id, user_id)
      join positions me on me.room_id = p.room_id and me.user_id = auth.uid()
    where p.room_id = p_room and p.user_id = p_target and p.is_alive
      and sqrt((a.x - me.x)^2 + (a.y - me.y)^2) <= 250)
  then raise exception 'No one in range'; end if;
  update player_secrets set arrow_used = true where room_id = p_room and user_id = auth.uid();
  update players set revealed_until = now() + interval '10 seconds'
    where room_id = p_room and user_id = p_target;
end $$;

create or replace function public.place_sign(p_room uuid, p_message int) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare g game_state := private.enter(p_room);
begin
  if g.phase <> 'action' or p_message is null or p_message not between 0 and 5
     or not exists (select 1 from players where room_id = p_room and user_id = auth.uid() and is_alive)
  then raise exception 'You cannot place that sign now'; end if;
  update player_secrets set signs_left = signs_left - 1
    where room_id = p_room and user_id = auth.uid() and signs_left > 0;
  if not found then raise exception 'No signs left'; end if;
  insert into signs (room_id, user_id, x, y, message_id)
    select room_id, user_id, x, y, p_message from positions where room_id = p_room and user_id = auth.uid();
end $$;

create or replace function public.cast_vote(p_room uuid, p_target uuid) returns void
language plpgsql security definer set search_path = public, pg_temp as $$
declare g game_state := private.enter(p_room);
begin
  if g.phase <> 'voting' or p_target is null or p_target = auth.uid()
     or (select count(*) from players where room_id = p_room and is_alive
         and user_id in (auth.uid(), p_target)) <> 2
  then raise exception 'That vote is not allowed'; end if;
  insert into votes values (p_room, g.round, auth.uid(), p_target) on conflict do nothing;
  if not found then raise exception 'You already voted'; end if;
end $$;

-- 6. ROW LEVEL SECURITY AND GRANTS -----------------------------
alter table public.rooms          enable row level security;
alter table public.players        enable row level security;
alter table public.positions      enable row level security;
alter table public.player_secrets enable row level security;
alter table public.game_state     enable row level security;
alter table public.round_actions  enable row level security;
alter table public.votes          enable row level security;
alter table public.signs          enable row level security;

-- Browsers may only read. All writes go through the functions above.
revoke all on public.rooms, public.players, public.positions, public.player_secrets,
  public.game_state, public.round_actions, public.votes, public.signs from anon, authenticated;
grant select on public.rooms, public.players, public.positions, public.player_secrets,
  public.game_state, public.votes, public.signs to authenticated;

create policy "members read room" on public.rooms for select to authenticated
  using (private.is_member(id));
create policy "members read players" on public.players for select to authenticated
  using (private.is_member(room_id));
create policy "members read positions" on public.positions for select to authenticated
  using (private.is_member(room_id));
create policy "read own secrets only" on public.player_secrets for select to authenticated
  using (user_id = (select auth.uid()));
create policy "members read game state" on public.game_state for select to authenticated
  using (private.is_member(room_id));
create policy "no client access" on public.round_actions for all to anon, authenticated
  using (false) with check (false);
create policy "read own votes only" on public.votes for select to authenticated
  using (voter_id = (select auth.uid()));
create policy "members read live signs" on public.signs for select to authenticated
  using (private.is_member(room_id) and expires_at > now());

revoke all on all functions in schema private from public, anon, authenticated;
grant usage on schema private to authenticated;
grant execute on function private.is_member(uuid) to authenticated;

revoke execute on function
  public.create_room(text), public.join_room(text,text), public.leave_room(uuid),
  public.set_ready(uuid,boolean), public.start_match(uuid), public.rematch(uuid),
  public.heartbeat(uuid), public.move(uuid,real,real,int), public.use_ability(uuid,uuid),
  public.spark_swap(uuid), public.fire_arrow(uuid,uuid), public.place_sign(uuid,int),
  public.cast_vote(uuid,uuid)
from public, anon;
grant execute on function
  public.create_room(text), public.join_room(text,text), public.leave_room(uuid),
  public.set_ready(uuid,boolean), public.start_match(uuid), public.rematch(uuid),
  public.heartbeat(uuid), public.move(uuid,real,real,int), public.use_ability(uuid,uuid),
  public.spark_swap(uuid), public.fire_arrow(uuid,uuid), public.place_sign(uuid,int),
  public.cast_vote(uuid,uuid)
to authenticated;

-- 7. REALTIME --------------------------------------------------
-- RLS applies to these change events, so secrets reach only their owner.
alter publication supabase_realtime add table
  public.rooms, public.players, public.positions, public.player_secrets,
  public.game_state, public.votes, public.signs;

commit;
notify pgrst, 'reload schema';
