set local lock_timeout = '5s';
-- ============================================================
--  기록 삭제 막기 · 지운 기록 보관                (2026-12-29)
--   ① 지우는 화면이 없는 표 83종 : 공개 키로는 지울 수 없게 한다
--   ② 화면에서 지우는 표         : 지울 수 있지만 지운 내용을 keep.deleted_rows 에 남긴다
--                                  한 번에 500건 넘게 지우는 요청은 거절한다
--   ③ 되살리기                   : select keep.restore(array['<묶음 번호>'],'<누가>')
--   keep 스키마는 REST 로 열려 있지 않다 (화면·공개 키로는 볼 수도 고칠 수도 없다)
-- ============================================================
create schema if not exists keep;
comment on schema keep is '지운 기록 보관 · 매월 보관본 (화면·공개 키로는 볼 수 없음)';
revoke all on schema keep from public;

create table if not exists keep.deleted_rows (
  id bigint generated always as identity primary key,
  at timestamptz not null default now(),
  tx text not null,                    -- 같은 요청에서 함께 지워진 것끼리 묶는 번호
  tbl text not null,
  row_id text,
  row_data jsonb not null,             -- 지우기 직전 내용 그대로
  user_name text, page text, client_ip text, ua text,
  restored_at timestamptz, restored_by text
);
create index if not exists deleted_rows_at on keep.deleted_rows (at desc);
create index if not exists deleted_rows_tx on keep.deleted_rows (tx);
comment on table keep.deleted_rows is '화면에서 지운 기록의 보관함 — keep.on_delete 가 넣고 keep.restore 로 되살린다';
alter table keep.deleted_rows enable row level security;

-- 지운 뒤에 실행 : 화면·앱 요청(REST)만 다룬다. 예약 작업·관리자 SQL 은 그대로 둔다
--   tg_argv[0] copy = 지운 내용 보관 + 건수 제한 / limit = 건수 제한만 (다른 곳에 이미 이력이 남는 표)
--   tg_argv[1] 기본키 열(쉼표)   tg_argv[2] 이 건수 이상을 지워 표가 비면 거절 (0 = 안 함)
create or replace function keep.on_delete() returns trigger
language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $fn$
declare h jsonb; n bigint; who text; u text; pg text; w int := tg_argv[2]::int; e boolean := false;
begin
  begin h := nullif(current_setting('request.headers', true), '')::jsonb; exception when others then h := null; end;
  if h is null then return null; end if;
  select count(*) into n from old_rows;
  if n = 0 then return null; end if;
  who := coalesce(nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'role', '');
  if who <> 'service_role' then
    if w > 0 and n >= w then execute format('select not exists (select 1 from public.%I)', tg_table_name) into e; end if;
    if n > 500 or e then
      raise exception '%', case when n > 500 then '한 번에 500건 넘게 지울 수 없습니다' else '표 전체를 한꺼번에 지울 수 없습니다' end
          || format(' (%s %s건). 아무것도 지우지 않았습니다.', tg_table_name, n)
        using hint = '꼭 지워야 하면 품질관리팀에 알려 주세요.';
    end if;
  end if;
  if tg_argv[0] <> 'copy' then return null; end if;
  begin u := left(tj_urldecode(h->>'x-tj-user'), 50); exception when others then u := left(h->>'x-tj-user', 50); end;
  begin pg := left(tj_urldecode(h->>'x-tj-page'), 80); exception when others then pg := left(h->>'x-tj-page', 80); end;
  insert into keep.deleted_rows (tx, tbl, row_id, row_data, user_name, page, client_ip, ua)
  select pg_current_xact_id()::text, tg_table_name,
         (select string_agg(j->>k, ' · ' order by o) from unnest(string_to_array(tg_argv[1], ',')) with ordinality x(k, o)), j,
         case when who = 'service_role' then '(서버 작업)' else coalesce(nullif(u, ''), '(미확인)') end,
         coalesce(nullif(pg, ''), h->>'origin'),
         nullif(trim(split_part(coalesce(h->>'x-forwarded-for', h->>'cf-connecting-ip', ''), ',', 1)), ''),
         left(h->>'user-agent', 200)
  from (select to_jsonb(d.*) j from old_rows d) q;      -- d.* : 표에 d 라는 칸이 있어도 한 줄 전체
  return null;
end $fn$;

