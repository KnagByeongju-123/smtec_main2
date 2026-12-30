-- ============================================================
--  알림을 서버 한 곳에서 보내고 도착 여부를 남긴다              (2026-12-29)
--   ① 서버가 보내는 알림 : 보내기 대기열(net.http_request_queue)에 들어오는 순간 noti.log 에 적는다
--      → 알림 함수 22개는 고치지 않는다. 앞으로 만드는 알림도 저절로 기록된다
--   ② 화면이 보내는 알림 : audit.js 가 ntfy_send() 로 넘기고 서버가 보낸다
--      (회사 PC 화면에서 ntfy.sh 로 바로 보낸 것은 방에 도착하지 않았다)
--   ③ 1분마다 ntfy 의 대답을 본다 : 도착(ok) · 다시 보냄(2·10·30·60분 뒤) · 실패(fail)
--   ④ 예약 프로그램(Edge Function · 깃허브 실행 · cron)이 실패한 것도 함께 본다
--   ⑤ 끝내 못 간 것은 품질 방에 알리고 「알림 발송 현황」(ntfy_status.html)과 포털에 표시한다
--  '도착' = ntfy 방에 들어갔다는 뜻. 휴대폰이 실제로 울렸는지는 ntfy 가 알려 주지 않는다
--  운영 서버 적용 : 2026-12-29 15:09 (아래 <알림방>·<현장방> 은 실제 방 이름으로 바꿔 실행. 여러 번 실행해도 된다)
--  확인만 할 때 : select public.ntfy_health();
--  되돌리기     : select cron.unschedule('noti-check');
--                 drop function public.ntfy_send(jsonb), public.ntfy_state(bigint), public.ntfy_health(), public.ntfy_status(jsonb),
--                               public.ntfy_rule_set(text,text,boolean,text), public.ntfy_again(bigint,text), public.ntfy_seen(text);
--                 drop schema noti cascade;      -- 대기열에 붙인 기록 장치도 함께 없어진다. 화면은 예전처럼 직접 보낸다
-- ============================================================
create schema if not exists noti;
revoke all on schema noti from public, anon, authenticated;

create table if not exists noti.log (
  id      bigint generated always as identity primary key,
  at      timestamptz not null default now(),     -- 처음 보낸 시각
  sent_at timestamptz not null default now(),     -- 마지막으로 보낸 시각
  via     text not null,                          -- server 서버 함수 · page 화면 · job 예약 프로그램
  src     text not null default '',               -- 함수 / 화면 파일 / 프로그램 이름
  who     text not null default '',               -- 화면에서 보낸 사람
  topic   text not null default '',
  title   text not null default '',
  body    jsonb,                                  -- 보낸 내용 그대로 (다시 보낼 때 쓴다)
  key     text,                                   -- 같은 알림이 겹치는 것을 막는 값
  req     bigint,                                 -- 마지막 요청 번호 (net._http_response.id)
  tries   int  not null default 1,
  state   text not null default 'wait' check (state in ('wait','ok','again','fail','hold')),
  code    int,
  why     text not null default '',
  next_at timestamptz,
  done_at timestamptz,
  msg_id  text,                                   -- ntfy 가 준 번호 = 방에 들어간 증거
  told_at timestamptz,
  seen_at timestamptz,
  seen_by text
);
create index if not exists noti_log_at on noti.log (at desc);
create index if not exists noti_log_open on noti.log (state) where state in ('wait','again','fail');
create index if not exists noti_log_key on noti.log (key, at desc) where key is not null;
-- 예약 프로그램 : 이름마다 한 줄 (마지막 성공·실패)
create table if not exists noti.job (name text primary key, req bigint, at timestamptz, ok_at timestamptz, fail_at timestamptz, fails int not null default 0, why text not null default '', told_at timestamptz);
-- 화면 알림 켜기/끄기 : 없으면 켜진 것
create table if not exists noti.rule (page text, topic text, on_ boolean not null default true, note text not null default '', by_ text not null default '', at timestamptz not null default now(), primary key (page, topic));
create table if not exists noti.name (src text primary key, nm text not null);
create table if not exists noti.meta (key text primary key, value jsonb, at timestamptz not null default now());
alter table noti.log enable row level security; alter table noti.job enable row level security; alter table noti.rule enable row level security; alter table noti.name enable row level security; alter table noti.meta enable row level security;

create or replace function noti.job_name(u text, b bytea default null) returns text language plpgsql stable set search_path to 'pg_catalog', 'pg_temp' as $fn$
declare m text;
begin
  if position('/functions/v1/' in u) > 0 then return left(split_part(u, '/functions/v1/', 2), 80); end if;
  if u ~* '^https://api\.github\.com/' then
    begin m := convert_from(b, 'UTF8')::jsonb->'inputs'->>'mode'; exception when others then m := null; end;
    return 'github:' || coalesce(m, 'run');
  end if;
  return left(split_part(regexp_replace(u, '^https?://', ''), '?', 1), 80);
end $fn$;

