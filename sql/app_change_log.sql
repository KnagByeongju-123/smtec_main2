set local lock_timeout = '5s';
-- ============================================================
--  앱 변경이력 : 누가 · 언제 · 어느 앱에서 · 무엇을 · 바꾸기 전 → 후
--   일일 생산일보·재고현황·금형정기점검 등 다른 주소의 앱 16개는 문서 한 장(kv_store)이나 표에 저장하는데
--   고치거나 지워도 이전 값이 남지 않았다 → 저장되는 순간 서버가 전후를 비교해 바뀐 칸만 남긴다
--   ① 기록 : public.app_change_log (화면·공개 키로는 읽기만. 고치거나 지울 수 없다)
--   ② 대상 : chg.src (문서 열쇠·표 이름마다 앱 이름, 남기지 않을 칸)
--   ③ 누가 : 화면이 저장 요청에 싣는 이름(app_who.js). 이름 없이 저장하면 빈칸
--   조회   : app_change_view.html
--   저장이 먼저다 : 비교하다 오류가 나도 저장은 그대로 되고, 서버가 느릴 때는 비교를 건너뛰고 건너뛴 사실만 남긴다
--   되돌리기 : 맨 아래 주석
-- ============================================================
create schema if not exists chg;
comment on schema chg is '앱 변경이력 : 저장 전후 비교 (화면·공개 키로는 볼 수 없음)';
revoke all on schema chg from public;

create table if not exists public.app_change_log (
  id bigint generated always as identity primary key,
  at timestamptz not null default now(),
  app text not null,                -- 앱 이름
  src text not null,                -- 문서 열쇠 또는 표 이름
  sec text not null default '',     -- 문서 안의 구역 (recs · master.mcs …)
  rec text,                         -- 기록 번호
  op text not null,                 -- I 등록 · U 수정 · D 삭제 · X 비교하지 못함
  n int not null default 1,         -- 한 번에 바뀐 건수 (20건이 넘으면 한 줄로 묶는다)
  lab jsonb,                        -- 어떤 기록인지 알아볼 칸들
  ch jsonb,                         -- 수정 {칸:[전,후]} · 삭제 지우기 전 내용 · 묶음 {f:{칸:건수}, recs:[{r,l,c}]}
  who text, page text, how text, ip text,
  txt text                          -- 찾기용
);
create index if not exists app_change_log_at on public.app_change_log (at desc);
create index if not exists app_change_log_app on public.app_change_log (app, at desc);
create index if not exists app_change_log_rec on public.app_change_log (src, sec, rec);
comment on table public.app_change_log is '앱 변경이력 — 서버(chg)가 저장 순간에 넣는다. 조회: app_change_view.html';
alter table public.app_change_log enable row level security;
revoke all on public.app_change_log from public, anon, authenticated;
grant select (id, at, app, src, sec, rec, op, n, lab, ch, who, page, how, txt) on public.app_change_log to anon, authenticated;   -- 접속 IP 는 서버에서만 본다
drop policy if exists app_change_log_read on public.app_change_log;
create policy app_change_log_read on public.app_change_log for select to anon, authenticated using (true);

