-- 금형 타발수 (생산일보 기준) — 금형 예방점검 도래(mold_pm_due.html)가 읽는다. 읽기 전용 뷰.
-- 일보(kv tj_prod_daily_v1) 양품+불량+시타발초물폐기. 일보에 수량이 없는 날만 mold_shot_daily 값(마감→투입→MES)으로 채운다.
-- src: 일보 / 일보보정(mold_shot_fix 또는 MES 중복 → 투입 기록) / 마감·투입·MES(일보 없는 날)
--   MES 중복: MES 타수가 투입 기록의 정확히 2배이고 일보도 그 값(1.8~2.1배)인 날
-- 일보에 금형이 없으면 같은 품번의 금형: 1벌이면 그 금형, 여러 벌이면 같은 호기·가까운 날짜의 금형
create or replace view public.mold_shot_ilbo with (security_invoker=true) as
with base as materialized (
  select * from public.mold_shot_daily
), mc as (
  select machine_code, substring(machine_name::text,'^(\d+)')::int as ho
  from public.machine_status
  where machine_name::text ~ '^\d+' and coalesce(is_virtual,false)=false
), rec as materialized (
  select r->>'date' as ymd, coalesce(mc.machine_code::text,'H'||substring(r->>'mc','^\d+')) as machine_code,
    r->>'pn' as pn, max(r->>'name') as nm, max(nullif(r->>'mold','')) as mold,
    sum(coalesce(nullif(r->>'qty','')::numeric,0)) as good,
    sum(coalesce(nullif(r->>'qty','')::numeric,0)+coalesce(nullif(r->>'ng','')::numeric,0)
      +coalesce(substring(r->>'note','시타발초물폐기:(\d+)')::numeric,0)) as shots
  from (select jsonb_array_elements(case when jsonb_typeof(value->'recs')='array' then value->'recs' else '[]'::jsonb end) r
        from public.kv_store where key='tj_prod_daily_v1') s
  left join mc on mc.ho=substring(r->>'mc','^\d+')::int
  where r->>'mc' ~ '^\d+'
  group by 1,2,3
), known as materialized (
  select distinct pn, machine_code, ymd, mold from rec where mold is not null
  union select item_code, machine_code, ymd, mold_code from base where mold_code is not null
), one as (
  select pn, min(mold) as mold, count(distinct mold) as n from known group by pn
), bk as (
  select ymd, machine_code, item_code, max(mold_code) as mold_code, max(mes_shot) as mes_shot
  from base group by 1,2,3
), ru as (
  select use_date::text as ymd, machine_code, item_code, sum(shot_qty) as s from public.raw_use group by 1,2,3
), il as (
  select r.ymd, r.machine_code, r.pn, r.nm,
    coalesce(r.mold, bk.mold_code, case when o.n=1 then o.mold when o.n>1 then
      (select k.mold from known k where k.pn=r.pn
       order by (k.machine_code<>r.machine_code), abs(k.ymd::date-r.ymd::date), k.mold limit 1) end) as mold,
    r.shots, coalesce(bk.mes_shot,0) as mes_shot,
    coalesce(f.shot_qty::numeric, case when ru.s>0 and bk.mes_shot=2*ru.s and r.shots between 1.8*ru.s and 2.1*ru.s then ru.s end) as fixed
  from rec r
  left join bk on bk.ymd=r.ymd and bk.machine_code=r.machine_code and bk.item_code=r.pn
  left join ru on ru.ymd=r.ymd and ru.machine_code=r.machine_code and ru.item_code=r.pn
  left join public.mold_shot_fix f on f.ymd=r.ymd and f.machine_code=r.machine_code and f.item_code=r.pn
  left join one o on o.pn=r.pn
  where r.shots>0 and (r.good>0 or bk.ymd is null)
)
select ymd, machine_code, pn as item_code, nm as item_name, mold as mold_code,
  coalesce(fixed,shots)::int as shot_qty, mes_shot,
  case when fixed is not null then '일보보정' else '일보' end as src
from il
union all
select b.ymd, b.machine_code, b.item_code, b.item_name, b.mold_code, b.shot_qty, b.mes_shot, b.src
from base b
where not exists (select 1 from il where il.ymd=b.ymd and il.machine_code=b.machine_code and il.pn=b.item_code);

grant select on public.mold_shot_ilbo to anon, authenticated;