-- ntfy 본문 한도(4,096바이트)를 넘으면 줄 단위로 줄인다
create or replace function noti.clip(t text, maxb int default 3900) returns text language plpgsql immutable set search_path to 'pg_catalog', 'pg_temp' as $fn$
declare a text[]; o text := ''; k int := 0;
begin
  if octet_length(t) <= maxb then return t; end if;
  a := string_to_array(t, E'\n');
  while k < array_length(a, 1) and octet_length(o) + octet_length(a[k + 1]) + 1 <= maxb - 40 loop k := k + 1; o := o || a[k] || E'\n'; end loop;
  if k = 0 then return left(t, maxb / 3 - 20) || '… (뒤 생략)'; end if;
  return rtrim(o, E'\n') || E'\n… 외 ' || (array_length(a, 1) - k) || '줄';
end $fn$;

-- ① 대기열에 들어오는 순간 기록 (기록이 안 돼도 발송은 절대 막지 않는다)
create or replace function noti.on_queue() returns trigger language plpgsql security definer set search_path to 'pg_catalog', 'pg_temp' set lock_timeout to '500ms' as $fn$
declare b jsonb; ctx text; s text;
begin
  begin
    if new.method <> 'POST' or coalesce(current_setting('noti.own', true), '') = '1' then return null; end if;   -- 우리가 보내는 것은 보내는 쪽에서 적는다
    if new.url ~* '^https?://ntfy\.sh(/|$)' then
      get diagnostics ctx = pg_context;
      b := convert_from(new.body, 'UTF8')::jsonb;
      if coalesce(b->>'topic', '') = '' then b := jsonb_build_object('topic', split_part(regexp_replace(new.url, '^https?://ntfy\.sh/*', '', 'i'), '?', 1), 'message', b::text); end if;      -- 방 이름을 주소에 적은 것
      select m[1] into s from regexp_matches(ctx, '^(?:PL/pgSQL|SQL) function "?([^"(\s]+)', 'gn') with ordinality x(m, n) where m[1] !~ '^(net|noti)\.' order by n limit 1;
      insert into noti.log (via, src, topic, title, body, req) values ('server', coalesce(regexp_replace(s, '^public\.', ''), ''), coalesce(b->>'topic', ''), left(coalesce(b->>'title', ''), 200), b, new.id);
    else
      insert into noti.job (name, req, at) values (noti.job_name(new.url, new.body), new.id, now()) on conflict (name) do update set req = excluded.req, at = excluded.at;
    end if;
  exception when others then null;
  end;
  return null;
end $fn$;

-- ③ 보내기 (다시 보내기 포함) : 요청 번호를 그 줄에 적는다
create or replace function noti.post(p_id bigint) returns void language plpgsql security definer set search_path to 'pg_catalog', 'pg_temp' as $fn$
declare l noti.log; b jsonb; m text; rid bigint;
begin
  select * into l from noti.log where id = p_id;
  b := l.body; m := noti.clip(coalesce(b->>'message', ''), case when l.tries > 1 then 3600 else 3900 end);
  if l.at < now() - interval '20 minutes' then m := m || E'\n\n※ ' || to_char(l.at at time zone 'Asia/Seoul', 'MM/DD HH24:MI') || ' 알림이 늦게 전달되었습니다.'; end if;
  perform set_config('noti.own', '1', true);
  rid := net.http_post(url := 'https://ntfy.sh/', headers := '{"Content-Type":"application/json"}'::jsonb, timeout_milliseconds := 10000, body := b || jsonb_build_object('message', m));
  perform set_config('noti.own', '', true);
  update noti.log set req = rid, state = 'wait', why = '', sent_at = now(), next_at = null where id = p_id;
end $fn$;

-- 못 간 것 : 다시 보낼지, 실패로 끝낼지
create or replace function noti.miss(p_id bigint, p_code int, p_why text, p_content text default '') returns void language plpgsql security definer set search_path to 'pg_catalog', 'pg_temp' as $fn$
declare l noti.log; w int; nx timestamptz; v_why text := p_why;
begin
  select * into l from noti.log where id = p_id;
  w := (array[2, 10, 30, 60])[l.tries];
  if p_content like '%42908%' then         -- 하루 250통 한도 : 한국시간 오전 9시에 풀린다
    v_why := '하루 보낼 수 있는 통수를 다 썼습니다';
    nx := (date_trunc('day', now() at time zone 'UTC') + interval '1 day 2 minutes') at time zone 'UTC';
    if l.tries > 5 then nx := null; end if;
  elsif p_code in (400, 401, 403, 404, 413) and not (p_code in (400, 413) and l.tries = 1 and octet_length(coalesce(l.body->>'message', '')) > 3600) then nx := null;      -- 다시 보내도 같은 것
  elsif w is not null then nx := now() + make_interval(mins => w);
  end if;
  if nx is null then update noti.log set state = 'fail', code = p_code, why = v_why, done_at = now(), next_at = null where id = p_id;
  else update noti.log set state = 'again', code = p_code, why = v_why, next_at = nx where id = p_id; end if;
end $fn$;

-- ntfy 의 대답이 온 것을 정리한다
create or replace function noti.settle(p_id bigint default null) returns int language plpgsql security definer set search_path to 'pg_catalog', 'pg_temp' as $fn$
declare r record; n int := 0;
begin
  for r in select l.id, p.status_code sc, p.content c, p.timed_out, p.error_msg from noti.log l join net._http_response p on p.id = l.req
            where l.state = 'wait' and l.via <> 'job' and (p_id is null or l.id = p_id) order by l.id for update of l skip locked loop
    n := n + 1;
    if r.sc between 200 and 299 then
      update noti.log set state = 'ok', code = r.sc, why = '', done_at = now(), next_at = null, msg_id = substring(r.c from '"id"\s*:\s*"([^"]+)"') where id = r.id;
    else
      perform noti.miss(r.id, r.sc, case when r.sc = 429 then '잠깐 사이에 너무 많이 보냈습니다' when r.sc = 413 then '내용이 너무 깁니다' when r.sc >= 500 then 'ntfy 서버 오류 (' || r.sc || ')' when r.sc is not null then 'ntfy 가 받지 않았습니다 (' || r.sc || ')'
        when r.timed_out then '정해진 시간 안에 대답이 없습니다' else '연결하지 못했습니다' end, coalesce(r.c, ''));
    end if;
  end loop;
  return n;