create table if not exists chg.src (
  src text primary key,             -- kv_store 열쇠(끝에 % 가능) 또는 표 이름
  kind text not null default 'kv',  -- kv · table
  app text not null,
  skip text[] not null default '{}',-- 남기지 않을 구역·칸
  rec text not null default '%',    -- 이 모양의 기록 번호만 남긴다 (재고 전표 : 손으로 넣은 것만 — 나머지는 생산·출하·검사 자료에서 다시 계산된다)
  ins boolean not null default true,-- 새 등록도 남길지 (그 자체가 이력인 목록은 고치거나 지운 것만)
  keys jsonb not null default '{}'  -- {구역: 짝을 찾을 칸}. 기기마다 번호(id)를 새로 매기는 목록은 이 칸으로 같은 기록인지 본다 (a|b,c : a 가 비면 b+c)
);
insert into chg.src (src, kind, app, skip, rec, ins) values
  ('tj_prod_daily_v1',       'kv', '일일 생산일보', '{log,del,mig,appVer,mdel}', '%', true),
  ('tj_raw_stock_v1',        'kv', '재고현황', '{del,cseq,mseq,rseq,id,cid,lot}', '%', true),
  ('tj_cfg_v1',              'kv', '재고현황', '{}', '%', true),
  ('tj_item_chk_v1',         'kv', '재고현황', '{}', '%', true),
  ('tj_item_del_v1',         'kv', '재고현황', '{}', '%', true),
  ('tj_longterm_chk_v1',     'kv', '재고현황', '{}', '%', true),
  ('tj_month_close_v1',      'kv', '재고현황', '{}', '%', true),
  ('tj_sbc_atc_v1',          'kv', '재고현황', '{}', '%', true),
  ('tj_sbc_ext_v1',          'kv', '재고현황', '{last}', '%', true),
  ('tj_sbc_fc_v1',           'kv', '재고현황', '{}', '%', true),
  ('tj_bk_po_v1',            'kv', '재고현황', '{}', '%', true),
  ('calib:data',             'kv', '검교정관리', '{}', '%', true),
  ('taejin_skill_obs_v21',   'kv', '작업자 숙련도 평가', '{updated,ts,del}', '%', true),
  ('tj_effect_eval_v1',      'kv', '유출불량관리', '{xdel,del}', '%', true),
  ('tj_setting_std_v1',      'kv', '금형세팅표준', '{logs,rev,revDate}', '%', true),
  ('patrol_3j5s_v1',         'kv', '3정5S', '{_seed7}', '%', true),
  ('pm:%',                   'kv', '설비정기점검', '{notified}', '%', true),
  ('pm:pm_ntfy_log',         'kv', '', '{}', '%', false),
  ('mold_periodic_v1',       'kv', '금형정기점검', '{user}', '%', true),
  ('mold_wash_v1',           'kv', '금형정기점검', '{}', '%', true),
  ('mold_loc_master_v1',     'kv', '금형 위치 현황판', '{}', '%', true),
  ('mold_loc_audit_v1',      'kv', '금형 위치 현황판', '{}', '%', true),
  ('mold_loc_config_v1',     'kv', '금형 위치 현황판', '{}', '%', true),
  ('mold_loc_rackmaster_v1', 'kv', '금형 위치 현황판', '{}', '%', true),
  ('mold_loc_mcstatus_v1',   'kv', '금형 위치 현황판', '{}', '%', true),
  ('mold_loc_history_v1',    'kv', '금형 위치 현황판', '{}', '%', false),
  ('4m_iflow_v1',            'kv', '4M변경·초기유동관리', '{}', '%', true),
  ('tj_training_v1',         'kv', '교육관리', '{del,sv}', '%', true),
  ('tj_training_scan_v1|%',  'kv', '교육관리', '{}', '%', true),
  ('tj_training_img_v1',     'kv', '교육관리', '{}', '%', true),
  ('stock_item',                'table', '재고현황', '{}', '%', true),
  ('stock_ledger',              'table', '재고현황', '{}', 'MAN|%', true),
  ('mold_master',               'table', '금형 QR', '{}', '%', true),
  ('repair_data',               'table', '금형 QR', '{}', '%', true),
  ('special_defect_reports',    'table', '특별불량보고서', '{}', '%', true),
  ('qc_instrument_uncertainty', 'table', '검교정관리', '{}', '%', true),
  ('eval_alarm_config',         'table', '작업자 숙련도 평가', '{last_sent_on}', '%', true),
  ('p_check_template',          'table', '설비정기점검', '{}', '%', true),
  ('p_check_approval_route',    'table', '설비정기점검', '{}', '%', true)
on conflict (src) do update set kind = excluded.kind, app = excluded.app, skip = excluded.skip, rec = excluded.rec, ins = excluded.ins;
update chg.src set keys = '{"coils": "cno", "mled": "uid|mk|cno,d,k,q", "bom": "pn"}' where src = 'tj_raw_stock_v1';

do $do$ begin
  if to_regtype('chg.pair') is null then create type chg.pair as (id text, a jsonb, b jsonb); end if;
end $do$;

-- ---------- 값 다듬기 ----------
-- 비밀번호·토큰은 내용을 남기지 않고, 사진은 (사진), 긴 글은 앞부분만 남긴다
create or replace function chg.hide(k text) returns boolean language sql immutable parallel safe set search_path = pg_catalog, pg_temp as $fn$
  select k ~* '(^|[_.])(pin|pwd|pw|passwd|password|token|secret|apikey|api_key)$|_pin$|pin_hash'
