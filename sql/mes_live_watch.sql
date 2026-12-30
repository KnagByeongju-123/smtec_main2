-- ============================================================
--  MES 실시간 자료 멈춤 알림                          (2026-12-30)
--   MES 설비현황(machine_status)은 현장 PC 의 프로그램이 약 3분마다 보낸다 (평일 07:30쯤부터 17시 무렵까지).
--   이것이 멈추면 트윈팩토리·생산현황은 옛 값을 그대로 보여 주고, 30분이 지나면 초·중·종물 미실시 알람도 울리지 않는데
--   멈춘 것을 알려 주는 알림이 없었다 (12/30 13:11 에 멈춘 것을 화면을 보고서야 알았다).
--    ① 오늘 들어오던 자료가 20분 넘게 끊기면 평일 08:30 ~ 17:00 에 한 번
--    ② 아침부터 한 번도 안 들어오면 08:30 부터 한 번. 사람이 저장한 생산설비 일상점검이 있는 날에만 보낸다
--       (달력에 없는 회사 휴무일에 울리지 않게 : 12/4(금)은 점검도 생산도 없었다)
--    ③ 알린 그날 다시 들어오면 한 번
--    ④ 하루에 세 번까지만 (자꾸 끊겨도 네 번째부터는 보내지 않는다)
--   설비 비가동 알림이 아니다 : 설비가 모두 서 있어도 자료가 들어오고 있으면 보내지 않는다.
--   알림방은 「MES 소재 자료 미도착」과 같다 (kv_store 의 mes_feed_watch_v1 → topic). 보낸 기록은 「알림 발송 현황」 화면.
--   운영 서버 적용 : 2026-12-30 15:28
--   확인만 할 때 : select public.mes_live_watch(false)
--   끄기         : select cron.unschedule('mes-live-watch');
--   되돌리기     : 위 끄기 + drop function public.mes_live_watch(boolean, timestamptz);
--                  delete from noti.name where src = 'mes_live_watch'; delete from noti.meta where key = 'mes_live';
-- ============================================================
create or replace function public.mes_live_watch(p_send boolean default true, p_now timestamptz default now()) returns text
language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $fn$
declare
  t timestamp := p_now at time zone 'Asia/Seoul'; d date := t::date; dow text[] := '{일,월,화,수,목,금,토}';
  u timestamptz; k timestamp; shot timestamp; run int; mins int; n int; st jsonb; opened boolean; was timestamp; ttl text; msg text; pri int := 4; tag text := 'warning';
