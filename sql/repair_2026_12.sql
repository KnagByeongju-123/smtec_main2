-- 2026-12-29 고장 난 기능 수리 (서버 쪽) — 운영 DB 적용 완료 (migration: repair_weekly_notify_leave_requests_tmp_job)
--  ① 주간 회의 자료 알림: 소재불량이 없는 주에 멈추던 오류
--  ② 연차·휴가 신청(근무계획 화면)이 저장될 표 leave_requests — 지운 기록 보관(keep)도 걸려 있음
--  ③ 11/23~27 한 주만 쓰려던 17시 자동마감 예약 정리 (되살리려면: daily-production-report/supabase/sql/auto_close_cron.sql 의 주석 참고)
--  <알림방> 은 실제 ntfy 방 이름으로 바꿔 실행한다 (공개 저장소라 적지 않음)

-- ① 주간 회의 자료 알림 : 목록이 비면 weekly_report 가 null 을 돌려주는데, 그 개수를 세다가 멈췄다
create or replace function public.weekly_report_notify() returns text
language plpgsql security definer set search_path = public set statement_timeout = '60s' as $fn$
-- 월요일 아침: 지난주 회의 자료 요약 + 링크
declare d date := (now() at time zone 'Asia/Seoul')::date; f date; r jsonb; ow jsonb; dw jsonb; oc jsonb; op jsonb; msg text;
  e constant jsonb := '[]';
begin
  f := d - ((extract(isodow from d)::int - 1)) - 7;
  r := weekly_report(f)::jsonb;
  ow := case when jsonb_typeof(r->'oee_weeks') = 'array' then r->'oee_weeks' else e end;
  dw := case when jsonb_typeof(r->'defect_weeks') = 'array' then r->'defect_weeks' else e end;
  oc := ow->-1; op := ow->-2;
  msg := 'OEE '||coalesce(oc->>'oee','-')||'% (전주 '||coalesce(op->>'oee','-')||'%)'||E'\n'
      || '공정불량 '||coalesce(dw->-1->>'qty','0')||'EA (전주 '||coalesce(dw->-2->>'qty','0')||'EA)'||E'\n'
      || '불량 1위 '||coalesce((r->'defect_models'->0->>'nm')||' '||(r->'defect_models'->0->>'qty')||'EA','-')||E'\n'
      || '정지 1위 '||coalesce((r->'stops'->0->>'nm')||' '||round((r->'stops'->0->>'mins')::numeric/60,1)||'시간','-')||E'\n'
      || '소재불량 '||jsonb_array_length(case when jsonb_typeof(r->'mat') = 'array' then r->'mat' else e end)
      ||'건 · 출하 NG '||coalesce(r->'ship'->>'ng','0')
      ||'건 · 공정능력 미달 '||jsonb_array_length(case when jsonb_typeof(r->'spc') = 'array' then r->'spc' else e end)||'항목';
  perform net.http_post(url := 'https://ntfy.sh/', headers := jsonb_build_object('Content-Type','application/json'),
    body := jsonb_build_object('topic','<알림방>','priority',3,'tags',jsonb_build_array('clipboard'),
      'title','주간 품질·생산 회의 자료 ('||to_char(f,'MM/DD')||'~'||to_char(f+6,'MM/DD')||')',
      'message', msg,
      'click','https://knagbyeongju-123.github.io/smtec_main2/weekly_report.html?w='||f));
  return msg;
end $fn$;

-- ② 근무계획 화면(연차·휴가 신청)이 저장할 표
create table if not exists public.leave_requests (
  id bigint generated always as identity primary key,
  request_date date, dept text, name text, position text,
  leave_type text, start_date date, end_date date, days numeric(5,1),
  reason text, writer text, write_date date,
  reviewer text, review_date date,
  confirmer text, confirm_date date,
  approver text, approve_date date,
  status text not null default '작성',
  created_at timestamptz not null default now()
);
comment on table public.leave_requests is '연차·휴가·지각·조퇴·외출 신청 (근무계획 화면)';
create index if not exists leave_requests_req on public.leave_requests (request_date desc);
create index if not exists leave_requests_period on public.leave_requests (start_date, end_date);
alter table public.leave_requests enable row level security;
drop policy if exists lr_all on public.leave_requests;
create policy lr_all on public.leave_requests for all using (true) with check (true);
revoke truncate, references, trigger on public.leave_requests from anon, authenticated;
grant select, insert, update, delete on public.leave_requests to anon, authenticated;
do $do$ begin
  if not exists (select 1 from pg_trigger where tgrelid = 'public.leave_requests'::regclass and tgname = 'keep_on_delete') then
    create trigger keep_on_delete after delete on public.leave_requests referencing old table as old_rows
      for each statement execute function keep.on_delete('copy', 'id', '0');
  end if;
end $do$;
notify pgrst, 'reload schema';

-- ③ 11/23~27 한 주만 쓰려고 만든 17시 자동마감 예약이 남아 해마다 11/24~27 에 다시 실행된다 → 정리
do $do$ begin
  if exists (select 1 from cron.job where jobname = 'prod-auto-close-1700-tmp' and schedule = '0 8 24-27 11 *') then
    perform cron.unschedule('prod-auto-close-1700-tmp');
  end if;
end $do$;