$fn$;
create or replace function chg.clean(v jsonb) returns jsonb language plpgsql immutable set search_path = pg_catalog, pg_temp as $fn$
declare t text := v::text;
begin
  if t ~ '"data:' then t := regexp_replace(t, '"data:[^"]*"', '"(사진)"', 'g'); end if;
  if t ~* 'pin|pwd|pass|token|secret|api_?key' then
    t := regexp_replace(t, '("(?:[^"]*_)?(?:pin|pwd|pw|passwd|password|token|secret|apikey|api_key|pin_hash)": )("[^"]*"|[0-9.]+)', '\1"(감춤)"', 'gi');
  end if;
  return t::jsonb;
end $fn$;
create or replace function chg.clip(k text, v jsonb, lim int default 400) returns jsonb language plpgsql immutable set search_path = pg_catalog, pg_temp as $fn$
declare t text;
begin
  if v is null or jsonb_typeof(v) = 'null' then return null; end if;
  if chg.hide(k) then return '"(감춤)"'; end if;
  if jsonb_typeof(v) = 'string' then
    t := v #>> '{}';
    if t like 'data:%' then return '"(사진)"'; end if;
    return case when length(t) > lim then to_jsonb(left(t, lim) || '…') else v end;
  end if;
  if jsonb_typeof(v) in ('object', 'array') then
    v := chg.clean(v); t := v::text;
    return case when length(t) > lim * 2 then to_jsonb(left(t, lim * 2) || '…') else v end;
  end if;
  return v;
