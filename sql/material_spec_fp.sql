-- 소재 혼입방지 F/P 서버 판정·기록·알림 (2026-12-29)
--  ① 장착 저장(material_attachment INSERT) 때 서버가 작업 규격과 한 번 더 대조해 spec_check 에 남긴다.
--     규격이 다른데 장착했으면 ntfy 품질방(taejin_qc_call)에 바로 알린다. (QR·터치·키오스크 모두 같은 길)
--  ② MES(PIMMES)에 걸린 코일이 작업 규격과 다른 채로 생산하면 품질방에 알린다. QR 을 안 찍어도 잡힌다.
--  PIMMES 에는 아무것도 쓰지 않는다.
--  운영 DB 적용: 2026-12-29 (마이그레이션 material_spec_fp · cron 작업 mes-spec-mismatch-notify)
--
--  ★ 판정 기준은 화면의 material_spec.js 와 똑같다. 한쪽을 고치면 다른 쪽도 같이 고칠 것
--    (SAME_MAT · ITEM_MAT · 허용차 두께 0.02 / 폭 0.5 · 금형번호 표기 해석 · 개정 문자)

alter table public.material_attachment add column if not exists spec_check jsonb;
comment on column public.material_attachment.spec_check is
  '장착 저장 때 서버가 작업 규격과 대조한 결과 {v: ok|mismatch|unknown|error, need, diffs[], by, item, mold, wo, noti: 품질방 알림 보냄}. 2026-12-29 이전 장착은 null';

-- ── 판정 (material_spec.js 를 그대로 옮김) ─────────────────────
-- 재질 이름 → {기준 이름, 표면(2B/BA/BB)}
create or replace function public.mat_parse(p text) returns text[]
language sql immutable set search_path to 'public' as $function$
  with a as (select upper(regexp_replace(coalesce(p,''), '^\s+|\s+$', '', 'g')) t),
  b as (select case regexp_replace(t, '\s+', '', 'g')
                 when 'C67S' then '=C67S' when 'S70CM-S' then '=C67S'
                 when 'C67SCM-S' then '=C67S' when 'C67SCM' then '=C67S' when 'S70CM' then '=C67S' when 'S70C' then '=C67S' when 'S70' then '=C67S'
                 when 'S55C' then 'S55CM' end ex,
               regexp_replace(regexp_replace(regexp_replace(t, '^SUS\s*', ''), '-(S|P)$', ''), '[\s()_.-]', '', 'g') t
        from a)
  select case when ex is not null then array[ex, '']
              when t ~ '^.{3,}(2B|BA|BB)$' then array[left(t, length(t)-2), right(t, 2)]
              else array[t, ''] end
  from b
$function$;

create or replace function public.mat_same(a text, b text) returns boolean
language sql immutable set search_path to 'public' as $function$
  select x[1] = '' or y[1] = '' or (x[1] = y[1] and (x[2] = '' or y[2] = '' or x[2] = y[2]))
  from (select mat_parse(a) x, mat_parse(b) y) z
$function$;

-- '0.6' · '0.6t' → 0.6 (숫자로 시작하지 않으면 null = 비교하지 않음)
create or replace function public.mat_num(p text) returns numeric
language sql immutable set search_path to 'public' as $function$
  select substring(coalesce(p,'') from '^\s*([+-]?(?:[0-9]+\.?[0-9]*|\.[0-9]+))')::numeric
$function$;

-- 마스터 금형번호(m)가 현재 금형(mold)을 가리키는지: 19SKA202A_1179 · 22RDA602A(Transfer) · 19RDA604~612A · 21SDA301A~K
create or replace function public.mold_match(m text, mold text) returns boolean
language plpgsql immutable set search_path to 'public' as $function$
declare c text[]; r text[];
begin
  if coalesce(m,'') = '' or coalesce(mold,'') = '' then return false; end if;
  if m = mold then return true; end if;
  if starts_with(m, mold) and substr(m, length(mold)+1) ~ '^[^A-Z0-9]' then return true; end if;
  c := regexp_match(mold, '^(.*?)([0-9]+)([A-Z]*)$');
  r := regexp_match(m, '^(.*?)([0-9]+)\s*~\s*([0-9]+)([A-Z]*)$');
  if r is not null and c is not null and c[1] = r[1] then
    return c[2]::numeric between r[2]::numeric and r[3]::numeric;
  end if;
  r := regexp_match(m, '^(.*[0-9])([A-Z])\s*~\s*([A-Z])$');
  c := regexp_match(mold, '^(.*[0-9])([A-Z])$');
  if r is not null and c is not null and c[1] = r[1] then
    return ascii(c[2]) between ascii(r[2]) and ascii(r[3]);
  end if;
  return false;