-- 되살리기 : 넘겨받은 묶음(들)을 한꺼번에. 표의 상하 관계를 따져 상위 기록부터 넣고, 하나라도 안 되면 모두 그대로 둔다
--   저장할 때 값을 다시 계산하거나 알림을 보내는 트리거는 그동안 멈춘다 (지우기 전 값 그대로 · 알림 재발송 없음)
create or replace function keep.restore(p_tx text[], p_by text) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public, pg_temp set lock_timeout = '5s' set statement_timeout = '60s' as $fn$
declare r record; g record; cols text; n int; ok int := 0; dup int := 0; undo text[] := '{}'; x text;
begin
  for g in select distinct c.relname::text t, t.tgname::text trg from keep.deleted_rows d
             join pg_class c on c.relnamespace = 'public'::regnamespace and c.relname = d.tbl
             join pg_trigger t on t.tgrelid = c.oid and not t.tgisinternal and t.tgenabled = 'O'
                              and t.tgtype & 4 = 4 and (t.tgtype & 2 = 2 or t.tgtype & 1 = 0)      -- 넣기 전 계산 · 넣은 뒤 알림
            where d.tx = any(p_tx) and d.restored_at is null order by 1, 2 loop
    execute format('alter table public.%I disable trigger %I', g.t, g.trg);
    undo := undo || format('alter table public.%I enable trigger %I', g.t, g.trg);
  end loop;
  for r in
    with recursive s as (select distinct tbl collate "C" tbl from keep.deleted_rows where tx = any(p_tx) and restored_at is null),
    fk as (select distinct c.relname::text child, p.relname::text parent from pg_constraint k join pg_class c on c.oid = k.conrelid join pg_class p on p.oid = k.confrelid
            where k.contype = 'f' and k.conrelid <> k.confrelid and c.relnamespace = 'public'::regnamespace),
    lv as (select tbl, 0 n from s union select fk.child, lv.n + 1 from lv join fk on fk.parent = lv.tbl join s on s.tbl = fk.child where lv.n < 20)
    select d.id, d.tbl, d.row_data from keep.deleted_rows d
     where d.tx = any(p_tx) and d.restored_at is null order by (select max(lv.n) from lv where lv.tbl = d.tbl), d.id
  loop
    select string_agg(quote_ident(a.attname), ',' order by a.attnum) into cols from pg_attribute a
     where a.attrelid = to_regclass('public.' || quote_ident(r.tbl)) and a.attnum > 0 and not a.attisdropped
       and a.attgenerated = '' and r.row_data ? a.attname::text;
    if cols is null then raise exception '표 % 이(가) 없어 되살릴 수 없습니다', r.tbl; end if;
    execute format('insert into public.%1$I (%2$s) overriding system value select %2$s from jsonb_populate_record(null::public.%1$I, $1) on conflict do nothing', r.tbl, cols) using r.row_data;
    get diagnostics n = row_count;
    if n > 0 then
      ok := ok + 1; update keep.deleted_rows set restored_at = now(), restored_by = p_by where id = r.id;
    else dup := dup + 1; end if;                                     -- 같은 기록이 이미 있으면 건드리지 않는다
  end loop;
  foreach x in array undo loop execute x; end loop;
  return jsonb_build_object('ok', ok, 'dup', dup);
end $fn$;

-- 공개 키로 지울 수 있는 표(와 함께 지워지는 하위 표)에 보관 장치를 붙인다
--   새로 생긴 표에는 저절로 붙이지 않는다 (통째로 바꿔 넣는 프로그램이 갑자기 거절당하지 않게).
--   장치 없는 새 표는 조회 화면(audit_view.html)에 나온다 → 확인한 뒤 select keep.protect(); 를 다시 부르면 붙는다
create or replace function keep.unprotected() returns table (t text, pk text)
language sql stable security definer set search_path = pg_catalog, public, pg_temp as $fn$
    with recursive can as (
      select c.oid from pg_class c
       where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p')
         and (has_table_privilege('anon', c.oid, 'DELETE') or has_table_privilege('authenticated', c.oid, 'DELETE'))
         and (not c.relrowsecurity or exists (select 1 from pg_policy p where p.polrelid = c.oid and p.polcmd in ('*', 'd')
              and p.polroles && array[0, 'anon'::regrole::oid, 'authenticated'::regrole::oid]::oid[]))
    ), hit as (
      select oid from can
      union select f.conrelid from pg_constraint f join hit on f.confrelid = hit.oid where f.contype = 'f' and f.confdeltype = 'c'
    )
    select c.relname::text t,
           coalesce((select string_agg(a.attname, ',' order by k.o) from pg_index i, unnest(i.indkey::int2[]) with ordinality k(n, o), pg_attribute a
                      where i.indrelid = c.oid and i.indisprimary and a.attrelid = c.oid and a.attnum = k.n), '') pk
      from hit join pg_class c using (oid)
     where c.relname not in ('andon_msg', 'qc_active_session')       -- 표시용 알림 · 검사 중 표시 (수시로 생기고 지워짐)
       and not exists (select 1 from pg_trigger g where g.tgrelid = c.oid and g.tgname = 'keep_on_delete')
     order by 1
