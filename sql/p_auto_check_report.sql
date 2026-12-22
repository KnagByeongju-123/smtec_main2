-- 일상점검 월말결재에 '49호기 자동화장치 점검표' 등록
-- Supabase 대시보드 > SQL Editor 에 붙여넣고 한 번 실행하세요. (여러 번 실행해도 안전 · 기존 점검표/결재선은 건드리지 않음)
-- 먼저 sql/p_auto_check.sql 이 실행되어 있어야 합니다.
insert into public.p_check_template
  (code, name, source_table, source_url, date_col, result_col, machine_col, inspector_col, ng_count_col, memo_col, display_order, is_active)
values
  ('AUTO49', '49호기 자동화장치 점검표', 'p_auto_check',
   'https://knagbyeongju-123.github.io/smtec_main2/P_machine_check.html?tab=auto',
   'check_date', 'result', 'ho', 'inspector', 'ng_count', 'memo', 12, true)
on conflict (code) do nothing;

-- 결재선은 빈칸으로 만들고, 결재자는 월말결재 화면 > 설정 탭에서 지정합니다.
insert into public.p_check_approval_route (template_code) values ('AUTO49')
on conflict (template_code) do nothing;

select code, name, display_order from public.p_check_template where code = 'AUTO49';