end $function$;

-- 현재 작업(금형·품번)의 소재 마스터 규격과 코일을 대조
--  v = ok 일치 · mismatch 불일치 · unknown 마스터에 없음 / need = 필요 규격(가장 가까운 것) / diffs = 다른 점 / by = 찾은 근거
create or replace function public.job_spec_check(p_mold text, p_item text, p_mat text, p_t numeric, p_w numeric)
returns jsonb language plpgsql stable set search_path to 'public' as $function$
declare
  v_mold text := upper(regexp_replace(coalesce(p_mold,''), '^\s+|\s+$', '', 'g'));
  v_item text := upper(regexp_replace(coalesce(p_item,''), '^\s+|\s+$', '', 'g'));
  v_base text; mb text; ids bigint[]; v_by text := ''; v_rule text; b record;
begin
  if v_mold <> '' then
    -- ① 금형번호가 그대로 같은 행 → ② 꼬리표·범위 표기까지 해석
    select array_agg(id) into ids from material_master_tj where upper(regexp_replace(coalesce(mold_number,''), '^\s+|\s+$', '', 'g')) = v_mold;
    if ids is null then
      select array_agg(id) into ids from material_master_tj where mold_match(upper(regexp_replace(coalesce(mold_number,''), '^\s+|\s+$', '', 'g')), v_mold);
    end if;
    if ids is not null then v_by := '금형 ' || p_mold; end if;
  end if;
  if ids is null and v_item <> '' then
    -- ③ 품번: 마스터의 매핑 품번 목록에 있는 행 (뒤의 -(BK) · (TR) 꼬리는 떼고도 찾는다)
    v_base := regexp_replace(regexp_replace(v_item, '-?\([^)]*\)', '', 'g'), '^\s+|\s+$', '', 'g');
    select array_agg(id) into ids from material_master_tj
    where regexp_split_to_array(upper(coalesce(mapped_models,'')), '[\s(),/;=]+') && array_remove(array[v_item, nullif(v_base,'')], null);
    if ids is not null then v_by := '품번 ' || p_item; end if;
  end if;
  if ids is null and v_mold <> '' then
    -- ④ 금형 끝 개정 문자만 다른 행 (예: 현재 23BKA002C ↔ 마스터 23BKA002A)
    mb := regexp_replace(v_mold, '[A-Z]+$', '');
    if mb <> v_mold and mb ~ '[0-9]$' then
      select array_agg(id order by id), '금형 ' || (array_agg(k order by id))[1] || ' (개정 다름 · 현재 ' || p_mold || ')' into ids, v_by
      from (select id, upper(regexp_replace(coalesce(mold_number,''), '^\s+|\s+$', '', 'g')) k from material_master_tj) t
      where k <> v_mold and k ~ '^[0-9A-Z]+$' and regexp_replace(k, '[A-Z]+$', '') = mb;
    end if;
  end if;
  -- 품번별 납품 표기 (같은 소재라 판정은 같고 표시만 바뀐다)
  v_rule := case when v_item ~ 'BDA-?1113(AA|E)(?![A-Z0-9])' then 'S70CM-S'
                 when v_item ~ 'BDA-?(1113D(?![A-Z0-9])|1179|1156)' then 'C67S' end;
  v_by := coalesce(v_by,'') || case when v_rule is null then '' else case when coalesce(v_by,'') = '' then '' else ' · ' end || '납품표기 ' || v_rule end;

  select x.*, y.df into b
  from (
    select t.id, coalesce(v_rule, t.material_type) mt, t.thickness th, t.width wd from material_master_tj t
    where t.id = any(ids) and concat(t.material_type, t.thickness, t.width) <> ''
    union all
    select 0, v_rule, null, null where v_rule is not null
      and not exists (select 1 from material_master_tj t where t.id = any(ids) and concat(t.material_type, t.thickness, t.width) <> '')
  ) x cross join lateral (select array_remove(array[
      case when not mat_same(p_mat, x.mt) then '재질 ' || coalesce(x.mt,'') || ' ≠ ' || coalesce(nullif(p_mat,''),'-') end,
      case when abs(mat_num(x.th) - p_t) > 0.02 + 1e-9 then '두께 ' || x.th || 't ≠ ' || trim_scale(p_t) || 't' end,
      case when abs(mat_num(x.wd) - p_w) > 0.5 + 1e-9 then '폭 ' || x.wd || 'W ≠ ' || trim_scale(p_w) || 'W' end], null) df) y
  order by cardinality(y.df), x.id limit 1;
  if not found then return jsonb_build_object('v','unknown','by',v_by); end if;
  return jsonb_build_object('v', case when cardinality(b.df) = 0 then 'ok' else 'mismatch' end, 'diffs', to_jsonb(b.df), 'by', v_by,
    'need', coalesce(nullif(b.mt,''),'-') || case when coalesce(b.th,'') = '' and coalesce(b.wd,'') = '' then ' (두께·폭 미등록)'
                 else coalesce(' ' || nullif(b.th,'') || 't', '') || coalesce(' × ' || nullif(b.wd,'') || 'W', '') end);
