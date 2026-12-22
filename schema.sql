-- M4TCHB0X: run once in the Supabase SQL Editor.
-- Browsers cannot touch the tables; they can only call join_room, sync and act.
create table if not exists rooms(code text primary key, host uuid, phase int not null default 0,
  ends timestamptz, winner text, msg text default '', created timestamptz default now());
create table if not exists players(
  id uuid primary key default gen_random_uuid(), token uuid unique not null default gen_random_uuid(),
  code text not null references rooms on delete cascade, name text not null,
  x real default 200, y real default 200, warp int default 0,
  ready bool default false, alive bool default true, role text,
  used bool default false, swapped bool default false, arrow bool default false,
  signs int default 3, vote uuid, target uuid, note text default '', shown timestamptz,
  seen timestamptz default now(), joined timestamptz default clock_timestamp());
create table if not exists signs(id bigserial primary key, code text references rooms on delete cascade,
  x real, y real, msg int check(msg between 0 and 5), expires timestamptz);
alter table rooms enable row level security;
alter table players enable row level security;
alter table signs enable row level security;
revoke all on rooms, players, signs from anon, authenticated;

create or replace function join_room(p_name text, p_code text default null) returns json
language plpgsql security definer set search_path=public as $$
declare c text := upper(trim(p_code)); r rooms; me players; n text := left(trim(p_name),12);
begin
  if coalesce(n,'')='' then raise exception 'Enter a name'; end if;
  if p_code is null then
    delete from rooms where created < now()-interval '1 day';
    loop
      c := upper(substr(md5(gen_random_uuid()::text),1,6));
      insert into rooms(code) values(c) on conflict do nothing;
      exit when found;
    end loop;
  end if;
  select * into r from rooms where code=c for update;
  if not found then raise exception 'No room has that code'; end if;
  if r.phase=0 then delete from players where code=c and seen<now()-interval '30 seconds'; end if;
  if (select count(*) from players where code=c)>=4 then raise exception 'That room is full'; end if;
  if r.phase<>0 then raise exception 'That match already started'; end if;
  insert into players(code,name) values(c,n) returning * into me;
  update rooms set host=me.id where code=c and not exists(select 1 from players where id=rooms.host);
  return json_build_object('token',me.token,'code',c);
end $$;

-- Moves the match on when the server clock says so. Caller holds the room lock.
create or replace function advance(c text) returns void
language plpgsql security definer set search_path=public as $$
declare r rooms; v uuid; who players; m text; w text; next int; tally text;
begin
  select * into r from rooms where code=c;
  if r.phase not between 1 and 6 or now()<r.ends then return; end if;
  m := r.msg;
  if r.phase in (1,4) then
    select target into v from players where code=c and role='spark';
    if v is null then m := 'Nobody was eliminated.';
    elsif exists(select 1 from players where code=c and role='medic' and alive and target=v) then
      m := 'Someone was marked, but survived.';
      update players set note='Your save worked.' where code=c and role='medic';
    else
      update players set alive=false where id=v returning * into who;
      m := who.name||' was eliminated.';
    end if;
    update players set target=null, vote=null where code=c;
  elsif r.phase in (3,6) then
    select string_agg(name||' '||n, ', ') into tally from
      (select t.name, count(*) n from players p join players t on t.id=p.vote
       where p.code=c group by t.id, t.name) q;
    select case when count(*)=1 then min(vote::text)::uuid end into v from
      (select vote, rank() over(order by count(*) desc) k from players
       where code=c and vote is not null group by vote) q where k=1;
    if v is null then m := 'No majority. Nobody was voted out.';
    else
      update players set alive=false where id=v returning * into who;
      m := who.name||' was voted out.';
      if who.role='spark' then w := 'Civilians and Medic win'; end if;
    end if;
    m := m||coalesce(' Votes: '||tally,'');
    if w is null and r.phase=6 then w := 'The Spark wins'; end if;
  end if;
  next := case when w is null then r.phase+1 else 7 end;
  update rooms set phase=next, winner=w, msg=m,
    ends=now()+make_interval(secs=>coalesce((array[180,60,60,180,60,60])[next],0)) where code=c;
end $$;

