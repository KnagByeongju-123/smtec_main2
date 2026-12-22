-- 자동화장치 점검(49호기 트랜스퍼 일·주·월) 기록 테이블
-- Supabase 대시보드 > SQL Editor 에 붙여넣고 한 번만 실행하세요. (여러 번 실행해도 안전)
-- 사용 화면: P_machine_check.html > 🤖 자동화 탭 (auto_check.js)
create table if not exists public.p_auto_check (
  id          bigint generated always as identity primary key,
  check_date  date        not null,
  check_time  text,
  ho          text        not null,                                   -- 호기 번호 ('49')
  cycle       text        not null check (cycle in ('d','w','m')),    -- d=일일 w=주간 m=월간
  inspector   text        not null,
  items       jsonb       not null default '{}'::jsonb,               -- {"d1":"O","d2":"T","d3":"X"}  O=정상 T=점검요(△) X=고장
  ng_count    integer     not null default 0,                         -- 점검요+고장 건수
  result      text        not null default 'OK',                      -- OK / NG
  memo        text,
  created_at  timestamptz not null default now(),
  unique (check_date, ho, cycle)                                      -- 하루 1건 (같은 날 다시 저장하면 수정)
);

alter table public.p_auto_check enable row level security;
grant select, insert, update on public.p_auto_check to anon;

-- 기존 점검 테이블처럼 화면에서 읽기·쓰기 허용 (삭제는 허용하지 않음)
drop policy if exists "p_auto_check_select" on public.p_auto_check;
drop policy if exists "p_auto_check_insert" on public.p_auto_check;
drop policy if exists "p_auto_check_update" on public.p_auto_check;
create policy "p_auto_check_select" on public.p_auto_check for select to anon using (true);
create policy "p_auto_check_insert" on public.p_auto_check for insert to anon with check (true);
create policy "p_auto_check_update" on public.p_auto_check for update to anon using (true) with check (true);

notify pgrst, 'reload schema';