$fn$;
create or replace function keep.protect() returns setof text
language plpgsql set search_path = pg_catalog, public, pg_temp as $fn$
declare r record;
begin
  for r in select * from keep.unprotected() loop
    execute format('create trigger keep_on_delete after delete on public.%I referencing old table as old_rows for each statement execute function keep.on_delete(%L, %L, %L)',
      r.t,
      case when r.t in ('shipment_work', 'production_close') then 'limit' else 'copy' end,   -- 확정 때마다 비우는 표 · 따로 이력이 남는 표
      r.pk,
      case r.t when 'raceway_settings' then 5 when 'material_log' then 50 else 0 end);        -- '전체 초기화' 단추가 반쯤만 지우지 않게 첫 단계에서 거절
    return next r.t;
  end loop;
end $fn$;

revoke all on all functions in schema keep from public;
revoke all on all tables in schema keep from public, anon, authenticated, service_role;

-- ① 지우는 화면이 없는 표 83종
do $do$
declare t text;
begin
  foreach t in array string_to_array('andon,bom,call_light,counter_config,daily_baseline,daily_downtime,defect_history_dup_bak_20261207,env_config,env_current,env_log,exchange_check_history,excluded_heats,illuminance_point,illuminance_user,item_raw_bom,kv_prod_daily_bak_20261124b,kv_prod_daily_bak_20261124c,kv_prod_daily_bak_20261124d,kv_prod_daily_bak_20261125,kv_prod_daily_bak_20261127,kv_prod_daily_bak_20261127b,kv_prod_daily_bak_20261203,kv_prod_daily_bak_20261215,kv_prod_daily_bak_20261215b,kv_prod_daily_bak_20261215c,leave_adjustments,lot_setting_tj,lot_use_history,machine_item_daily,machine_status,mask_setting,material_attachment,mes_check_log_del_20261127,mes_material_input,mes_settings,mold_db,mold_master,mold_master_bak_20261127,mold_model,mold_move_log,move_history,msm2_users,p_app_config,p_machine_group_state,parsing_rule,pending_production_tj,qc_bak_minmax_20261123,qc_box_offset,qc_drawing_history,qc_input_order,qc_machining_inspection,qc_mapping,qc_mes_machine_map,qc_report_config,qc_settings,raw_coil,raw_inventory,raw_item,raw_receipt,raw_use,repair_data,repair_history,scan_relay,setting_check_history,settings,shipment_inspections,shipping_check,shot_count,shot_count_daily,special_defect_approval_log,special_defect_master,stock_ledger_bak_4g600_20261124,stock_ledger_bak_4g650_20261124,stop_code_master,stop_code_master_bak_20261126,twin_cam_view,twin_machine_view,twin_zone,weekly_work_report,work_downtime_entries,work_log,work_log_stop_times_bak_20261126,work_order_cache', ',') loop
    execute format('revoke delete on public.%I from public, anon, authenticated', t);
  end loop;
end $do$;
-- 보기(view)를 거쳐 원래 표를 지우는 길, 표를 통째로 비우는 권한(쓰는 화면 없음)도 닫는다
do $do$
declare v text;
begin
  for v in select c.relname from pg_class c where c.relnamespace = 'public'::regnamespace and c.relkind = 'v' loop
    execute format('revoke delete on public.%I from public, anon, authenticated', v);
  end loop;
end $do$;
revoke truncate on all tables in schema public from public, anon, authenticated;

-- ② 화면에서 지우는 표
select count(*) as protected from keep.protect();
