-- ============================================================
--  점검표 월말결재 자동 작성 + 결재 대기 알림          (2026-12-29)
--   평일 08:35 (cron pm-report-auto-daily) · 전에는 설비 정기점검표 하나만 만들고 알렸다
--    ① 결재선에 작성자가 있는 점검표마다 지난달 보고서가 없으면 만든다
--       지난달 점검 기록이 하나도 없으면 만들지 않고, 만든 날 알림에 이름만 적는다
--    ② 아직 끝나지 않은 결재를 사람별로 모아 하루 한 통 알린다 (결재선이 없는 점검표는 뺀다)
--   알림방 이름은 서버 설정(kv_store 의 pm:pm_ntfy_cfg)에만 둔다. 공개 저장소에는 적지 않는다.
--   확인만 할 때 : select public.pm_report_auto_daily(true)   -- 만들지도 보내지도 않음
-- ============================================================
create or replace function public.pm_report_auto_daily(p_dry boolean default false) returns jsonb
language plpgsql security definer set search_path to 'public' as $function$
declare
  v_kst   timestamp := now() at time zone 'Asia/Seoul';
  v_prev  date := (date_trunc('month', v_kst) - interval '1 month')::date;
  v_y     smallint := extract(year from v_prev)::smallint;
  v_m     smallint := extract(month from v_prev)::smallint;
  v_new   text[] := '{}'; v_none text[] := '{}'; v_fail text[] := '{}'; v_lines text[] := '{}';
  v_topic text; v_enabled boolean; v_title text; v_n bigint; v_wait int := 0; r record;
begin
  for r in
    select t.code, t.source_table, t.date_col, regexp_replace(regexp_replace(t.name, ' (일상|일일)?점검표$', ''), '표$', '') nm
      from p_check_template t join p_check_approval_route a on a.template_code = t.code and coalesce(a.step1_name, '') <> ''
     where t.is_active and not exists (select 1 from p_monthly_report m where m.template_code = t.code and m.target_year = v_y and m.target_month = v_m)
     order by t.display_order, t.code
  loop
    begin
      v_n := null;   -- 원본이 표가 아닌 점검표(설비 정기점검표)는 건수를 셀 수 없으므로 그대로 만든다
      if to_regclass(format('public.%I', r.source_table)) is not null then
        execute format('select count(*) from public.%I where %I >= $1 and %I < $2', r.source_table, r.date_col, r.date_col) into v_n using v_prev, (v_prev + interval '1 month')::date;
      end if;
      if v_n = 0 then v_none := v_none || r.nm;
      else
        if not p_dry then perform refresh_monthly_report(r.code, v_y, v_m); end if;
        v_new := v_new || r.nm;
      end if;
    exception when others then v_fail := v_fail || (r.nm || ' (' || sqlerrm || ')');
    end;
  end loop;

  for r in
    select who, st, sum(c)::int c, string_agg(nm || ' ' || ms, ', ' order by ord, nm, yy) docs
      from (select coalesce(nullif(m.next_approver_name, ''), a.step1_name) who,
                   case when m.status = 'REJECTED' then '반려 재작성' else (array['작성', '검토', '확인', '승인'])[m.current_step] end st,
                   regexp_replace(regexp_replace(t.name, ' (일상|일일)?점검표$', ''), '표$', '') nm, t.display_order ord, m.target_year yy, count(*) c,
                   case when m.target_year <> v_y then right(m.target_year::text, 2) || '년 ' else '' end || string_agg(m.target_month::text, '·' order by m.target_month) || '월' ms
              from p_monthly_report m join p_check_template t on t.code = m.template_code join p_check_approval_route a on a.template_code = m.template_code and coalesce(a.step1_name, '') <> ''
             where m.status <> 'COMPLETED' group by 1, 2, 3, 4, 5) q
     group by who, st order by who, min(array_position(array['반려 재작성', '작성', '검토', '확인', '승인'], st))
  loop
    v_lines := v_lines || format('• %s %s %s건: %s', r.who, r.st, r.c, r.docs); v_wait := v_wait + r.c;
  end loop;
  if cardinality(v_new) > 0 then
    v_lines := format('%s월 보고서를 %s: %s', v_m, case when p_dry then '만들 예정' else '새로 만들었습니다' end, array_to_string(v_new, ', ')) || v_lines;
    if cardinality(v_none) > 0 then v_lines := v_lines || format('※ %s월 점검 기록이 없어 만들지 않음: %s', v_m, array_to_string(v_none, ', ')); end if;
  end if;
  if cardinality(v_fail) > 0 then v_lines := v_lines || ('⚠ 만들지 못함: ' || array_to_string(v_fail, ', ')); end if;

  select coalesce(value->>'topic', '<알림방>'), coalesce((value->>'enabled')::boolean, true) into v_topic, v_enabled from kv_store where key = 'pm:pm_ntfy_cfg';
  v_topic := coalesce(v_topic, '<알림방>'); v_enabled := coalesce(v_enabled, true);
  v_title := '[보고서결재] 월말 점검표 결재 대기 ' || v_wait || '건';
  if cardinality(v_lines) > 0 and not p_dry and v_enabled then
    perform net.http_post(url := 'https://ntfy.sh', headers := '{"Content-Type":"application/json"}'::jsonb, timeout_milliseconds := 10000,
      body := jsonb_build_object('topic', v_topic, 'title', v_title, 'message', array_to_string(v_lines, E'\n') || E'\n※ 일상점검 월말결재 화면의 결재함에서 사인하세요. 설비 정기점검은 설비정기점검 화면의 보고서결재 탭입니다.', 'tags', jsonb_build_array('memo'), 'priority', 3,
        'click', 'https://knagbyeongju-123.github.io/smtec_main2/approval_report.html'));
  end if;
  return jsonb_build_object('ok', cardinality(v_fail) = 0, 'dry', p_dry, 'sent', cardinality(v_lines) > 0 and not p_dry and v_enabled, 'topic', v_topic, 'prev_month', format('%s-%s', v_y, v_m),
    'created', to_jsonb(v_new), 'no_record', to_jsonb(v_none), 'failed', to_jsonb(v_fail), 'title', v_title, 'lines', to_jsonb(v_lines));
end $function$;