end $fn$;

-- ④ 예약 프로그램·예약 작업의 성공/실패
create or replace function noti.jobs(p_cron boolean) returns void language plpgsql security definer set search_path to 'pg_catalog', 'pg_temp' as $fn$
declare r record; good boolean; since timestamptz := coalesce((select at from noti.meta where key = 'installed'), now());
begin
  for r in select j.name, j.at, p.status_code sc, p.content c, p.timed_out from noti.job j join net._http_response p on p.id = j.req for update of j skip locked loop
    good := r.sc between 200 and 299 and coalesce(r.c, '') !~ '"ok"\s*:\s*false';
    if good then
      update noti.job set req = null, ok_at = r.at, fails = 0, why = '', told_at = null where name = r.name;
      if r.c ~ '"sent"\s*:\s*(true|[1-9])' then         -- 프로그램이 스스로 보낸 알림도 기록에 남긴다
        begin insert into noti.log (at, via, src, title, state, code, done_at) values (r.at, 'job', split_part(r.name, '?', 1), left(coalesce(r.c::jsonb->>'title', ''), 200), 'ok', r.sc, now()); exception when others then null; end;
      end if;
    else
      update noti.job set req = null, fail_at = r.at, fails = fails + 1, why = case when r.sc is null then case when r.timed_out then '정해진 시간 안에 끝나지 않았습니다' else '연결하지 못했습니다' end
        else '오류 ' || r.sc || coalesce(' · ' || left(coalesce(substring(r.c from '"error"\s*:\s*"([^"]+)"'), substring(r.c from '"message"\s*:\s*"([^"]+)"')), 120), '') end where name = r.name;
    end if;
  end loop;
  if not p_cron then return; end if;
  for r in with x as (select j.jobname, d.status, d.start_time, d.return_message, max(d.start_time) filter (where d.status = 'succeeded') over (partition by d.jobid) ok
                        from cron.job_run_details d join cron.job j on j.jobid = d.jobid where j.active and d.start_time > greatest(since, now() - interval '3 days'))
           select jobname, max(ok) ok, count(*) filter (where status = 'failed' and (ok is null or start_time > ok)) fails, max(start_time) filter (where status = 'failed') fail_at,
                  (array_agg(return_message order by start_time desc) filter (where status = 'failed'))[1] why from x group by jobname loop
    if r.fails > 0 then
      insert into noti.job (name, at, ok_at, fail_at, fails, why) values ('cron:' || r.jobname, r.fail_at, r.ok, r.fail_at, r.fails, left(split_part(coalesce(r.why, ''), E'\n', 1), 160))
        on conflict (name) do update set at = excluded.at, ok_at = coalesce(excluded.ok_at, job.ok_at), fail_at = excluded.fail_at, fails = excluded.fails, why = excluded.why;
    else
      update noti.job set fails = 0, ok_at = coalesce(r.ok, ok_at), why = '', told_at = null where name = 'cron:' || r.jobname and fails > 0;
    end if;
  end loop;
end $fn$;

-- 사람이 알아야 할 예약 작업 실패 : 자주 도는 것(2시간 안에 성공한 적 있음)은 3번 이어질 때, 하루 한 번 도는 것은 한 번이라도
create or replace function noti.bad_jobs() returns setof noti.job language sql stable security definer set search_path to 'pg_catalog', 'pg_temp' as $fn$
  select * from noti.job where fails >= case when ok_at > fail_at - interval '2 hours' then 3 else 1 end and fail_at > now() - interval '7 days'
$fn$;
create or replace function noti.nm(p_src text) returns text language sql stable security definer set search_path to 'pg_catalog', 'pg_temp' as $fn$
  select coalesce((select nm from noti.name where src = p_src), (select nm from noti.name where src = split_part(p_src, '?', 1)),
    case when p_src like 'cron:%' then coalesce((select nm from noti.name where src like 'cron:%' and starts_with(p_src, src) order by length(src) desc limit 1),
      (select nm from noti.name where src not like 'cron:%' and starts_with(translate(substr(p_src, 6), '_', '-'), translate(src, '_', '-')) order by length(src) desc limit 1)) end, p_src)
$fn$;

