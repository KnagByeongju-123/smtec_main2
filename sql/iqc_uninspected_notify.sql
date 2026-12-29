-- 수입검사 미완료 소재 투입 알림 (2026-12-28)
--  PIMMES 현재 소재로트(machine_status)의 수입검사 판정을 찾아, OK 가 아니면 ntfy 품질방(taejin_qc_call)에 1회 발송.
--  PIMMES 에는 아무것도 쓰지 않는다.
--  판정 찾는 순서
--   ① 우리 입고 등록(raw_material_receipt): 로트 + 중량
--   ② PIMMES 입고 기록(raw_receipt): 업체·규격·입고일(±3일) - 송원테크·한국금속처럼 PIMMES 로트 표기가 성적서와 다른 업체용
--   ③ 둘 다 없으면(당일 입고 등 아직 동기화 전): 그 품번이 쓰는 규격의 미검사 입고분이 있을 때만 "확인 필요"

-- 코일 1개의 판정 v
--  ok=합격 · bad=미검사/불합격 · maybe=미검사 소재일 수 있음 · nocert=구매 소재인데 수입검사 기록 없음
--  free=사급이고 수입검사 기록 없음(알림 안 함) · none=근거 없음(알림 안 함)
create or replace function public.iqc_coil_verdict(p_lot text, p_w numeric, p_item text)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $function$
declare
  v_lot text := regexp_replace(upper(trim(coalesce(p_lot,''))), '\s*외\s*\d+$', '');
  j jsonb; p record; c record; v_free boolean;