end $function$;

-- ── ① 장착 저장 때 대조·기록·알림 ─────────────────────────────
create or replace function public.material_attachment_fp() returns trigger
language plpgsql security definer set search_path to 'public' as $function$
declare
  m record; c jsonb; v_ho int; v_msg text;
  url text := 'https://knagbyeongju-123.github.io/smtec_main2/material_attach.html';
begin
  begin
    v_ho := substring(coalesce(new.machine_code,'') from '^\s*([0-9]{1,3})')::int;
    select s.current_mold, s.current_item_code, s.current_wo into m
    from machine_status s
    where coalesce(s.is_virtual,false) = false and substring(coalesce(s.machine_name,'') from '^\s*([0-9]{1,3})')::int = v_ho
    order by s.machine_code limit 1;
    if not found then
      new.spec_check := jsonb_build_object('v','unknown','by','MES 에 없는 호기');
      return new;
    end if;
    c := job_spec_check(m.current_mold, m.current_item_code, new.material_type, new.thickness, new.width);
    new.spec_check := c || jsonb_build_object('item', m.current_item_code, 'mold', m.current_mold, 'wo', m.current_wo);
    if c->>'v' = 'mismatch' then
      v_msg := '장착 코일 ' || coalesce(new.heat_no,'-') || ' · ' || concat_ws(' ', new.material_type, trim_scale(new.thickness) || 't ×', trim_scale(new.width) || 'W') || E'\n' ||
               '작업 품번 ' || coalesce(m.current_item_code,'-') || ' · 필요 규격 ' || (c->>'need') || E'\n' ||
               '다른 점: ' || (select string_agg(x, ', ') from jsonb_array_elements_text(c->'diffs') x) || E'\n' ||
               '장착 ' || to_char(coalesce(new.attach_time, now()) at time zone 'Asia/Seoul', 'MM/DD HH24:MI') || coalesce(' · ' || nullif(trim(new.attach_user_name),''), '') || E'\n' ||
               '현장에서 코일 라벨과 작업지시를 확인해 주세요. 잘못 건 코일이면 생산을 멈추고 이미 친 제품을 분리해 주세요.';
      begin
        perform net.http_post(url := 'https://ntfy.sh/', headers := jsonb_build_object('Content-Type','application/json'),
          body := jsonb_build_object('topic','taejin_qc_call','priority',4,'tags',jsonb_build_array('rotating_light'),
            'title', v_ho || '호기 규격이 다른 소재 장착', 'message', v_msg, 'click', url,
            'actions', jsonb_build_array(jsonb_build_object('action','view','label','장착 화면 열기','url',url))));
        new.spec_check := new.spec_check || jsonb_build_object('noti', true);
      exception when others then null;   -- 알림만 실패: 불일치 기록은 그대로 남긴다
      end;
    end if;
  exception when others then   -- 대조가 실패해도 장착 저장은 막지 않는다
    new.spec_check := jsonb_build_object('v','error','by',sqlerrm);
  end;
  return new;
end $function$;

