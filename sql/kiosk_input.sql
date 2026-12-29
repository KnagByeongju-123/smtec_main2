-- ============================================================
--  키오스크 소재 자동투입 도우미(tools/키오스크자동투입.bat)의 서버 쪽        (2026-12-29)
--   코일 QR 장착 → mes_material_input(pending) → 그 호기 키오스크의 도우미가 PIMMES [투입장착]을 대신 누름 → synced
--    kiosk_helper    : 호기별 도우미가 살아 있는지. 완료 화면이 읽어 '자동으로 투입하는 중'을 보일지 정한다
--    kiosk_input_log : 도우미가 보낸 화면 기록. 앱에서는 읽을 수 없고 kiosk_report 로 넣기만 한다 (그림은 14일, 나머지는 60일 뒤 지움)
--    kiosk_poll      : 도우미가 10초마다 부름 → 켜짐 상태와 넣을 코일 1건
--    kiosk_result    : 처리 상태 저장
--   켜고 끄기 : kv_store 의 mes_input_link_v1 (sql/mes_material_input_spec.md 2장). 줄이 없으면 꺼짐
-- ============================================================
create table if not exists public.kiosk_helper (
  machine_code text primary key,                    -- PIMMES 설비코드 (007)
  ver          text,
  ready        boolean not null default false,      -- 사람이 누르는 것을 한 번 보고 익혔는지
  state        text,                                -- on · ready · learn · work · popup · wait · hung · nomain · wrong
  last_seen    timestamptz not null default now(),
  first_seen   timestamptz not null default now()
);
alter table public.kiosk_helper enable row level security;
drop policy if exists kiosk_helper_read on public.kiosk_helper;
create policy kiosk_helper_read on public.kiosk_helper for select to anon, authenticated using (true);   -- 앱은 읽기만
revoke all on public.kiosk_helper from anon, authenticated;
grant select on public.kiosk_helper to anon, authenticated;
/* 지금 대신 눌러 줄 수 있는지 : 최근 3분 안에 신호가 왔고, 익히기가 끝났고, 다른 호기에 잘못 설치된 것(wrong)이 아니다. 휴대폰 시계가 틀려도 되도록 서버 시각으로 본다
   앱에서는 kiosk_helper?select=machine_code,active 처럼 칸으로 읽는다 */
create or replace function public.active(h public.kiosk_helper) returns boolean
language sql stable set search_path = pg_catalog, public, pg_temp as $fn$ select h.ready and h.state is distinct from 'wrong' and h.last_seen > now() - interval '3 minutes' $fn$;

create table if not exists public.kiosk_input_log (
  id           bigint generated always as identity primary key,
  created_at   timestamptz not null default now(),
  machine_code text not null,
  ver          text,
  kind         text,                                -- start · learn · look · hand · dry · act · stuck · nopop · nomain
  input_id     bigint,                              -- mes_material_input.id
  data         jsonb,
  imgs         jsonb,                               -- [{n:이름, b:PNG base64}] 원소재 투입 창과 알림창만
  img_bytes    int not null default 0
);
alter table public.kiosk_input_log enable row level security;   -- 정책 없음 : 앱(공개 키)에서는 읽을 수 없다
revoke all on public.kiosk_input_log from anon, authenticated;
create index if not exists kiosk_input_log_idx on public.kiosk_input_log (machine_code, created_at desc);

create or replace function public.kiosk_poll(p_machine text, p_ver text default null, p_ready boolean default false, p_state text default null) returns jsonb
language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $fn$
declare
  o jsonb := jsonb_build_object('mode', 'off', 'now', extract(epoch from now())); v jsonb; m text; r mes_material_input; st text; sc text; why text;
  later constant text := '자동 투입 제외: 뒤에 다른 코일을 찍음';