begin
  -- ① 우리 입고 등록
  with r0 as (
    select id, receipt_date, thickness, width_mm, vendor_name, material_type, abs(net_weight - p_w) dw
    from raw_material_receipt
    where upper(trim(heat_no)) = v_lot and coalesce(status,'') <> 'duplicate'
  ), r as (   -- 태경스틸 등은 로트 번호를 다시 쓰므로 중량이 같은 입고분만 (없으면 ±1kg)
    select * from r0 where dw = (select min(dw) from r0) and dw <= 1
  ), q as (
    select r.*, i.ids, i.judge, coalesce(i.ok,false) ok
    from r left join lateral (
      select string_agg('#'||i.id, ',' order by i.id) ids, max(i.final_judge) judge,
             bool_or(upper(trim(coalesce(i.final_judge,''))) = 'OK') ok
      from inspection_certs i
      where i.receipt_date = r.receipt_date and i.thickness = r.thickness and i.width_mm = r.width_mm
        and exists (select 1 from unnest(string_to_array(coalesce(i.lots_detail,'')||','||coalesce(i.heat_no,''), ',')) x
                    where upper(trim(x)) = v_lot)
    ) i on true
  ), b as (select * from q where not ok order by receipt_date desc, id desc limit 1)
  select case
    when not exists (select 1 from q) then null
    when not exists (select 1 from b) then jsonb_build_object('v','ok','by','lot')
    else (select jsonb_build_object('v', case when exists (select 1 from q where ok) then 'maybe' else 'bad' end, 'by','lot',
            'key', b.id::text, 'cert', b.ids, 'judge', nullif(trim(b.judge),''), 'date', b.receipt_date,
            'desc', concat_ws(' ', b.vendor_name, b.material_type, b.thickness||'×'||b.width_mm)) from b)
  end into j;
  if j is not null then return j; end if;

  -- ② PIMMES 입고 기록 (중량까지 같은 최근 입고분. 중량이 다르면 그 로트가 한 번만 입고됐을 때만)
  select x.*, (min(x.d) over () = max(x.d) over () and min(x.raw) over () = max(x.raw) over ()) one_batch,
         substring(x.raw from '_([0-9]+(?:\.[0-9]+)?)[Xx][0-9]+(?:\.[0-9]+)?$')::numeric th,
         substring(x.raw from '_[0-9]+(?:\.[0-9]+)?[Xx]([0-9]+(?:\.[0-9]+)?)$')::numeric wd
    into p
  from (select rr.receipt_date d, rr.raw_item_code raw, coalesce(abs(coalesce(rr.net_weight, rr.weight) - p_w) <= 1, false) same_w,
               case rr.vendor_site_id when 'SWTEC' then 'SG' else rr.vendor_site_id end vs   -- 송원테크는 코드가 2개
        from raw_receipt rr where upper(trim(rr.heat_no)) = v_lot) x
  order by x.same_w desc, x.d desc limit 1;
  if found and p.wd is not null and (p.same_w or p.one_batch) then
    select count(*) filter (where i.ok) n_ok, count(*) filter (where not i.ok) n_bad,
           (array_agg(i.id order by abs(i.receipt_date - p.d), i.id desc) filter (where not i.ok))[1] bad_id
      into c
    from (select id, receipt_date, upper(trim(coalesce(final_judge,''))) = 'OK' ok from inspection_certs
          where vendor_site_id = p.vs and width_mm = p.wd and abs(thickness - p.th) < 0.05
            and receipt_date between p.d - 3 and p.d + 3) i;
    if c.n_bad > 0 then
      return (select jsonb_build_object('v', case when c.n_ok > 0 then 'maybe' else 'bad' end, 'by','spec', 'key','c'||i.id, 'cert','#'||i.id,
                'judge', nullif(trim(i.final_judge),''), 'date', i.receipt_date,
                'desc', concat_ws(' ', i.supplier, i.material_type, i.thickness||'×'||i.width_mm))
              from inspection_certs i where i.id = c.bad_id);
    elsif c.n_ok > 0 then
      return jsonb_build_object('v','ok','by','spec');
    end if;
    -- 수입검사 기록이 전혀 없음: 사급은 구분만 하고, 구매 소재는 입고분(업체·규격·입고일)마다 1회 알림
    begin
      select exists (select 1 from raw_vendor_name n where n.code = p.vs and n.name like '사급%') into v_free;
    exception when undefined_table or undefined_column then
      v_free := p.vs in ('BK','TJ','DS','SU','SD');
    end;
    return jsonb_build_object('v', case when v_free then 'free' else 'nocert' end, 'by','spec',
             'key', 'nc|'||coalesce(p.vs,'')||'|'||p.raw||'|'||p.d, 'date', p.d,
             'desc', concat_ws(' ', coalesce((select i.supplier from inspection_certs i where i.vendor_site_id = p.vs order by i.receipt_date desc limit 1), p.vs),
                               replace(p.raw,'_',' ')));
  end if;

  -- ③ 어느 입고분인지 모를 때: 그 품번이 쓰는 규격의 미검사 입고분이 있으면 확인 요청
  select i.id, i.final_judge, i.receipt_date, i.supplier, i.material_type, i.thickness, i.width_mm into c
  from inspection_certs i
  where upper(trim(coalesce(i.final_judge,''))) <> 'OK'
    and exists (select 1 from raw_use u where u.item_code = p_item and u.use_date >= current_date - 120
                 and substring(u.raw_item_code from '_[0-9]+(?:\.[0-9]+)?[Xx]([0-9]+(?:\.[0-9]+)?)$')::numeric = i.width_mm
                 and abs(substring(u.raw_item_code from '_([0-9]+(?:\.[0-9]+)?)[Xx][0-9]+(?:\.[0-9]+)?$')::numeric - i.thickness) < 0.05)
  order by i.receipt_date desc, i.id desc limit 1;
  if found then
    return jsonb_build_object('v','maybe','by','item','key','s'||c.id,'cert','#'||c.id,'judge',nullif(trim(c.final_judge),''),'date',c.receipt_date,
             'desc', concat_ws(' ', c.supplier, c.material_type, c.thickness||'×'||c.width_mm));
  end if;
  return jsonb_build_object('v','none');
end $function$;

-- p_mode: 'run' = 발송 · 'dry' = 발송·기록 없이 대상만 반환
create or replace function public.iqc_uninspected_notify(p_mode text default 'run')
returns text language plpgsql security definer set search_path to 'public' as $function$
declare
  sent jsonb; r record; k text; n int := 0; ho text; msg text; ttl text; act text; jd text; v text; out_ text := '';
  url text := 'https://knagbyeongju-123.github.io/smtec_main2/material_IQC.html';