-- ⑤ 끝내 못 간 것을 품질 방에 알린다 (07~20시, 한 시간에 한 번)
create or replace function noti.tell() returns text language plpgsql security definer set search_path to 'pg_catalog', 'pg_temp' as $fn$
declare k timestamp := now() at time zone 'Asia/Seoul'; nf int; nj int; lst text; jl text; v_id bigint; tp text := (select value->>'topic' from noti.meta where key = 'cfg');
begin
  if tp is null or k::time < '07:00' or k::time >= '20:00' or exists (select 1 from noti.log where src = 'noti.tell' and at > now() - interval '1 hour') then return '쉼'; end if;
  select count(*), string_agg('· ' || to_char(at at time zone 'Asia/Seoul', 'MM/DD HH24:MI') || ' ' || title || ' — ' || why, E'\n' order by at) into nf, lst
    from (select * from noti.log where state = 'fail' and told_at is null and seen_at is null and src <> 'noti.tell' and at > now() - interval '3 days' order by at limit 15) q;
  select count(*), string_agg('· ' || noti.nm(name) || ' — ' || why, E'\n' order by name) into nj, jl from noti.bad_jobs() where told_at is null or told_at < now() - interval '1 day';
  if nf + nj = 0 then return '없음'; end if;
  update noti.log set told_at = now() where state = 'fail' and told_at is null and at > now() - interval '3 days';
  update noti.job set told_at = now() where name in (select name from noti.bad_jobs());
  insert into noti.log (via, src, topic, title, body) values ('server', 'noti.tell', tp, '', '{}') returning id into v_id;
  update noti.log set title = concat_ws(' · ', case when nf > 0 then '전달되지 않은 알림 ' || nf || '건' end, case when nj > 0 then '멈춘 예약 작업 ' || nj || '건' end) where id = v_id;
  update noti.log set body = jsonb_build_object('topic', tp, 'title', title, 'priority', 4, 'tags', jsonb_build_array('mute'), 'click', 'https://knagbyeongju-123.github.io/smtec_main2/ntfy_status.html',
    'message', concat_ws(E'\n', lst, case when nf > 0 and nj > 0 then '' end, jl, '', '알림 발송 현황 화면에서 다시 보내거나 확인 처리할 수 있습니다.')) where id = v_id;
  perform noti.post(v_id);
  return '보냄';
end $fn$;

-- 1분마다
create or replace function noti.check() returns text language plpgsql security definer set search_path to 'pg_catalog', 'pg_temp' as $fn$
declare r record; m int := extract(minute from now())::int; err text := ''; stuck int; rid bigint;
begin
  if not pg_try_advisory_xact_lock(7291229) then return '이미 확인 중'; end if;
  begin perform noti.settle(); exception when others then err := err || ' 정리:' || sqlerrm; end;
  begin perform noti.jobs(m % 5 = 0); exception when others then err := err || ' 예약:' || sqlerrm; end;
  -- 3분이 넘도록 대답이 없는 것 : 대기열에 그대로 있으면 발송기가 멈춘 것(그대로 두고 깨운다), 없으면 대답을 잃은 것
  begin
    for r in select l.id from noti.log l where l.state = 'wait' and l.sent_at < now() - interval '3 minutes' and not exists (select 1 from net.http_request_queue q where q.id = l.req) limit 50 loop
      perform noti.miss(r.id, null, '대답을 받지 못했습니다');
    end loop;
    select count(*) into stuck from net.http_request_queue q join noti.log l on l.req = q.id where l.state = 'wait' and l.sent_at < now() - interval '5 minutes';
    insert into noti.meta (key, value) values ('stuck', to_jsonb(stuck)) on conflict (key) do update set value = excluded.value, at = case when meta.value = excluded.value then meta.at else now() end;
    if stuck > 0 and not exists (select 1 from noti.meta where key = 'wake' and at > now() - interval '30 minutes') then
      insert into noti.meta (key, value) values ('wake', '1') on conflict (key) do update set at = now();
      begin perform net.worker_restart(); exception when others then err := err || ' 발송기 깨우기:' || sqlerrm; end;
    end if;
  exception when others then err := err || ' 대기열:' || sqlerrm; end;
  begin
    for r in select id from noti.log where state = 'again' and next_at <= now() order by next_at limit 10 loop
      update noti.log set tries = tries + 1 where id = r.id; perform noti.post(r.id);
    end loop;
  exception when others then err := err || ' 다시 보내기:' || sqlerrm; end;
  -- 오늘 남은 통수 (한 시간마다 물어 보고 다음 분에 읽는다)
  begin
    select (value->>'req')::bigint into rid from noti.meta where key = 'ask';
    if rid is not null and exists (select 1 from net._http_response where id = rid) then
      insert into noti.meta (key, value) select 'quota', jsonb_build_object('limit', c->'limits'->'messages', 'used', c->'stats'->'messages') from (select content::jsonb c from net._http_response where id = rid and status_code = 200) q
        on conflict (key) do update set value = excluded.value, at = now();
      update noti.meta set value = '{}' where key = 'ask';
    end if;
    if m = 7 or not exists (select 1 from noti.meta where key = 'ask') then
      rid := net.http_get(url := 'https://ntfy.sh/v1/account', timeout_milliseconds := 10000);
      insert into noti.meta (key, value) values ('ask', jsonb_build_object('req', rid)) on conflict (key) do update set value = excluded.value, at = now();
    end if;
  exception when others then err := err || ' 한도:' || sqlerrm; end;
  begin perform noti.tell(); exception when others then err := err || ' 안내:' || sqlerrm; end;
  -- 기록 장치가 없어졌으면(서버 판올림 등) 다시 붙인다
  begin
    if not exists (select 1 from pg_trigger where tgname = 'noti_on_queue' and tgrelid = 'net.http_request_queue'::regclass) then
      create trigger noti_on_queue after insert on net.http_request_queue for each row execute function noti.on_queue();
    end if;
  exception when others then err := err || ' 기록 장치:' || sqlerrm; end;
  if m = 11 and extract(hour from now() at time zone 'Asia/Seoul') = 3 then delete from noti.log where at < now() - interval '400 days'; end if;
  insert into noti.meta (key, value) values ('check', to_jsonb(left(err, 500))) on conflict (key) do update set value = excluded.value, at = now();
  return coalesce(nullif(err, ''), '확인');