drop trigger if exists material_attachment_fp on public.material_attachment;
create trigger material_attachment_fp before insert on public.material_attachment
  for each row execute function public.material_attachment_fp();

-- ── ② MES 에 걸린 코일 대조·알림 ───────────────────────────────
-- 로트 + 중량으로 코일 규격을 찾아 작업 규격과 대조. 같은 로트 번호가 여러 규격으로 들어왔으면 하나라도 맞으면 ok
--  (로트·중량으로 규격이 하나로 정해지는 비율 95%, 나머지도 실제 규격이 후보에 모두 들어 있음 - 2026-09-28 이후 사용실적 1,778건)
create or replace function public.mes_coil_check(p_mold text, p_item text, p_lot text, p_kg numeric)
returns jsonb language sql stable set search_path to 'public' as $function$
  with lot as (select regexp_replace(upper(trim(coalesce(p_lot,''))), '\s*외\s*[0-9]+$', '') l),
  a as (   -- PIMMES 입고 기록 → 당일 입고라 아직 없으면 우리 입고 등록
    select substring(r.raw_item_code from '^(.+?)_+[0-9.]+[Xx][0-9.]+\s*$') mt,
           substring(r.raw_item_code from '_([0-9]+(?:\.[0-9]+)?)[Xx][0-9.]+\s*$')::numeric th,
           substring(r.raw_item_code from '[Xx]([0-9]+(?:\.[0-9]+)?)\s*$')::numeric wd,
           abs(coalesce(r.net_weight, r.weight) - p_kg) dw, 1 src
    from raw_receipt r, lot where upper(trim(r.heat_no)) = lot.l
    union all
    select q.material_type, q.thickness, q.width_mm, abs(q.net_weight - p_kg), 2
    from raw_material_receipt q, lot where upper(trim(q.heat_no)) = lot.l and coalesce(q.status,'') <> 'duplicate'
  ), b as (select * from a where src = (select min(src) from a) and th is not null and wd is not null and coalesce(mt,'') <> ''),
  c as (select distinct mt, th, wd from b
        where not exists (select 1 from b where dw <= 1) or dw = (select min(dw) from b)),
  d as (select concat_ws(' ', mt, trim_scale(th) || 't ×', trim_scale(wd) || 'W') coil, job_spec_check(p_mold, p_item, mt, th, wd) j from c)
  select case
    when not exists (select 1 from d) then jsonb_build_object('v','unknown')
    when exists (select 1 from d where j->>'v' = 'ok') then jsonb_build_object('v','ok')
    when exists (select 1 from d where j->>'v' = 'unknown') then jsonb_build_object('v','unknown')
    else (select j || jsonb_build_object('coil', (select string_agg(coil, ' 또는 ' order by coil) from d)) from d
          order by jsonb_array_length(j->'diffs'), coil limit 1) end
$function$;

-- p_mode: 'run' = 발송 · 'dry' = 발송·기록 없이 지금 불일치인 설비만 반환 (p_now 는 시험용)
--  보내는 때: 정상 타수가 오르기 시작하고 9분 뒤에도 그대로이고 50타 이상 쳤을 때 (금형교환 중·입력이 조금 늦은 것은 제외)
--  같은 설비·품번·코일 규격은 작업일(07시 기준)마다 1회. 맞는 코일로 바뀌었다가 다시 틀리면 다시 보낸다.
create or replace function public.mes_spec_mismatch_notify(p_mode text default 'run', p_now timestamptz default now())
returns text language plpgsql security definer set search_path to 'public' as $function$
declare
  st0 jsonb; st jsonb; s jsonb; r record; k text; q numeric; n int := 0; ho text; ttl text; msg text; out_ text := '';
  url text := 'https://knagbyeongju-123.github.io/smtec_main2/mes_work.html';