begin
  select value into sent from kv_store where key = 'iqc_uninspected_notify_v1'; sent := coalesce(sent, '{}'::jsonb);
  for r in
    select m.machine_code, m.machine_name, m.lot_no, m.coil_weight, m.current_item_code, m.worker,
           iqc_coil_verdict(m.lot_no, m.coil_weight, m.current_item_code) j
    from machine_status m
    where coalesce(m.is_virtual,false) = false and coalesce(m.lot_source,'own') = 'own'   -- 후공정이 물려받은 로트는 제외
      and coalesce(trim(m.lot_no),'') not in ('','*')
  loop
    v := r.j->>'v';
    if v is null or v not in ('bad','maybe','nocert') then continue; end if;
    k := case when v = 'nocert' then r.j->>'key' else r.machine_code||'|'||r.lot_no||'|'||(r.j->>'key') end;
    if sent ? k then continue; end if;
    ho := coalesce((substring(coalesce(r.machine_name,'') from '^(\d{1,3})'))::int::text, r.machine_code);
    jd := coalesce(r.j->>'judge', '기록 없음');
    if v = 'nocert' then
      ttl := '수입검사 기록 없는 소재 투입';
      act := '이 입고분의 수입검사 기록을 찾지 못했습니다. 검사를 했다면 규격과 입고일이 맞게 등록됐는지 확인해 주세요.';
    elsif v = 'maybe' then
      ttl := '소재 확인 필요 (수입검사 전 소재일 수 있음)';
      act := case r.j->>'by' when 'lot'  then '로트·중량이 같은 합격 코일도 있습니다. 식별표의 입고일을 확인해 주세요.'
                             when 'spec' then '비슷한 시기에 들어온 같은 규격의 합격 입고분도 있습니다. 식별표를 확인해 주세요.'
                             else '이 로트의 입고 기록을 아직 찾지 못했습니다. 위 미검사 입고분이 투입된 것인지 식별표를 확인해 주세요.' end;
    elsif upper(jd) in ('NG','보류') then
      ttl := '수입검사 ' || case when upper(jd) = 'NG' then '불합격' else '보류' end || ' 소재 투입';
      act := '사용을 멈추고 품질팀에 확인해 주세요.';
    else
      ttl := '수입검사 미완료 소재 투입';
      act := '사용을 멈추고 수입검사를 먼저 완료해 주세요.';
    end if;
    ttl := ho || '호기 ' || ttl;
    msg := '소재로트 ' || r.lot_no || coalesce(' (' || trim(to_char(nullif(r.coil_weight,0),'FM999990.##'),'.') || 'kg)','') || E'\n' ||
           coalesce(r.j->>'desc','') || ' · 입고 ' || coalesce(r.j->>'date','-') || E'\n' ||
           '수입검사 판정: ' || jd || coalesce(' (' || (r.j->>'cert') || ')','') ||
           case when v = 'bad' and r.j->>'by' = 'spec' then ' - 로트 표기가 달라 업체·규격·입고일로 확인' else '' end || E'\n' ||
           '작업 품번 ' || coalesce(r.current_item_code,'-') || coalesce(' · ' || nullif(trim(r.worker),''),'') || E'\n' || act;
    out_ := out_ || E'\n[' || ttl || '] ' || replace(msg, E'\n', ' / ');
    n := n + 1;
    if p_mode <> 'dry' then
      perform net.http_post(url := 'https://ntfy.sh/', headers := jsonb_build_object('Content-Type','application/json'),
        body := jsonb_build_object('topic','taejin_qc_call','priority',4,'tags',jsonb_build_array('warning'),
          'title',ttl,'message',msg,'click',url,
          'actions',jsonb_build_array(jsonb_build_object('action','view','label','수입검사 열기','url',url))));
    end if;
    sent := sent || jsonb_build_object(k, now());   -- dry 에서도 같은 입고분은 한 번만 센다 (저장은 안 함)
  end loop;
  if p_mode <> 'dry' and n > 0 then
    sent := (select coalesce(jsonb_object_agg(key,value),'{}'::jsonb) from jsonb_each_text(sent) where value::timestamptz > now() - interval '180 days');
    insert into kv_store(key,value) values ('iqc_uninspected_notify_v1', sent) on conflict (key) do update set value = excluded.value;
  end if;
  return n || '건' || case when p_mode = 'dry' then ' (미발송)' else ' 발송' end || out_;
end $function$;

drop function if exists public.iqc_coil_verdict(text,numeric);   -- 품번을 받지 않던 처음 버전

revoke execute on function public.iqc_coil_verdict(text,numeric,text) from public, anon, authenticated;
revoke execute on function public.iqc_uninspected_notify(text) from public, anon, authenticated;

-- 3분마다 확인: select cron.schedule('iqc-uninspected-notify', '*/3 * * * *', $$select public.iqc_uninspected_notify()$$);