end $fn$;

-- ② 화면이 부르는 것 -------------------------------------------------------------
--   {topic,title,message,priority,tags,click,attach,filename,actions, page,who, dedup,dedup_min}
create or replace function public.ntfy_send(p jsonb) returns jsonb language plpgsql security definer set search_path to 'pg_catalog', 'pg_temp' as $fn$
declare tp text := btrim(coalesce(p->>'topic', '')); ti text := left(btrim(coalesce(p->>'title', '')), 200); ms text := coalesce(p->>'message', ''); pg text := left(coalesce(p->>'page', ''), 80); wh text := left(coalesce(p->>'who', ''), 40);
  k text; v_id bigint; st text; n10 int; nd int; b jsonb;
begin
  if tp !~ '^[A-Za-z0-9_-]{1,64}$' then return jsonb_build_object('ok', false, 'why', '알림 방 이름이 올바르지 않습니다'); end if;
  if ms = '' and ti = '' and p->>'attach' is null then return jsonb_build_object('ok', false, 'why', '보낼 내용이 없습니다'); end if;
  k := md5(concat_ws('|', pg, tp, coalesce(nullif(p->>'dedup', ''), concat_ws('|', ti, ms, p->>'attach'))));
  perform pg_advisory_xact_lock(hashtext(k));
  select id, state into v_id, st from noti.log where key = k and state <> 'fail' and at > now() - make_interval(mins => case when p->>'dedup_min' ~ '^\d{1,3}$' then greatest((p->>'dedup_min')::int, 1) else 1 end) order by id desc limit 1;
  if v_id is not null then return jsonb_build_object('ok', true, 'id', v_id, 'dup', true); end if;
  select count(*) filter (where at > now() - interval '10 minutes'), count(*) into n10, nd from noti.log where via = 'page' and at > date_trunc('day', now() at time zone 'UTC') at time zone 'UTC';
  if n10 >= 60 or nd >= 150 then return jsonb_build_object('ok', false, 'why', '화면 알림이 너무 많아 잠시 받지 않습니다'); end if;      -- 하루 250통 한도를 화면이 다 쓰지 않게
  st := case when (select on_ from noti.rule where page = pg and topic = tp) is false then 'hold' else 'wait' end;
  b := jsonb_strip_nulls(jsonb_build_object('topic', tp, 'title', nullif(ti, ''), 'message', noti.clip(coalesce(nullif(ms, ''), ti)), 'priority', case when p->>'priority' ~ '^[1-5]$' then (p->>'priority')::int end,
    'tags', case when jsonb_typeof(p->'tags') = 'array' then (select jsonb_agg(left(t, 40)) from (select t from jsonb_array_elements_text(p->'tags') t limit 5) q) end,
    'click', case when p->>'click' ~ '^https?://' then left(p->>'click', 500) end, 'attach', case when p->>'attach' ~ '^https?://' then left(p->>'attach', 500) end, 'filename', left(p->>'filename', 80),
    'actions', case when jsonb_typeof(p->'actions') = 'array' and jsonb_array_length(p->'actions') <= 3 then p->'actions' end));
  insert into noti.log (via, src, who, topic, title, body, key, state) values ('page', pg, wh, tp, coalesce(nullif(ti, ''), left(split_part(ms, E'\n', 1), 80)), b, k, st) returning id into v_id;
  if st = 'hold' then return jsonb_build_object('ok', true, 'id', v_id, 'held', true); end if;
  perform noti.post(v_id);
  return jsonb_build_object('ok', true, 'id', v_id);
end $fn$;

-- 보낸 알림이 어떻게 됐나 (화면이 몇 초 뒤 물어 본다)
create or replace function public.ntfy_state(p_id bigint) returns jsonb language plpgsql security definer set search_path to 'pg_catalog', 'pg_temp' as $fn$
declare l noti.log;
begin
  perform noti.settle(p_id);
  select * into l from noti.log where id = p_id and at > now() - interval '1 day';
  if not found then return null; end if;
  return jsonb_build_object('state', l.state, 'topic', l.topic, 'why', l.why, 'done', l.done_at, 'next', l.next_at);
end $fn$;

-- 포털 : 못 간 알림이 있나
create or replace function public.ntfy_health() returns jsonb language sql stable security definer set search_path to 'pg_catalog', 'pg_temp' as $fn$
  select jsonb_build_object('fail', (select count(*) from noti.log where state = 'fail' and seen_at is null and at > now() - interval '7 days'), 'again', (select count(*) from noti.log where state = 'again'),
    'jobs', (select coalesce(jsonb_agg(noti.nm(name) order by name), '[]') from noti.bad_jobs()), 'stuck', coalesce((select value from noti.meta where key = 'stuck'), '0'), 'checked', (select at from noti.meta where key = 'check'), 'now', now())
$fn$;