begin
  select value into st0 from kv_store where key = 'mes_spec_mismatch_v1'; st0 := coalesce(st0, '{}'::jsonb); st := st0;
  for r in
    select m.machine_code, m.machine_name, m.current_item_code, m.current_mold, m.lot_no, m.coil_weight, m.worker, coalesce(m.shot_qty,0) shot,
           mes_coil_check(m.current_mold, m.current_item_code, m.lot_no, m.coil_weight) c
    from machine_status m
    where coalesce(m.is_virtual,false) = false and coalesce(m.lot_source,'own') = 'own'   -- 후공정이 물려받은 로트는 제외
      and coalesce(trim(m.lot_no),'') not in ('','*') and coalesce(trim(m.current_item_code),'') <> ''
      and not exists (select 1 from post_process_map p where p.item_code = trim(m.current_item_code) and p.machine_code in ('*', m.machine_code))   -- 반제품을 넣는 후공정
    order by m.machine_name
  loop
    if r.c->>'v' = 'ok' then st := st - r.machine_code::text; continue; end if;
    if r.c->>'v' is distinct from 'mismatch' then continue; end if;
    k := trim(r.current_item_code) || '|' || (r.c->>'coil') || '|' || to_char((p_now at time zone 'Asia/Seoul') - interval '7 hours', 'YYYY-MM-DD');   -- 야간은 전날 작업일로 본다
    s := st->(r.machine_code::text);
    if s is null or s->>'k' <> k then s := jsonb_build_object('k', k, 'q0', r.shot); end if;
    if r.shot < (s->>'q0')::numeric then s := s || jsonb_build_object('q0', r.shot); end if;                 -- 아침 타수 초기화
    if not s ? 'run' and r.shot > (s->>'q0')::numeric then s := s || jsonb_build_object('run', p_now); end if;   -- 생산 시작
    q := r.shot - (s->>'q0')::numeric;
    if p_mode = 'dry' or (not s ? 'sent' and s ? 'run' and p_now - (s->>'run')::timestamptz >= interval '9 minutes' and q >= 50) then
      ho := coalesce((substring(coalesce(r.machine_name,'') from '^(\d{1,3})'))::int::text, r.machine_code);
      ttl := ho || '호기 MES 소재가 작업 규격과 다름';
      msg := 'MES 소재로트 ' || r.lot_no || ' · ' || (r.c->>'coil') || E'\n' ||
             '작업 품번 ' || r.current_item_code || ' · 필요 규격 ' || (r.c->>'need') || E'\n' ||
             '다른 점: ' || (select string_agg(x, ', ') from jsonb_array_elements_text(r.c->'diffs') x) ||
             ' · 약 ' || trim(to_char(q, 'FM999,999,990')) || '타 생산' || coalesce(' · ' || nullif(trim(r.worker),''),'') || E'\n' ||
             '현장에서 코일 라벨을 확인해 주세요.' || E'\n' ||
             '· 코일이 맞으면: MES [원소재 투입]에서 로트 변경' || E'\n' ||
             '· 코일이 틀리면: 생산을 멈추고 이미 친 제품 분리' || E'\n' ||
             '· 둘 다 맞으면: 소재 마스터 규격 수정 (' || (r.c->>'by') || ')';
      out_ := out_ || E'\n[' || ttl || '] ' || replace(msg, E'\n', ' / ');
      n := n + 1;
      if p_mode <> 'dry' then
        perform net.http_post(url := 'https://ntfy.sh/', headers := jsonb_build_object('Content-Type','application/json'),
          body := jsonb_build_object('topic','taejin_qc_call','priority',4,'tags',jsonb_build_array('warning'),
            'title',ttl,'message',msg,'click',url,
            'actions',jsonb_build_array(jsonb_build_object('action','view','label','MES 모니터링 열기','url',url))));
        s := s || jsonb_build_object('sent', p_now);
      end if;
    end if;
    st := st || jsonb_build_object(r.machine_code::text, s);
  end loop;
  if p_mode <> 'dry' and st is distinct from st0 then
    insert into kv_store(key,value) values ('mes_spec_mismatch_v1', st) on conflict (key) do update set value = excluded.value, updated_at = now();
  end if;
  return n || '건' || case when p_mode = 'dry' then ' (미발송)' else ' 발송' end || out_;
end $function$;

revoke execute on function public.mat_parse(text), public.mat_same(text,text), public.mat_num(text), public.mold_match(text,text),
  public.job_spec_check(text,text,text,numeric,numeric), public.material_attachment_fp(), public.mes_coil_check(text,text,text,numeric),
  public.mes_spec_mismatch_notify(text,timestamptz) from public, anon, authenticated;

-- 3분마다 확인 (등록됨): select cron.schedule('mes-spec-mismatch-notify', '1-58/3 * * * *', $$select public.mes_spec_mismatch_notify()$$);