begin
  if not exists (select 1 from machine_status where machine_code = p_machine and not coalesce(is_virtual, false)) then return o; end if;
  insert into kiosk_helper as h (machine_code, ver, ready, state) values (p_machine, left(p_ver, 20), coalesce(p_ready, false), left(p_state, 20))
    on conflict (machine_code) do update set ver = excluded.ver, ready = excluded.ready, state = excluded.state, last_seen = now()
    where h.last_seen < now() - interval '45 seconds' or (h.ver, h.ready, h.state) is distinct from (excluded.ver, excluded.ready, excluded.state);

  select value into v from kv_store where key = 'mes_input_link_v1';
  m := case when v->>'mode' in ('on', 'dry') and (jsonb_typeof(v->'machines') is distinct from 'array' or v->'machines' ? p_machine) then v->>'mode' else 'off' end;
  o := o || jsonb_build_object('mode', m, 'every', v->'every');   -- every : 도우미가 묻는 간격(초). 없으면 10초
  if m = 'off' or not coalesce(p_ready, false) then return o; end if;

  -- 이 설비에서 마지막에 찍은 1건만 넣는다. dry(연습)에서는 대기 목록을 바꾸지 않는다
  select * into r from mes_material_input where machine_code = p_machine and status <> 'cancelled' order by id desc limit 1;
  if r.id is null then return o; end if;
  if m = 'on' then
    update mes_material_input set status = 'manual', error_msg = later where machine_code = p_machine and status in ('pending', 'processing') and id < r.id;
  end if;
  if r.attachment_id is not null then select status, spec_check->>'v' into st, sc from material_attachment where id = r.attachment_id; end if;
  -- 뒤에 찍은 코일을 [장착 취소]해서 이 코일이 다시 장착중이 됐다
  if m = 'on' and r.status = 'manual' and r.error_msg = later and st = 'attached' then
    update mes_material_input set status = 'pending', error_msg = null where id = r.id returning * into r;
  end if;
  if r.status not in ('pending', 'processing') or r.receipt_no is null then return o; end if;
  why := case when r.attachment_id is not null and st is distinct from 'attached' then '자동 투입 제외: 장착이 해제됨'
              when sc = 'mismatch' then '자동 투입 제외: 규격이 다른 코일로 기록됨'
              when r.input_time < now() - interval '72 hours' then '자동 투입 제외: 찍은 지 3일이 지남' end;
  if why is not null then
    if m = 'on' then update mes_material_input set status = 'manual', error_msg = why where id = r.id; end if;
    return o;
  end if;
  return o || jsonb_build_object('row', jsonb_build_object('id', r.id, 'receipt_no', r.receipt_no, 'heat_no', r.heat_no, 'kg', r.net_weight, 'at', extract(epoch from r.input_time), 'status', r.status,
    -- 같은 로트 번호가 다른 입고에도 있으면 로트만 보고 '이미 걸려 있다'고 하지 않게 알려 준다
    'dup', exists (select 1 from raw_receipt x where x.heat_no = r.heat_no and split_part(x.receipt_no, '|', 1) <> r.receipt_no)));
end $fn$;

/* 처리 상태 저장. processing 은 대기(pending)인 것만 잡는다 → 그 사이 취소됐으면 false */
create or replace function public.kiosk_result(p_machine text, p_id bigint, p_status text, p_msg text default null) returns boolean
language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $fn$
declare n int;
begin
  update mes_material_input set status = p_status,
      error_msg   = case when p_status in ('pending', 'manual', 'error') then left(p_msg, 300) end,
      mes_result  = case when p_status = 'synced' then left(p_msg, 300) else mes_result end,
      synced_at   = case when p_status = 'synced' then now() else synced_at end,
      retry_count = retry_count + case when p_status = 'pending' and p_msg is not null then 1 else 0 end
    where id = p_id and machine_code = p_machine
      and status = any (case p_status when 'processing' then '{pending}' when 'synced' then '{pending,processing,manual}' when 'pending' then '{pending,processing}' when 'manual' then '{pending,processing}' when 'error' then '{pending,processing}' else '{}' end::text[]);
  get diagnostics n = row_count;
  return n > 0;
end $fn$;

create or replace function public.kiosk_report(p_machine text, p_ver text, p_kind text, p_input bigint default null, p_data jsonb default null, p_imgs jsonb default null) returns void
language plpgsql security definer set search_path = pg_catalog, public, pg_temp as $fn$
declare n int := case when jsonb_typeof(p_imgs) = 'array' and p_imgs <> '[]' then octet_length(p_imgs::text) else 0 end;
begin
  if n = 0 then p_imgs := null; end if;
  update kiosk_input_log set imgs = null, img_bytes = 0 where created_at < now() - interval '14 days' and img_bytes > 0;
  delete from kiosk_input_log where created_at < now() - interval '60 days';
  if not exists (select 1 from machine_status where machine_code = p_machine and not coalesce(is_virtual, false)) then return; end if;
  if (select count(*) from kiosk_input_log where machine_code = p_machine and created_at > now() - interval '1 day') >= 200 then return; end if;
  -- 표 전체는 80MB 까지. 그림은 한 번에 2MB, 호기마다 하루 4MB 까지만 남긴다
  if pg_total_relation_size('public.kiosk_input_log') > 80000000 then return; end if;
  if n > 2000000 or n + (select coalesce(sum(img_bytes), 0) from kiosk_input_log where machine_code = p_machine and created_at > now() - interval '1 day') > 4000000 then p_imgs := null; n := 0; end if;
  insert into kiosk_input_log (machine_code, ver, kind, input_id, data, imgs, img_bytes)
    values (p_machine, left(p_ver, 20), left(p_kind, 20), p_input, case when octet_length(p_data::text) < 200000 then p_data end, p_imgs, n);
end $fn$;

do $$ declare f text; begin
  foreach f in array array['kiosk_poll(text, text, boolean, text)', 'kiosk_result(text, bigint, text, text)', 'kiosk_report(text, text, text, bigint, jsonb, jsonb)'] loop
    execute 'revoke all on function public.' || f || ' from public'; execute 'grant execute on function public.' || f || ' to anon, authenticated, service_role';
  end loop;
end $$;
