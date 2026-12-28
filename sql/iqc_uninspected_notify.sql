-- 수입검사 미완료 소재 투입 알림 (2026-12-28)
--  PIMMES 현재 소재로트(machine_status) → 입고(raw_material_receipt, 로트+중량) → 수입검사(inspection_certs) 판정 확인
--  판정이 OK 가 아니면 ntfy 품질방(taejin_qc_call)에 코일마다 1회 발송. PIMMES 에는 아무것도 쓰지 않는다.

-- 코일 1개의 판정: v = ok | bad(미검사·불합격) | maybe(같은 로트·중량의 합격분도 있음) | none(입고 등록 없음)
create or replace function public.iqc_coil_verdict(p_lot text, p_w numeric)
returns jsonb language sql stable security definer set search_path to 'public' as $function$
  with r0 as (
    select id, receipt_date, thickness, width_mm, net_weight, vendor_name, material_type, abs(net_weight - p_w) dw
    from raw_material_receipt
    where upper(trim(heat_no)) = upper(trim(p_lot)) and coalesce(status,'') <> 'duplicate'
  ), r as (   -- 태경스틸 등은 로트 번호를 다시 쓰므로 중량이 같은 입고분만 (없으면 ±1kg)
    select * from r0 where dw = (select min(dw) from r0) and dw <= 1
  ), c as (
    select r.*, i.ids, i.judge, coalesce(i.ok,false) ok
    from r left join lateral (
      select string_agg('#'||i.id, ',' order by i.id) ids, max(i.final_judge) judge,
             bool_or(upper(trim(coalesce(i.final_judge,''))) = 'OK') ok
      from inspection_certs i
      where i.receipt_date = r.receipt_date and i.thickness = r.thickness and i.width_mm = r.width_mm
        and exists (select 1 from unnest(string_to_array(coalesce(i.lots_detail,'')||','||coalesce(i.heat_no,''), ',')) x
                    where upper(trim(x)) = upper(trim(p_lot)))
    ) i on true
  ), b as (select * from c where not ok order by receipt_date desc, id desc limit 1)
  select case
    when not exists (select 1 from c) then jsonb_build_object('v','none')
    when not exists (select 1 from b) then jsonb_build_object('v','ok')
    else (select jsonb_build_object('v', case when exists (select 1 from c where ok) then 'maybe' else 'bad' end,
            'rid', b.id, 'cert', b.ids, 'judge', coalesce(nullif(trim(b.judge),''),'수입검사 기록 없음'), 'date', b.receipt_date,
            'desc', concat_ws(' ', b.vendor_name, b.material_type, b.thickness||'×'||b.width_mm)) from b)
  end
$function$;

-- p_mode: 'run' = 발송 · 'dry' = 발송·기록 없이 대상만 반환
create or replace function public.iqc_uninspected_notify(p_mode text default 'run')
returns text language plpgsql security definer set search_path to 'public' as $function$
declare
  sent jsonb; r record; k text; n int := 0; ho text; msg text; ttl text; out_ text := '';
  url text := 'https://knagbyeongju-123.github.io/smtec_main2/material_IQC.html';
begin
  select value into sent from kv_store where key = 'iqc_uninspected_notify_v1'; sent := coalesce(sent, '{}'::jsonb);
  for r in
    select m.machine_code, m.machine_name, m.lot_no, m.coil_weight, m.current_item_code, m.worker,
           iqc_coil_verdict(m.lot_no, m.coil_weight) j
    from machine_status m
    where coalesce(m.is_virtual,false) = false and coalesce(m.lot_source,'own') = 'own'   -- 후공정이 물려받은 로트는 제외
      and coalesce(trim(m.lot_no),'') not in ('','*') and coalesce(m.coil_weight,0) > 0
  loop
    if r.j->>'v' not in ('bad','maybe') then continue; end if;
    k := r.machine_code||'|'||r.lot_no||'|'||(r.j->>'rid');
    if sent ? k then continue; end if;
    ho := coalesce((substring(coalesce(r.machine_name,'') from '^(\d{1,3})'))::int::text, r.machine_code);
    ttl := ho || '호기 ' || case when r.j->>'v' = 'maybe' then '소재 확인 필요 (수입검사 전 소재일 수 있음)'
                                else '수입검사 미완료 소재 투입' end;
    msg := '소재로트 ' || r.lot_no || ' (' || trim(to_char(r.coil_weight,'FM999990.##'),'.') || 'kg)' || E'\n' ||
           coalesce(r.j->>'desc','') || ' · 입고 ' || (r.j->>'date') || E'\n' ||
           '수입검사 판정: ' || (r.j->>'judge') || coalesce(' (' || (r.j->>'cert') || ')','') || E'\n' ||
           '작업 품번 ' || coalesce(r.current_item_code,'-') || coalesce(' · ' || nullif(trim(r.worker),''),'') || E'\n' ||
           case when r.j->>'v' = 'maybe' then '로트·중량이 같은 합격 코일도 있습니다. 식별표의 입고일을 확인해 주세요.'
                else '사용을 멈추고 수입검사를 먼저 완료해 주세요.' end;
    out_ := out_ || E'\n[' || ttl || '] ' || replace(msg, E'\n', ' / ');
    n := n + 1;
    if p_mode = 'dry' then continue; end if;
    perform net.http_post(url := 'https://ntfy.sh/', headers := jsonb_build_object('Content-Type','application/json'),
      body := jsonb_build_object('topic','taejin_qc_call','priority',4,'tags',jsonb_build_array('warning'),
        'title',ttl,'message',msg,'click',url,
        'actions',jsonb_build_array(jsonb_build_object('action','view','label','수입검사 열기','url',url))));
    sent := sent || jsonb_build_object(k, now());
  end loop;
  if p_mode <> 'dry' and n > 0 then
    sent := (select coalesce(jsonb_object_agg(key,value),'{}'::jsonb) from jsonb_each_text(sent) where value::timestamptz > now() - interval '90 days');
    insert into kv_store(key,value) values ('iqc_uninspected_notify_v1', sent) on conflict (key) do update set value = excluded.value;
  end if;
  return n || '건' || case when p_mode = 'dry' then ' (미발송)' else ' 발송' end || out_;
end $function$;

revoke execute on function public.iqc_coil_verdict(text,numeric) from public, anon, authenticated;
revoke execute on function public.iqc_uninspected_notify(text) from public, anon, authenticated;

-- 3분마다 확인: select cron.schedule('iqc-uninspected-notify', '*/3 * * * *', $$select public.iqc_uninspected_notify()$$);