-- Heartbeat, movement and state in one call. Returns only what this player may know.
create or replace function sync(p_token uuid, p_x real, p_y real, p_warp int) returns json
language plpgsql security definer set search_path=public as $$
declare me players; r rooms; d real; k real; nx real; ny real;
begin
  select * into me from players where token=p_token;
  if not found then raise exception 'Session expired'; end if;
  select * into r from rooms where code=me.code for update;
  perform advance(me.code);
  select * into r from rooms where code=me.code;
  select * into me from players where token=p_token;
  nx := me.x; ny := me.y;
  if r.phase in (1,4) and p_warp=me.warp then
    d := sqrt((p_x-me.x)^2+(p_y-me.y)^2);
    k := least(1, (220*least(extract(epoch from now()-me.seen),2)+5)/greatest(d,0.001));
    nx := least(2000,greatest(0,me.x+(p_x-me.x)*k)); ny := least(800,greatest(0,me.y+(p_y-me.y)*k));
  end if;
  update players set x=nx, y=ny, seen=now() where id=me.id returning * into me;
  if r.phase=0 then delete from players where code=r.code and seen<now()-interval '30 seconds'; end if;
  if r.phase in (0,7) and not exists(select 1 from players where id=r.host and seen>now()-interval '15 seconds') then
    update rooms set host=me.id where code=r.code; r.host := me.id;
  end if;
  return json_build_object('me', to_jsonb(me)-'token', 'code', r.code, 'phase', r.phase,
    'left', greatest(0,extract(epoch from r.ends-now())), 'host', r.host, 'winner', r.winner, 'msg', r.msg,
    'players', (select json_agg(json_build_object('id',id,'name',name,'x',x,'y',y,'ready',ready,'alive',alive,
       'online',seen>now()-interval '8 seconds','shown',coalesce(shown>now(),false),
       'role',case when r.phase=7 then role end) order by joined) from players where code=r.code),
    'signs', (select coalesce(json_agg(json_build_object('x',x,'y',y,'msg',msg)),'[]')
       from signs where code=r.code and expires>now()));
end $$;

create or replace function act(p_token uuid, p_do text, p_target uuid default null, p_n int default 0)
returns void language plpgsql security definer set search_path=public as $$
declare me players; r rooms; t players; live bool;
begin
  select * into me from players where token=p_token;
  if not found then raise exception 'Session expired'; end if;
  perform 1 from rooms where code=me.code for update;
  perform advance(me.code);
  select * into r from rooms where code=me.code;
  select * into me from players where token=p_token;
  select * into t from players where id=p_target and code=me.code and alive and id<>me.id;
  live := r.phase in (1,4) and me.alive;
  if p_do='ready' and r.phase=0 then update players set ready=not ready where id=me.id;
  elsif p_do='start' and r.phase=0 and r.host=me.id then
    if (select count(*) from players where code=r.code and ready and seen>now()-interval '8 seconds')<>4
      then raise exception 'Four ready players are needed'; end if;
    update players p set role=q.role, x=80+q.n*60, y=200, warp=warp+1, alive=true, used=false,
      swapped=false, arrow=false, signs=3, vote=null, target=null, note='', shown=null
    from (select id, n, (array['spark','medic','civilian','civilian'])[n] role from
      (select id, row_number() over(order by random()) n from players where code=r.code) z) q
    where p.id=q.id;
    delete from signs where code=r.code;
    update rooms set phase=1, ends=now()+interval '180 seconds', winner=null, msg='' where code=r.code;
  elsif p_do='lobby' and r.phase=7 and r.host=me.id then
    update rooms set phase=0, winner=null, msg='' where code=r.code;
    update players set ready=false, alive=true, role=null, note='' where code=r.code;
  elsif p_do='ability' and live and me.role in ('spark','medic') and not me.used then
    if t.id is null or sqrt((t.x-me.x)^2+(t.y-me.y)^2)>80 then raise exception 'Stand next to a player'; end if;
    update players set used=true, target=t.id where id=me.id;
  elsif p_do='swap' and live and me.role='spark' and not me.swapped then
    select * into t from players where code=r.code and alive and id<>me.id order by random() limit 1;
    if t.id is null then raise exception 'Nobody to swap with'; end if;
    update players set x=t.x, y=t.y, warp=warp+1, swapped=true where id=me.id;
    update players set x=me.x, y=me.y, warp=warp+1 where id=t.id;
  elsif p_do='arrow' and live and not me.arrow then
    if t.id is null or sqrt((t.x-me.x)^2+(t.y-me.y)^2)>250 then raise exception 'No one in range'; end if;
    update players set arrow=true where id=me.id;
    update players set shown=now()+interval '10 seconds' where id=t.id;
  elsif p_do='sign' and live and me.signs>0 and p_n between 0 and 5 then
    update players set signs=signs-1 where id=me.id;
    insert into signs(code,x,y,msg,expires) values(r.code,me.x,me.y,p_n,now()+interval '60 seconds');
  elsif p_do='vote' and r.phase in (3,6) and me.alive and me.vote is null and t.id is not null then
    update players set vote=t.id where id=me.id;
  else raise exception 'You can''t do that right now';
  end if;
end $$;

revoke execute on function advance(text) from public, anon, authenticated;
grant execute on function join_room(text,text), sync(uuid,real,real,int), act(uuid,text,uuid,int) to anon;
