-- ============================================================
--  지난 치수검사 기록의 빈 생산일·LOT 채우기 (한 번만 실행)
--   · 넣는 값 : 생산일 = 검사일, LOT = 검사일(YYMMDD). 새 기록과 같은 규칙이다 (inspection_fill.sql)
--   · 조건    : 검사한 날 그 품번의 생산이 아래 자료 중 하나로 확인되는 기록만 채운다
--               1 MES 실적(stock_ledger 생산입고)  2 생산마감  3 일일 생산  4 출하 LOT(출하 이력에 적힌 LOT 날짜)
--   · 확인되지 않는 기록, 가공(machining) 기록, 이미 값이 있는 기록은 건드리지 않는다
--   · 어떤 기록을 무슨 근거로 채웠는지 keep.qc_lot_backfill 에 남긴다 (나중에 채운 기록과 그날 저장한 기록을 구분)
--   · 상태: 2026-12-29 운영 서버에 적용함 — 4,509건 채움 (MES 실적 3,945 · 출하 LOT 439 · 생산마감 124 · 일일 생산 1)
--           342건은 생산이 확인되지 않아 빈칸으로 둠 (2025년 이전 244 · 2026년 98)
-- ============================================================
create table if not exists keep.qc_lot_backfill (
  id bigint primary key,                       -- qc_shipping_inspection.id
  basis text not null,                         -- 근거
  at timestamptz not null default now()        -- 채운 때
);

-- 출하 이력의 LOT 글자 → 날짜들. '251114/17/1201' → 11/14, 11/17, 12/1
create or replace function pg_temp.lots(v text) returns setof date language plpgsql as $$
declare d text; p text; w text;
begin
  for d in select regexp_replace(x, '\D', '', 'g') from regexp_split_to_table(coalesce(v, ''), '[/,·]') x loop
    if d = '' or (length(d) < 6 and p is null) then continue; end if;
    w := case when length(d) >= 8 then substr(d, 3, 6) when length(d) >= 6 then left(d, 6) else left(p, 6 - length(d)) || d end;
    if length(d) = 4 and substr(p, 3, 2)::int - left(d, 2)::int > 9 then w := lpad((left(p, 2)::int + 1)::text, 2, '0') || d; end if;  -- 해가 바뀐 LOT
    p := w;
    begin return next to_date('20' || w, 'YYYYMMDD'); exception when others then null; end;
  end loop;
end $$;

with code as (                                 -- 검사 품번 ↔ 생산·출하 품번
  select part_id as id, mes_item_code as code from public.qc_mes_item_map where part_id is not null
  union select p.id, m.mes_item_code from public.qc_mes_item_map m join public.qc_part p on p.part_group = m.part_group where m.part_id is null
  union select p.id, a.alias from public.qc_part_alias a join public.qc_part p on p.part_number = a.part_number
  union select id, part_number from public.qc_part
  union select p.id, v.code from (values ('1654-119-1', '1654-119 외철'), ('1654-119-2', '1654-119 내철'), ('1660-132', '1660-132 외철')) v(code, pn)
        join public.qc_part p on p.part_number = v.pn   -- 연결표에 없는 셋: 소재 폭·규격으로 확인
), made as (
  select led_date as d, unnest(array[split_part(src_key, '|', 3), pn]) as code, 1 as k from public.stock_ledger where kind = '생산입고' and qty > 0
  union select ymd::date, item_code, 2 from public.production_close where greatest(actual_qty, mes_qty) > 0
  union select ymd::date, item_code, 3 from public.daily_production where greatest(normal_shot, shot_qty) > 0
  union select l, s.part_no, 4 from public.shipment_history s, pg_temp.lots(s.lot_no) l
), pick as (
  select r.id, (array['MES 실적', '생산마감', '일일 생산', '출하 LOT'])[min(m.k)] as basis
  from public.qc_shipping_inspection r join code c on c.id = r.part_id join made m on m.d = r.inspection_date and m.code = c.code
  where coalesce(r.process_type, 'press') = 'press' and r.created_at < '2026-12-29 14:00+09'
    and r.production_date_from is null and r.production_date_to is null and coalesce(btrim(r.lot_no), '') = ''
  group by r.id
), ok as (                                     -- 시험 때 4,509건. 크게 다르면 아무것도 하지 않는다
  select * from pick where (select count(*) from pick) between 4450 and 4560
), log as (
  insert into keep.qc_lot_backfill (id, basis) select id, basis from ok returning id, basis
), upd as (
  update public.qc_shipping_inspection r
     set production_date_from = r.inspection_date, production_date_to = r.inspection_date, lot_no = to_char(r.inspection_date, 'YYMMDD')
    from ok where ok.id = r.id returning r.id
)
select coalesce(l.basis, '합계') as basis, count(*) as filled, (select count(*) from pick) as picked, (select count(*) from upd) as updated
  from log l group by rollup (l.basis) order by 2 desc;

-- 되돌리기 (사람이 다시 고친 기록은 그대로 둔다):
--   update public.qc_shipping_inspection r set production_date_from = null, production_date_to = null, lot_no = null
--     from keep.qc_lot_backfill b where b.id = r.id and r.production_date_from = r.inspection_date and r.lot_no = to_char(r.inspection_date, 'YYMMDD');
--   drop table keep.qc_lot_backfill;
