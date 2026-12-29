-- ============================================================
--  MES 소재 자료 미도착 알림                          (2026-12-29)
--   매일 아침 07:30쯤 현장 PC 가 소재사용(raw_use)·입고(raw_receipt)·투입현황(raw_inventory)을 보낸다.
--   보낼 때마다 최근 14일치를 다시 보내므로, 멈춘 것을 14일 안에만 알면 빠지는 날이 없다
--   (2026-09-03 ~ 09-30 은 멈춘 것을 몰라 18일치가 빠졌다)
--    ① 오늘 들어온 것이 없으면 평일 08:10·10:10·13:10·16:10 에 알림 (들어올 때까지)
--    ② 생산은 있는데 소재사용이 없는 날이 최근 60일 안에 있으면 그 날짜를 한 번 알림
--   확인만 할 때 : select public.mes_feed_watch(false)
-- ============================================================
create or replace function public.mes_feed_watch(p_send boolean default true, p_now timestamptz default now()) returns text
language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $fn$
declare
  t timestamp := p_now at time zone 'Asia/Seoul'; d date := t::date;
  u timestamp; r timestamp; i timestamp; last timestamp; late text; sent jsonb; gap text; n int; ttl text; msg text; dow text[] := '{일,월,화,수,목,금,토}';
begin
  select max(updated_at) at time zone 'Asia/Seoul' into u from raw_use where updated_at <= p_now;
  select max(updated_at) at time zone 'Asia/Seoul' into r from raw_receipt where updated_at <= p_now;
  select max(updated_at) at time zone 'Asia/Seoul' into i from raw_inventory where updated_at <= p_now;
  late := concat_ws(', ', case when u is null or u::date < d then '소재사용' end, case when r is null or r::date < d then '입고' end, case when i is null or i::date < d then '투입현황' end);
  if late <> '' then
    last := least(u, r, i);
    ttl := 'MES 소재 자료가 안 들어왔습니다';
    msg := '안 들어온 것: ' || late || E'\n마지막 도착: ' || coalesce(to_char(last, 'MM/DD') || '(' || dow[extract(dow from last)::int + 1] || ') ' || to_char(last, 'HH24:MI'), '없음')
      || E'\n매일 아침 7시 반에 자료를 보내는 PC가 켜져 있는지, 프로그램이 멈추지 않았는지 확인해 주세요.'
      || case when last::date + 14 >= d then E'\n' || to_char(last::date + 14, 'MM/DD') || '까지 다시 켜면 빠지는 날이 없습니다 (켤 때마다 최근 14일치를 다시 보냄).'
              else E'\n멈춘 지 14일이 넘어 다시 켜도 빠지는 날이 생깁니다. 조회 기간을 늘려 한 번 실행해야 합니다.' end;
  else
    select value->'gap' into sent from kv_store where key = 'mes_feed_watch_v1'; sent := coalesce(sent, '{}');
    select string_agg(to_char(g.x, 'MM/DD') || '(' || g.c || '건)', ', ' order by g.x), count(*) into gap, n
      from (select p.ymd::date x, count(*) c from daily_production p where p.ymd::date between d - 60 and d - 1 and coalesce(p.shot_qty, 0) > 0 group by 1) g
     where not exists (select 1 from raw_use w where w.use_date = g.x) and not sent ? to_char(g.x, 'YYYY-MM-DD');
    if n = 0 then return '정상 · 마지막 도착 ' || to_char(least(u, r, i), 'MM/DD HH24:MI'); end if;
    ttl := 'MES 소재사용 자료 빠진 날 ' || n || '일';
    msg := '생산은 있는데 소재사용 자료가 없는 날: ' || gap || E'\n자료를 보내는 프로그램을 그 날짜부터 다시 보내도록 한 번 실행해 주세요. 그대로 두면 이 날 생산품은 소재 입고번호로 추적할 수 없습니다.';
  end if;
  if not p_send then return '보내지 않음' || E'\n' || ttl || E'\n' || msg; end if;
  perform net.http_post(url := 'https://ntfy.sh/', headers := '{"Content-Type":"application/json"}'::jsonb,
    body := jsonb_build_object('topic', (select value->>'topic' from kv_store where key = 'mes_feed_watch_v1'), 'title', ttl, 'message', msg, 'priority', 4, 'tags', jsonb_build_array('warning')));
  if late = '' then
    update kv_store set value = jsonb_set(value, '{gap}', sent || (select jsonb_object_agg(to_char(g.x, 'YYYY-MM-DD'), to_char(t, 'YYYY-MM-DD HH24:MI'))
      from (select distinct p.ymd::date x from daily_production p where p.ymd::date between d - 60 and d - 1 and coalesce(p.shot_qty, 0) > 0) g where not exists (select 1 from raw_use w where w.use_date = g.x))) where key = 'mes_feed_watch_v1';
  end if;
  return '보냄 · ' || ttl;
end $fn$;
revoke all on function public.mes_feed_watch(boolean, timestamptz) from public, anon, authenticated;
-- 알림방 이름은 서버 설정(kv_store 의 mes_feed_watch_v1 → topic)에만 둔다. 공개 저장소에는 적지 않는다.
insert into public.kv_store (key, value) values ('mes_feed_watch_v1', '{"topic":"<알림방>","gap":{}}') on conflict (key) do nothing;
select cron.schedule('mes-feed-watch-am', '10 23 * * 0-4', $$select public.run_if_weekday('select public.mes_feed_watch()')$$);      -- 평일 08:10
select cron.schedule('mes-feed-watch-day', '10 1,4,7 * * 1-5', $$select public.run_if_weekday('select public.mes_feed_watch()')$$);   -- 평일 10:10 · 13:10 · 16:10