begin
  -- 25행이 한꺼번에 바뀌므로 가운데 값이 마지막으로 들어온 시각이다 (한두 행이 따로 남거나 바뀌어도 흔들리지 않게)
  select percentile_disc(0.5) within group (order by updated_at), max(last_shot_at) at time zone 'Asia/Seoul', count(*) filter (where machine_status = 'N')
    into u, shot, run from machine_status where not coalesce(is_virtual, false);
  k := u at time zone 'Asia/Seoul'; mins := greatest(0, floor(extract(epoch from p_now - u) / 60))::int;
  -- 상태 : day 마지막으로 알린 날, n 그날 알린 횟수, stop 그때 멈춰 있던 시각, open 아직 다시 들어오지 않음
  select value into st from noti.meta where key = 'mes_live'; st := coalesce(st, '{}');
  opened := coalesce((st->>'open')::boolean, false); n := case when st->>'day' = d::text then coalesce((st->>'n')::int, 0) else 0 end;

  if u > p_now - interval '20 minutes' then
    if not opened then return '정상 · 마지막 자료 ' || to_char(k, 'HH24:MI'); end if;
    st := st || '{"open":false}';
    if n = 0 or t::time >= '17:00' then      -- 지난 날 알린 것이 아침에 정상으로 들어왔으면 조용히 닫는다
      if p_send then update noti.meta set value = st, at = p_now where key = 'mes_live'; end if;
      return '정상 · 마지막 자료 ' || to_char(k, 'HH24:MI') || ' (다시 들어옴)';
    end if;
    was := (st->>'stop')::timestamptz at time zone 'Asia/Seoul'; pri := 3; tag := 'white_check_mark';
    ttl := 'MES 실시간 자료가 다시 들어옵니다';
    msg := coalesce(case when was::date < d then to_char(was, 'MM/DD') || '(' || dow[extract(dow from was)::int + 1] || ') ' else '' end || to_char(was, 'HH24:MI') || ' 이후 멈췄던 자료가 ', '') || to_char(k, 'HH24:MI') || '쯤부터 다시 들어옵니다.';
  else
    if t::time < '08:30' or t::time >= '17:00' then return '근무시간이 아님 · 마지막 자료 ' || coalesce(to_char(k, 'MM/DD HH24:MI'), '없음'); end if;
    if opened and n > 0 then return '이미 알림 · 마지막 자료 ' || coalesce(to_char(k, 'MM/DD HH24:MI'), '없음'); end if;
    if n >= 3 then return '오늘 세 번 알림 · 더 보내지 않음'; end if;
    if k::date = d then
      ttl := 'MES 실시간 자료가 멈췄습니다';
      msg := '마지막 자료: ' || to_char(k, 'HH24:MI') || ' (' || case when mins < 60 then mins || '분' else mins / 60 || '시간 ' || mins % 60 || '분' end || ' 전)'
        || E'\n' || case when run > 0 then '멈출 때 가동 중이던 설비 ' || run || '대' else '멈출 때 가동 중인 설비 없음' end || coalesce(' · 마지막 타발 ' || case when shot::date = d then to_char(shot, 'HH24:MI') else to_char(shot, 'MM/DD HH24:MI') end, '')
        || E'\n트윈팩토리와 생산현황이 ' || to_char(k, 'HH24:MI') || ' 값에 멈춰 있습니다. ' || case when mins < 30 then '30분이 지나면 ' else '' end || '초·중·종물 미실시 알람도 울리지 않습니다.'
        || E'\nMES 자료를 보내는 PC가 켜져 있는지, 프로그램이 멈추지 않았는지 확인해 주세요.' || case when run = 0 then ' 생산이 끝나 끈 것이면 그대로 두셔도 됩니다.' else '' end;
      if run = 0 then pri := 3; end if;
    else
      if not exists (select 1 from p_machine_check where check_date = d and coalesce(inspector, '') <> '' and inspector not like 'MES%') then return '오늘 자료 없음 · 사람이 저장한 일상점검이 아직 없어 기다림'; end if;
      ttl := '오늘 MES 실시간 자료가 안 들어왔습니다';
      msg := '마지막 자료: ' || coalesce(to_char(k, 'MM/DD') || '(' || dow[extract(dow from k)::int + 1] || ') ' || to_char(k, 'HH24:MI'), '없음')
        || E'\n트윈팩토리와 생산현황이 그때 값을 보여 주고 있고, 초·중·종물 미실시 알람도 울리지 않습니다.'
        || E'\nMES 자료를 보내는 PC가 켜져 있는지, 프로그램이 멈추지 않았는지 확인해 주세요.';
    end if;
    if n = 2 then msg := msg || E'\n오늘 세 번째입니다. 또 끊겨도 오늘은 더 알리지 않습니다.'; end if;
    st := jsonb_build_object('day', d, 'n', n + 1, 'stop', u, 'open', true);
  end if;

  if not p_send then return '보내지 않음' || E'\n' || ttl || E'\n' || msg; end if;
  perform net.http_post(url := 'https://ntfy.sh/', headers := '{"Content-Type":"application/json"}'::jsonb,
    body := jsonb_build_object('topic', (select value->>'topic' from kv_store where key = 'mes_feed_watch_v1'), 'title', ttl, 'message', msg, 'priority', pri, 'tags', jsonb_build_array(tag)));
  insert into noti.meta (key, value, at) values ('mes_live', st, p_now) on conflict (key) do update set value = excluded.value, at = excluded.at;
  return '보냄 · ' || ttl;
end $fn$;
revoke all on function public.mes_live_watch(boolean, timestamptz) from public, anon, authenticated;
insert into noti.name (src, nm) values ('mes_live_watch', 'MES 실시간 자료 멈춤') on conflict (src) do update set nm = excluded.nm;
select cron.schedule('mes-live-watch', '*/5 23,0-7 * * *', $$select public.run_if_weekday('select public.mes_live_watch()')$$);   -- 08:00 ~ 16:55, 5분마다 (토·일·공휴일은 건너뜀)