-- 「알림 발송 현황」 화면 : {from,to} 한국 날짜
create or replace function public.ntfy_status(p jsonb default '{}') returns jsonb language plpgsql security definer set search_path to 'pg_catalog', 'pg_temp' as $fn$
declare d0 timestamptz := (case when p->>'from' ~ '^\d{4}-\d\d-\d\d$' then p->>'from' else to_char(now() at time zone 'Asia/Seoul', 'YYYY-MM-DD') end || ' 00:00+09')::timestamptz;
  d1 timestamptz := (case when p->>'to' ~ '^\d{4}-\d\d-\d\d$' then p->>'to' else to_char(now() at time zone 'Asia/Seoul', 'YYYY-MM-DD') end || ' 00:00+09')::timestamptz + interval '1 day';
begin
  perform noti.settle();
  return public.ntfy_health() || jsonb_build_object(
    'err', (select value from noti.meta where key = 'check'), 'quota', (select value || jsonb_build_object('at', at) from noti.meta where key = 'quota'), 'since', (select at from noti.meta where key = 'installed'),
    'rows', (select coalesce(jsonb_agg(to_jsonb(q) order by q.id desc), '[]') from (select l.id, l.at, l.via, l.src, noti.nm(l.src) nm, l.who, l.topic, l.title, left(l.body->>'message', 600) msg, l.tries, l.state, l.why, l.next_at, l.done_at, l.seen_by
        from noti.log l where l.at >= d0 and l.at < d1 order by l.id desc limit 1000) q),
    'open', (select coalesce(jsonb_agg(to_jsonb(q) order by q.id desc), '[]') from (select l.id, l.at, l.via, l.src, noti.nm(l.src) nm, l.who, l.topic, l.title, left(l.body->>'message', 600) msg, l.tries, l.state, l.why, l.next_at
        from noti.log l where (l.state = 'fail' and l.seen_at is null and l.at > now() - interval '7 days') or l.state = 'again' order by l.id desc limit 100) q),
    'kinds', (select coalesce(jsonb_agg(to_jsonb(q) order by q.last desc nulls last), '[]') from (select n.src, n.nm, max(l.at) last, max(l.done_at) filter (where l.state = 'ok') ok, count(l.id) filter (where l.at > now() - interval '30 days') n30,
        count(l.id) filter (where l.state = 'fail' and l.at > now() - interval '30 days') f30, (array_agg(l.topic order by l.id desc) filter (where l.topic <> ''))[1] topic, (array_agg(l.via order by l.id desc))[1] via, (array_agg(l.state order by l.id desc))[1] st
        from (select src, nm from noti.name where src not like 'cron:%' and src not like 'github:%' and src !~ 'backup|record-keep|tg-relay' union select distinct l2.src, noti.nm(l2.src) from noti.log l2 where not exists (select 1 from noti.name x where x.src = l2.src)) n left join noti.log l on l.src = n.src group by n.src, n.nm) q),
    'rules', (select coalesce(jsonb_agg(to_jsonb(q) order by q.page, q.topic), '[]') from (select u.page, u.topic, noti.nm(u.page) nm, coalesce(r.on_, true) on_, coalesce(r.note, '') note, coalesce(r.by_, '') by_, r.at,
        (select count(*) from noti.log l where l.src = u.page and l.topic = u.topic and l.at > now() - interval '30 days') n30 from (select page, topic from noti.rule union select distinct src, topic from noti.log where via = 'page' and state <> 'fail') u left join noti.rule r using (page, topic)) q),
    'works', (select coalesce(jsonb_agg(jsonb_build_object('name', j.name, 'nm', noti.nm(j.name), 'ok', j.ok_at, 'fail', j.fail_at, 'fails', j.fails, 'why', j.why, 'bad', exists (select 1 from noti.bad_jobs() b where b.name = j.name)) order by j.fails desc, j.name), '[]') from noti.job j));
end $fn$;

create or replace function public.ntfy_rule_set(p_page text, p_topic text, p_on boolean, p_by text) returns boolean language sql security definer set search_path to 'pg_catalog', 'pg_temp' as $fn$
  insert into noti.rule (page, topic, on_, by_) select left(p_page, 80), p_topic, p_on, left(coalesce(p_by, ''), 40) where p_topic ~ '^[A-Za-z0-9_-]{1,64}$' and p_page <> ''
    on conflict (page, topic) do update set on_ = excluded.on_, by_ = excluded.by_, at = now() returning on_
$fn$;
-- 실패한 알림을 사람이 다시 보낸다 / 확인했다고 표시한다
create or replace function public.ntfy_again(p_id bigint, p_by text) returns boolean language plpgsql security definer set search_path to 'pg_catalog', 'pg_temp' as $fn$
begin
  update noti.log set tries = 1, seen_at = null, told_at = null, who = case when via = 'page' then who else left(coalesce(p_by, ''), 40) end where id = p_id and state in ('fail', 'again') and via <> 'job' and at > now() - interval '7 days';
  if not found then return false; end if;
  perform noti.post(p_id); return true;
end $fn$;
create or replace function public.ntfy_seen(p_by text) returns int language sql security definer set search_path to 'pg_catalog', 'pg_temp' as $fn$
  with u as (update noti.log set seen_at = now(), seen_by = left(coalesce(p_by, ''), 40) where state = 'fail' and seen_at is null returning 1) select count(*)::int from u
$fn$;