end $fn$;
-- 어떤 기록인지 알아볼 칸 : 짧은 값만
create or replace function chg.lab(r jsonb) returns jsonb language sql immutable set search_path = pg_catalog, pg_temp as $fn$
  select case when jsonb_typeof(r) = 'object' then (
    select jsonb_object_agg(k, v) from jsonb_each(r) e(k, v)
     where jsonb_typeof(v) in ('string', 'number', 'boolean') and length(v #>> '{}') between 1 and 60 and v #>> '{}' not like 'data:%' and not chg.hide(k)
       and k not in ('ua', 'updated_at', 'updatedAt', 'created_at')) end
$fn$;

-- ---------- 전후 비교 ----------
create or replace function chg.nm(e jsonb, ks text[]) returns text language sql immutable set search_path = pg_catalog, pg_temp as $fn$
  select string_agg(nullif(e->>f, ''), ' · ' order by i) from unnest(ks) with ordinality x(f, i)
$fn$;
-- 정해 둔 칸으로 짝 찾기 : 'uid|cno,d' = uid, 비었으면 cno+d
create or replace function chg.ky(e jsonb, spec text) returns text language sql immutable set search_path = pg_catalog, pg_temp as $fn$
  select k from (select i, chg.nm(e, string_to_array(s, ',')) k from unnest(string_to_array(spec, '|')) with ordinality x(s, i)) z where k is not null order by i limit 1
$fn$;
-- 배열에서 달라진 것만 골라 짝을 짓는다 (번호가 없는 배열은 품번·금형번호·이름 순으로 짝을 찾는다)
create or replace function chg.pairs(o jsonb, n jsonb, spec text default null) returns chg.pair[] language plpgsql stable set search_path = pg_catalog, pg_temp as $fn$
declare d jsonb[]; a jsonb[]; k text; ks text[]; r chg.pair[]; ok boolean;
begin
  select coalesce(array_agg(e) filter (where c > 0), '{}'), coalesce(array_agg(e) filter (where c < 0), '{}') into d, a
    from (select e, sum(s) c from (select e, 1 s from jsonb_array_elements(o) e union all select e, -1 from jsonb_array_elements(n) e) z group by e having sum(s) <> 0) q,
         generate_series(1, abs(c)::int);
  if cardinality(d) + cardinality(a) = 0 then return '{}'; end if;
  if spec is not null then
    return array(select row(coalesce(x.w, y.w), x.e, y.e)::chg.pair
      from (select z.w, z.e, row_number() over (partition by z.w) i from (select chg.ky(q.e, spec) w, q.e from unnest(d) q(e)) z) x
      full join (select z.w, z.e, row_number() over (partition by z.w) i from (select chg.ky(q.e, spec) w, q.e from unnest(a) q(e)) z) y on x.w = y.w and x.i = y.i order by coalesce(x.w, y.w));
  end if;
  foreach k in array array['id','key','uid','serial','품번,금형번호','pn,mn','cno','no','mno','code','mc,pn','품번','pn','name','n','grp','t'] loop
    ks := string_to_array(k, ',');
    select coalesce(bool_and(c = u and m), false) into ok from (
      select count(*) c, count(distinct chg.nm(e, ks)) u, bool_and(coalesce(e->>ks[1], '') <> '') m
        from (select 1 g, e from unnest(d) e union all select 2, e from unnest(a) e) q group by g) z;
    exit when ok;
  end loop;
  if ok then
    select array_agg(row(coalesce(x.k, y.k), x.e, y.e)::chg.pair order by coalesce(x.k, y.k)) into r
      from (select chg.nm(e, ks) k, e from unnest(d) e) x full join (select chg.nm(e, ks) k, e from unnest(a) e) y on x.k = y.k;
    return r;
  elsif cardinality(d) = 1 and cardinality(a) = 1 then
    return array[row(null, d[1], a[1])::chg.pair];
  end if;
  return array(select row(coalesce(e->>'id', e->>'key', e->>'no'), e, null)::chg.pair from unnest(d) e)
      || array(select row(coalesce(e->>'id', e->>'key', e->>'no'), null, e)::chg.pair from unnest(a) e);
end $fn$;

create or replace function chg.all_obj(v jsonb) returns boolean language sql immutable set search_path = pg_catalog, pg_temp as $fn$
  select case when v is null or jsonb_typeof(v) = 'null' then true when jsonb_typeof(v) <> 'array' then false
    else not exists (select 1 from jsonb_array_elements(v) e where jsonb_typeof(e) <> 'object') end
$fn$;
-- {번호: 기록} 모양인지 : 값이 모두 묶음이거나 칸이 25개를 넘으면 기록 목록으로 본다
create or replace function chg.is_map(v jsonb) returns boolean language sql immutable set search_path = pg_catalog, pg_temp as $fn$
  select count(*) > 25 or (count(*) > 0 and bool_and(jsonb_typeof(value) in ('object', 'array'))) from jsonb_each(v)
$fn$;

-- 화면 저장은 3초가 넘으면 서버가 취소한다 → 비교가 길어지면 2초에서 스스로 그만둔다 (저장은 그대로 된다)
create or replace function chg.tick() returns void language plpgsql stable set search_path = pg_catalog, pg_temp as $fn$
begin
  if clock_timestamp() - statement_timestamp() > interval '2 seconds' then raise exception '바뀐 것이 많아 비교를 마치지 못함'; end if;
end $fn$;
-- 기록 두 개에서 달라진 칸 (안쪽 묶음까지 따라간다). 빈칸 ↔ 없음, "10" ↔ 10 은 같은 값으로 본다
create or replace function chg.fields(a jsonb, b jsonb, skip text[], pre text default '', lev int default 0) returns table (p text, x jsonb, y jsonb)
language plpgsql stable set search_path = pg_catalog, pg_temp as $fn$
declare r record; ta text; tb text; q chg.pair; nn int;
begin
  if lev = 0 then perform chg.tick(); end if;
  for r in select k, a->k va, b->k vb from (select jsonb_object_keys(a) k union select jsonb_object_keys(b)) z
            where (a->k) is distinct from (b->k) and not (k = any (skip)) order by 1 loop
    ta := coalesce(jsonb_typeof(r.va), 'null'); tb := coalesce(jsonb_typeof(r.vb), 'null'); p := pre || r.k;
    if ta = 'object' and tb = 'object' and lev < 6 then
      return query select * from chg.fields(r.va, r.vb, skip, p || '.', lev + 1);
    elsif ta = 'array' and tb = 'array' and lev < 6 then
      if r.va::text ~ '^\["data:' or r.vb::text ~ '^\["data:' then
        x := to_jsonb('사진 ' || jsonb_array_length(r.va) || '장'); y := to_jsonb('사진 ' || jsonb_array_length(r.vb) || '장'); return next;
      elsif chg.all_obj(r.va) and chg.all_obj(r.vb) then
        foreach q in array chg.pairs(r.va, r.vb) loop
          if q.a is null or q.b is null then p := pre || r.k || '[' || coalesce(q.id, '') || ']'; x := q.a; y := q.b; return next;
          else return query select * from chg.fields(q.a, q.b, skip, pre || r.k || '[' || coalesce(q.id, '') || '].', lev + 1); end if;
        end loop;
      else
        nn := jsonb_array_length(r.va);
        if nn = jsonb_array_length(r.vb) and nn <= 60 and (select count(*) from generate_series(0, nn - 1) i where r.va->i is distinct from r.vb->i) <= 12 then
          return query select pre || r.k || '[' || (i + 1) || ']', r.va->i, r.vb->i from generate_series(0, nn - 1) i where r.va->i is distinct from r.vb->i;
        elsif nn + jsonb_array_length(r.vb) <= 24 then x := r.va; y := r.vb; return next;
        else
          x := (select jsonb_agg(e) from (select e from jsonb_array_elements(r.va) e except all select e from jsonb_array_elements(r.vb) e) z);
          y := (select jsonb_agg(e) from (select e from jsonb_array_elements(r.vb) e except all select e from jsonb_array_elements(r.va) e) z);
          if x is not null or y is not null then return next; end if;
        end if;
      end if;
    elsif ta not in ('object', 'array') and tb not in ('object', 'array') and coalesce(r.va #>> '{}', '') = coalesce(r.vb #>> '{}', '') then
      continue;
    elsif (ta = 'null' and r.vb in ('{}', '[]')) or (tb = 'null' and r.va in ('{}', '[]')) then
      continue;
    else x := r.va; y := r.vb; return next;
    end if;
  end loop;
end $fn$;

-- ---------- 기록 넣기 ----------
create or replace function chg.add(c jsonb, p_sec text, p_rec text, p_op text, p_n int, p_lab jsonb, p_ch jsonb) returns void
language sql security definer set search_path = pg_catalog, pg_temp as $fn$
  insert into public.app_change_log (app, src, sec, rec, op, n, lab, ch, who, page, how, ip, txt)
  values (c->>'app', c->>'src', coalesce(p_sec, ''), left(p_rec, 200), p_op, p_n, p_lab, p_ch, c->>'who', c->>'page', c->>'how', c->>'ip',
    left(lower(concat_ws(' ', p_rec, (select string_agg(value, ' ') from jsonb_each_text(p_lab)), p_ch::text)), case when p_n > 1 then 60000 else 6000 end))
$fn$;

-- 짝지은 기록들을 한 구역의 이력으로 : 20건까지는 한 건씩, 더 많으면 한 줄로 묶는다
create or replace function chg.put(c jsonb, skip text[], ins boolean, sec text, ps chg.pair[]) returns void
language plpgsql security definer set search_path = pg_catalog, pg_temp as $fn$
declare k text; m int; t record; rs jsonb; fs jsonb;
begin
  if ps is null or cardinality(ps) = 0 then return; end if;
  foreach k in array array['D', 'U', 'I'] loop
    perform chg.tick();
    -- r 번호 · l 알아볼 칸 · c 내용 (수정 {칸:[전,후]} · 삭제 지우기 전 내용)
    select count(*), jsonb_agg(jsonb_build_object('r', y.id, 'l', y.l, 'c', y.cc) order by y.i) filter (where y.i <= case k when 'D' then 2000 else 400 end) into m, rs from (
     select z.*, row_number() over (order by z.o) i from (
      select q.id, q.o, chg.lab(coalesce(q.b, q.a)) l,
        case k
          when 'U' then (select jsonb_object_agg(f.p, jsonb_build_array(chg.clip(f.p, f.x), chg.clip(f.p, f.y)))
                           from (select * from chg.fields(case when jsonb_typeof(q.a) = 'object' and jsonb_typeof(q.b) = 'object' then q.a else jsonb_build_object('', q.a) end,
                                                          case when jsonb_typeof(q.a) = 'object' and jsonb_typeof(q.b) = 'object' then q.b else jsonb_build_object('', q.b) end, skip) limit 80) f)
          when 'D' then case when jsonb_typeof(q.a) = 'object' then (select jsonb_object_agg(e.k, chg.clip(e.k, e.v, 1500)) from jsonb_each(q.a) e(k, v) where chg.clip(e.k, e.v) is not null and e.v not in ('""', '{}', '[]'))
                        else jsonb_build_object('', chg.clip('', q.a)) end
          else case when jsonb_typeof(q.b) <> 'object' then jsonb_build_object('', jsonb_build_array(null, chg.clip('', q.b))) end
        end cc
      from unnest(ps) with ordinality q(id, a, b, o)
      where case k when 'U' then q.a is not null and q.b is not null and (jsonb_typeof(q.a) <> 'object' or jsonb_typeof(q.b) <> 'object' or (q.a - skip) is distinct from (q.b - skip))
                   when 'D' then q.b is null else ins and q.a is null end
      order by q.o limit 5000) z
     where k <> 'U' or z.cc is not null) y;
    if m = 0 then continue; end if;
    if m <= 20 then
      for t in select e->>'r' r, nullif(e->'l', 'null') l, nullif(e->'c', 'null') cc from jsonb_array_elements(rs) e loop
        perform chg.add(c, sec, t.r, k, 1, t.l, t.cc);
      end loop;
    else
      select jsonb_object_agg(f, cnt) into fs from (select f, count(*) cnt from jsonb_array_elements(rs) e, jsonb_object_keys(case when k = 'U' then e->'c' else '{}' end) f group by f order by 2 desc limit 40) z;
      perform chg.add(c, sec, null, k, m, null, jsonb_build_object('f', coalesce(fs, '{}'), 'recs', rs));
    end if;
  end loop;
end $fn$;

-- 문서 한 장의 전후 비교 : 구역마다 기록 목록이면 짝을 지어, 설정이면 바뀐 칸만
create or replace function chg.doc(c jsonb, skip text[], ins boolean, o jsonb, n jsonb, pre text default '', lev int default 0) returns void
language plpgsql security definer set search_path = pg_catalog, pg_temp as $fn$
declare r record; ty text; va jsonb; vb jsonb; lo jsonb := '{}'; ln jsonb := '{}'; ch jsonb;
begin
  if jsonb_typeof(o) = 'array' and jsonb_typeof(n) = 'array' and chg.all_obj(o) and chg.all_obj(n) then perform chg.put(c, skip, ins, pre, chg.pairs(o, n, c->'keys'->>pre)); return; end if;
  if jsonb_typeof(o) <> 'object' or jsonb_typeof(n) <> 'object' then o := jsonb_build_object('', o); n := jsonb_build_object('', n);
  elsif lev = 0 and chg.is_map(case when n = '{}' then o else n end) and not n ?| array['recs', 'items', 'evals', 'hist', 'plans', 'months', 'racks', 'coils', 'machines', '생산', '품질'] then
    perform chg.put(c, skip, ins, pre, array(select row(coalesce(a.key, b.key), a.value, b.value)::chg.pair from jsonb_each(o) a full join jsonb_each(n) b using (key) where a.value is distinct from b.value order by 1));
    return;
  end if;
  for r in select k, o->k x, n->k y from (select jsonb_object_keys(o) k union select jsonb_object_keys(n)) z where (o->k) is distinct from (n->k) and not (k = any (skip)) order by 1 loop
    va := nullif(r.x, 'null'); vb := nullif(r.y, 'null'); ty := jsonb_typeof(coalesce(vb, va));
    if ty = 'array' and (va->0 is not null or vb->0 is not null) and chg.all_obj(va) and chg.all_obj(vb) then
      perform chg.put(c, skip, ins, pre || r.k, chg.pairs(coalesce(va, '[]'), coalesce(vb, '[]'), c->'keys'->>(pre || r.k)));
    elsif ty = 'object' and coalesce(jsonb_typeof(va), 'object') = 'object' and lev < 4 then
      va := coalesce(va, '{}'); vb := coalesce(vb, '{}');
      if chg.is_map(va || vb) then
        perform chg.put(c, skip, ins, pre || r.k, array(select row(coalesce(a.key, b.key), a.value, b.value)::chg.pair from jsonb_each(va) a full join jsonb_each(vb) b using (key) where a.value is distinct from b.value order by 1));
      else perform chg.doc(c, skip, ins, va, vb, pre || r.k || '.', lev + 1); end if;
    else lo := lo || jsonb_build_object(r.k, r.x); ln := ln || jsonb_build_object(r.k, r.y); end if;
  end loop;
  if ln <> '{}' then
    select jsonb_object_agg(f.p, jsonb_build_array(chg.clip(f.p, f.x), chg.clip(f.p, f.y))) into ch from (select * from chg.fields(lo, ln, skip) limit 80) f;
    if ch is not null then perform chg.add(c, rtrim(pre, '.'), null, 'U', 1, null, ch); end if;
  end if;
end $fn$;

-- 누가 : 화면이 실어 보낸 이름. 예약 작업·서버 프로그램은 (서버)
create or replace function chg.ctx(p_app text, p_src text) returns jsonb
language plpgsql stable security definer set search_path = pg_catalog, pg_temp as $fn$
declare h jsonb; w text; pg text; job text; how text;
begin
  begin h := nullif(current_setting('request.headers', true), '')::jsonb; exception when others then h := null; end;
  if h is null then
    begin select j.jobname into job from cron.job_run_details d join cron.job j using (jobid) where d.job_pid = pg_backend_pid() and d.status = 'running' order by d.runid desc limit 1; exception when others then job := null; end;
    return jsonb_build_object('app', p_app, 'src', p_src, 'who', '(서버)', 'page', coalesce(job, session_user::text), 'how', 'auto');
  end if;
  begin w := left(public.tj_urldecode(h->>'x-tj-user'), 50); exception when others then w := null; end;
  if w in ('(미로그인)', '(미확인)') then w := null; end if;
  begin pg := left(public.tj_urldecode(h->>'x-tj-page'), 80); exception when others then pg := left(h->>'x-tj-page', 80); end;
  how := case when h->>'x-tj-how' = 'auto' then 'auto' end;
  if h->>'user-agent' ~* '^(node|undici|python|curl|deno|postman)' then w := coalesce(nullif(w, ''), '(프로그램)'); how := 'auto'; end if;
  if coalesce(nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'role', '') = 'service_role' then w := coalesce(nullif(w, ''), '(서버)'); how := 'auto'; end if;
  return jsonb_strip_nulls(jsonb_build_object('app', p_app, 'src', p_src, 'who', nullif(w, ''), 'page', coalesce(nullif(pg, ''), left(h->>'referer', 80), left(h->>'origin', 80)), 'how', how,
    'ip', nullif(trim(split_part(coalesce(h->>'x-forwarded-for', h->>'cf-connecting-ip', ''), ',', 1)), '')));
end $fn$;

-- 비교하지 못한 저장도 흔적은 남긴다
create or replace function chg.lost(p_app text, p_src text, why text) returns void
language plpgsql security definer set search_path = pg_catalog, pg_temp as $fn$
begin
  perform chg.add(chg.ctx(p_app, p_src), '', null, 'X', 1, null, jsonb_build_object('사유', left(why, 200)));
exception when others then null;
end $fn$;

create or replace function chg.base_skip() returns text[] language sql immutable set search_path = pg_catalog, pg_temp as $fn$
  select array['ua', 'updated_at', 'updatedAt', 'modify_date', '_ch', '_bu', 'rawPullAt', 'mod']
$fn$;

-- ---------- 저장 순간에 실행 ----------
create or replace function chg.on_kv() returns trigger language plpgsql security definer set search_path = pg_catalog, pg_temp as $fn$
declare s chg.src; k text; c jsonb; o jsonb; n jsonb;
begin
  k := case when tg_op = 'DELETE' then old.key else new.key end;
  select * into s from chg.src where kind = 'kv' and k like src order by length(src) desc, src limit 1;
  if s.app is null or s.app = '' then return null; end if;
  if clock_timestamp() - statement_timestamp() > interval '1.5 seconds' then perform chg.lost(s.app, k, '서버가 느려 비교를 건너뜀'); return null; end if;
  if tg_op = 'UPDATE' then
    -- 큰 문서(2MB)는 압축되어 있어 볼 때마다 다시 푼다 → 빈 것을 이어 붙여 한 번만 풀어 놓고 쓴다
    o := case jsonb_typeof(old.value) when 'object' then old.value || '{}' when 'array' then old.value || '[]' else old.value end;
    n := case jsonb_typeof(new.value) when 'object' then new.value || '{}' when 'array' then new.value || '[]' else new.value end;
    if o = n then return null; end if;
    perform chg.doc(chg.ctx(s.app, k) || jsonb_build_object('keys', s.keys), s.skip || chg.base_skip(), s.ins, o, n);
  else
    c := chg.ctx(s.app, k);
    perform chg.add(c, '', k, case when tg_op = 'DELETE' then 'D' else 'I' end, 1, case when tg_op = 'DELETE' then chg.lab(old.value) else chg.lab(new.value) end, null);
  end if;
  return null;
exception when others then
  perform chg.lost(s.app, k, sqlerrm);
  return null;
end $fn$;

create or replace function chg.on_table() returns trigger language plpgsql security definer set search_path = pg_catalog, pg_temp as $fn$
declare s chg.src; ps chg.pair[]; pk text[] := string_to_array(tg_argv[0], ','); sk text[];
begin
  select * into s from chg.src where kind = 'table' and src = tg_table_name;
  if s.app is null then return null; end if;
  sk := s.skip || chg.base_skip();
  if tg_op = 'UPDATE' then
    select array_agg(row(coalesce(a.k, b.k), a.j, b.j)::chg.pair) into ps
      from (select j, chg.nm(j, pk) k from (select to_jsonb(o.*) j from o) q) a
      full join (select j, chg.nm(j, pk) k from (select to_jsonb(n.*) j from n) q) b on a.k = b.k
     where (a.j - sk) is distinct from (b.j - sk) and coalesce(a.k, b.k) like s.rec;
  elsif tg_op = 'INSERT' then
    select array_agg(row(k, null, j)::chg.pair) into ps from (select j, chg.nm(j, pk) k from (select to_jsonb(n.*) j from n) q) b where k like s.rec;
  else
    select array_agg(row(k, j, null)::chg.pair) into ps from (select j, chg.nm(j, pk) k from (select to_jsonb(o.*) j from o) q) a where k like s.rec;
  end if;
  if ps is not null then perform chg.put(chg.ctx(s.app, s.src), sk, s.ins, '', ps); end if;
  return null;
exception when others then
  perform chg.lost(s.app, tg_table_name, sqlerrm);
  return null;
end $fn$;

drop trigger if exists app_change on public.kv_store;
create trigger app_change after insert or update or delete on public.kv_store for each row execute function chg.on_kv();
do $do$
declare r record;
begin
  for r in select s.src t, (select string_agg(a.attname, ',' order by k.o) from pg_index i, unnest(i.indkey::int2[]) with ordinality k(n, o), pg_attribute a
                             where i.indrelid = to_regclass('public.' || s.src) and i.indisprimary and a.attrelid = i.indrelid and a.attnum = k.n) pk
             from chg.src s where s.kind = 'table' and to_regclass('public.' || s.src) is not null loop
    execute format('drop trigger if exists app_change_i on public.%1$I; drop trigger if exists app_change_u on public.%1$I; drop trigger if exists app_change_d on public.%1$I', r.t);
    execute format('create trigger app_change_i after insert on public.%I referencing new table as n for each statement execute function chg.on_table(%L)', r.t, r.pk);
    execute format('create trigger app_change_u after update on public.%I referencing old table as o new table as n for each statement execute function chg.on_table(%L)', r.t, r.pk);
    execute format('create trigger app_change_d after delete on public.%I referencing old table as o for each statement execute function chg.on_table(%L)', r.t, r.pk);
  end loop;
end $do$;

-- KPI관리는 자료가 다른 서버에 있어 이 서버가 저장을 볼 수 없다 → 화면이 저장에 성공한 뒤 전후를 보내면 여기서 비교해 남긴다
--   p = {rows:[{s:표, r:번호, a:전, b:후}]}
create or replace function public.app_change_add(p jsonb) returns int
language plpgsql security definer set search_path = pg_catalog, pg_temp as $fn$
declare r record; c jsonb; m int := 0;
begin
  if p is null or length(p::text) > 600000 or jsonb_typeof(p->'rows') <> 'array' or jsonb_array_length(p->'rows') not between 1 and 500 then return 0; end if;
  c := chg.ctx('KPI관리', 'kpi');
  for r in select e->>'s' s, array_agg(row(e->>'r', nullif(e->'a', 'null'), nullif(e->'b', 'null'))::chg.pair) ps from jsonb_array_elements(p->'rows') e
            where e->>'s' ~ '^kpi_[a-z_]{2,30}$' and (jsonb_typeof(e->'a') = 'object' or jsonb_typeof(e->'b') = 'object') group by 1 loop
    perform chg.put(c || jsonb_build_object('src', r.s), chg.base_skip(), true, '', r.ps);
    m := m + cardinality(r.ps);
  end loop;
  return m;
end $fn$;

revoke all on all functions in schema chg from public;
revoke all on all tables in schema chg from public, anon, authenticated;
revoke all on function public.app_change_add(jsonb) from public;
grant execute on function public.app_change_add(jsonb) to anon, authenticated;

-- 되돌리기 (저장 기능에는 영향 없음 · 기록은 표에 그대로 남는다)
--   drop function public.app_change_add(jsonb); drop schema chg cascade;