revoke all on all functions in schema noti from public, anon, authenticated;
revoke all on all tables in schema noti from public, anon, authenticated;
revoke all on function public.ntfy_send(jsonb), public.ntfy_state(bigint), public.ntfy_health(), public.ntfy_status(jsonb), public.ntfy_rule_set(text, text, boolean, text), public.ntfy_again(bigint, text), public.ntfy_seen(text) from public;
grant execute on function public.ntfy_send(jsonb), public.ntfy_state(bigint), public.ntfy_health(), public.ntfy_status(jsonb), public.ntfy_rule_set(text, text, boolean, text), public.ntfy_again(bigint, text), public.ntfy_seen(text) to anon, authenticated, service_role;

-- 사진 알림 : 화면이 올린 사진을 ntfy 가 주소로 보여 준다
do $$ begin
  insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types) values ('ntfy-photo', 'ntfy-photo', true, 2097152, array['image/jpeg', 'image/png', 'image/webp']) on conflict (id) do nothing;
  if not exists (select 1 from pg_policies where schemaname = 'storage' and tablename = 'objects' and policyname = 'ntfy-photo add') then
    create policy "ntfy-photo add" on storage.objects for insert to anon, authenticated with check (bucket_id = 'ntfy-photo');
  end if;
exception when others then raise warning '사진 보관함을 만들지 못했습니다 (알림 글은 정상): %', sqlerrm; end $$;

insert into noti.name (src, nm) values
  ('mold_change_notify', '금형교체 실측 기록'), ('qc_daily_notify', '품질 오늘 할 일'), ('spc_alert_notify', 'SPC 기준 미달'), ('pm_report_auto_daily', '월말결재 요청'), ('cnt_day_notify', '월말 재고 실사'), ('weak_time_notify', '특근 점검표'),
  ('close_sync_daily', '생산일보 자동 보정'), ('std_check_notify', '5대표준류 점검'), ('restart_lot_notify', '재가동 로트 끊기'), ('improvement_notify', '개선과제 대장'), ('weekly_report_notify', '주간 회의 자료'), ('check_auto_close', '생산일보 마감 누락'),
  ('close_missing_notify', '마감 미등록 설비'), ('qc_item_map_watch', '공정검사 품목 연결'), ('machine_uncheck_notify', '일상점검 없이 생산 중'), ('machine_uncheck_recap', '일상점검 누락 집계'), ('qc_insp_recap', '공정검사 누락 집계'),
  ('mold_pm_alert', '금형 점검 시기'), ('iqc_uninspected_notify', '수입검사 전 소재 사용'), ('mes_spec_mismatch_notify', '소재 규격 불일치'), ('material_attachment_fp', '규격이 다른 소재 장착'), ('mes_feed_watch', 'MES 소재 자료 미도착'), ('mes_live_watch', 'MES 실시간 자료 멈춤'),
  ('defect_alert_send', '불량 등록'), ('ntfy_relay', '생산일보 마감 (예비 발송)'), ('noti.tell', '알림 전달 실패 안내'),
  ('prod-close-notify', '생산일보 마감'), ('wo-change-notify', '작업지시 변경'), ('qc-daily-notify', '품질 오늘 할 일'), ('daily-digest', '현장 점검 요약'), ('eval-reminder', '평가 일정'), ('training-notify', '교육 일정'), ('spc-alert', 'SPC 경고 그림'),
  ('audit-backup', '접속기록 백업'), ('std-check-backup', '5대표준류 백업'), ('record-keep', '월 기록 보관'), ('tg-relay/sendMessage', '텔레그램 발송'),
  ('cron:prod-auto-close', '생산일보 자동 마감 실행'), ('cron:prod-brief', '생산관리 브리핑 실행'), ('cron:prod-wo', '금일 작업지시 실행'), ('cron:prod-close-check', '생산일보 마감 확인'), ('cron:prod-close-missing', '마감 미등록 설비'), ('cron:prod-close-sync', '생산일보 자동 보정'),
  ('cron:wo-change', '작업지시 변경'), ('cron:insp-uncheck-display', '초중종 화면 알람'), ('cron:auto_check_alert', '점검 화면 알람'), ('cron:keep-monthly-archive', '월 기록 보관'), ('cron:machine_item', '설비별 품목 기록'), ('cron:machine-idle', '비가동 설비 자동 등록'),
  ('cron:rollup-shot-count', '타발수 집계'), ('cron:stock-daily-fix', '재고 자동 보정'), ('cron:env_log', '온습도 기록 정리'), ('cron:expire_call_light', '경광등 호출 정리'), ('cron:purge', '오래된 기록 정리'), ('cron:noti-check', '알림 도착 확인'),
  ('github:evening', '생산일보 자동 마감'), ('github:morning', '생산일보 자동 마감 (아침)'), ('github:brief', '생산관리 브리핑'), ('github:wo', '금일 작업지시'), ('pm_brief.mjs', '생산관리 브리핑·작업지시'),
  ('P_machine_check.html', '생산설비 일상점검'), ('P_mold_check.html', '금형 일상점검'), ('QC_machine_check.html', '검사기 일상점검'), ('wash_machine_check.html', '세척기 일상점검'), ('safety_check.html', '안전점검'), ('std_check.html', '5대표준류 평가'),
  ('shipment_raceway.html', '레이스웨이 출하'), ('shipment_general.html', '일반 출하'), ('request_outgoing.html', '출하의뢰'), ('material_upload.html', '소재입고 등록'), ('meeting.html', '회의록'), ('mes_work.html', '생산현황(MES)'), ('mes_history.html', 'MES 이력'), ('mes_settings.html', 'MES 설정'),
  ('mold_parts.html', '금형부품'), ('env_dashboard.html', '환경 모니터링'), ('mes_kiosk.html', '호기 화면 호출'), ('defect.html', '불량관리'), ('doc_review.html', '전자열람'), ('quality_dx.html', '품질 DX'), ('safety_voice.html', '안전보건 의견'), ('worker_voice.html', '근로자 의견청취'),
  ('QC_machine_daily_report.html', '검사기 작업일보 호출'), ('leave_request_백업_연차.html', '근무계획'), ('cardcar.html', '부서차량'), ('daily-production-report', '생산관리 브리핑 (직접 보내기)'), ('daily-production-report/close', '생산일보 마감 (사람이 저장)'), ('mold_periodic_inspection', '금형 정기점검·세척')
  on conflict (src) do update set nm = excluded.nm;
-- 화면 알림 : 지금 서버에 등록된 방을 읽어 목록을 만든다. 교환 15분 전(MES)은 설비마다 되풀이되어 꺼 둔다
insert into noti.rule (page, topic, on_, note)
  select distinct on (m.page, x.t) m.page, x.t, not (m.g = 'mes_chk_ntfy' and x.c ~ '^\d+$'), case when m.g = 'mes_chk_ntfy' then case when x.c ~ '^\d+$' then '교환 ' || x.c || '분 전 (화면이 열려 있는 PC마다)' else '소재확인을 저장할 때' end
      when m.note <> '' then m.note else case x.c when 'leave' then '연차를 등록할 때' when 'overtime' then '연장근무를 보고할 때' when 'always' then '저장할 때마다' when '부품제작시' then '부품을 제작했을 때' when '부품장착시' then '부품을 장착했을 때' else coalesce(x.c, '') end end
    from (values ('p_chk_ntfy', 'P_machine_check.html', 'NG가 있을 때'), ('qc_chk_ntfy', 'QC_machine_check.html', 'NG가 있을 때'), ('w_chk_ntfy', 'wash_machine_check.html', 'NG가 있을 때'), ('safety_check_noti_settings', 'safety_check.html', 'NG가 있을 때'),
      ('rw_ntfy', 'shipment_raceway.html', '출하를 등록할 때'), ('gn_ntfy', 'shipment_general.html', '출하를 등록할 때'), ('mat_chk_ntfy', 'material_upload.html', '업체가 입고를 등록할 때'), ('meeting_noti_settings', 'meeting.html', '회의록을 저장할 때'),
      ('mold_part_noti_settings', 'mold_parts.html', ''), ('leave_ntfy', 'leave_request_백업_연차.html', ''), ('mes_chk_ntfy', 'mes_work.html', '')) m(g, page, note)
    join public.common_code c on c.code_group = m.g and left(c.code_value, 1) in ('[', '{')
   cross join lateral (select coalesce(r->>'topic', r->>'room') t, coalesce(r->>'condition', r->>'cond') c from jsonb_array_elements(case when left(c.code_value, 1) = '[' then c.code_value::jsonb else coalesce(c.code_value::jsonb->'ntfy_rules', '[]') end) r) x
   where x.t ~ '^[A-Za-z0-9_-]{1,64}$'
  on conflict (page, topic) do nothing;
-- 사람이 일보를 저장할 때의 마감 알림은 17:10·다음날 08:00 자동 알림과 내용이 같아 꺼 둔다
insert into noti.rule (page, topic, on_, note) values ('daily-production-report/close', '<현장방>', false, '사람이 일보를 저장할 때 (17:10·08:00 자동 마감 알림과 같은 내용)'), ('daily-production-report', '<현장방>', true, '생산관리 화면에서 [알림 보내기]를 누를 때'),
    ('mold_periodic_inspection', '<현장방>', true, '하루 한 번, 정기점검·세척 시기가 된 금형이 있을 때'), ('pm_brief.mjs', '<현장방>', true, '08:30(수 08:00) 생산관리 브리핑 · 09:30 금일 작업지시') on conflict (page, topic) do nothing;
-- 알림방 이름은 서버 설정에만 둔다. 공개 저장소에는 적지 않는다
insert into noti.meta (key, value) values ('cfg', '{"topic":"<알림방>"}') on conflict (key) do nothing;
insert into noti.meta (key, value) values ('installed', '1') on conflict (key) do nothing;

do $$ begin
  if not exists (select 1 from pg_trigger where tgname = 'noti_on_queue' and tgrelid = 'net.http_request_queue'::regclass) then
    create trigger noti_on_queue after insert on net.http_request_queue for each row execute function noti.on_queue();
  end if;
end $$;
-- 설치 확인 : 시험 알림을 대기열에 넣어 기록되는지 보고 되돌린다 (실제로 나가지 않는다)
do $$ declare n int; begin
  begin
    perform net.http_post(url := 'https://ntfy.sh/', body := '{"topic":"x","title":"설치 확인"}'::jsonb);
    select count(*) into n from noti.log where title = '설치 확인';
    raise exception 'noti-ok-%', n;
  exception when others then
    if sqlerrm <> 'noti-ok-1' then raise exception '알림 기록 장치가 작동하지 않습니다: %', sqlerrm; end if;
  end;
end $$;
select cron.schedule('noti-check', '* * * * *', 'select noti.check()');
