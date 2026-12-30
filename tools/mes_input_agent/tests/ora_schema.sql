-- ======================================================================================
--  시험용 PIMMES 대역 (오라클).  tests/test_pimmes.py 가 시험 계정에 만든다. 실제 PIMMES 가 아니다.
--   프로그램이 읽는 표·칸과, 키오스크 [투입장착] 이 부르는 프로시저가 남기는 결과만 흉내 낸다.
--   T_MODE 로 프로시저의 행동을 바꿔 가며 시험한다 (실제 프로시저의 속을 모르므로 여러 경우를 다 넣어 본다)
--   문장은 '/' 한 줄로 나눈다.
-- ======================================================================================
create table imtl_raw_material_receipt (
  receipt_no varchar2(30) not null, seq number not null, receipt_date date, item_code varchar2(30), vendor_site_id varchar2(20),
  qty number, qty_unit varchar2(5), net_weight number, total_weight number, heat_no varchar2(20),
  organization_id number default 1 not null, io_flag varchar2(1) default '1', divide_flag varchar2(1) default 'N', enter_date date, enter_by varchar2(20))
/
create table imtl_raw_material_stock_lot (
  receipt_no varchar2(30) not null, receipt_seq number not null, heat_no varchar2(20), item_code varchar2(30), vendor_site_id varchar2(20),
  qty number, qty_unit varchar2(5), unit_weight number, total_weight number, organization_id number default 1 not null,
  enter_date date, enter_by varchar2(20), last_modify_date date, last_modify_by varchar2(20), divide_flag varchar2(1) default 'N')
/
create table imtl_raw_material_stock (
  item_code varchar2(30) not null, qty number, qty_unit varchar2(5), stock_weight_kg number, stock_weight_g number,
  organization_id number default 1 not null, last_modify_date date, last_modify_by varchar2(20))
/
create table imtl_raw_material_issue (
  issue_no varchar2(30) not null, issue_date date, receipt_no varchar2(30), receipt_seq number, heat_no varchar2(20), item_code varchar2(30),
  qty number, qty_unit varchar2(5), net_weight number, total_weight number, machine_code varchar2(10), work_order_no varchar2(30),
  parent_item_code varchar2(30), organization_id number default 1 not null, enter_date date, enter_by varchar2(20),
  last_modify_date date, last_modify_by varchar2(20), divide_flag varchar2(1) default 'N', origin_net_weight number,
  io_flag varchar2(1) default '3', issue_type varchar2(1) default 'N')
/
create table imtl_raw_sf_inventory (
  put_on_date date, put_out_date date, stock_status varchar2(1), issue_no varchar2(30), issue_date date, receipt_no varchar2(30),
  receipt_seq number, heat_no varchar2(20), unit_weight number, action_weight number, use_weight number, item_code varchar2(30),
  unit_per_qty number, parent_item_code varchar2(30), work_order_no varchar2(30), work_order_date date, machine_code varchar2(10),
  shot_qty number, normal_shot number, abnormal_shot number, organization_id number default 1 not null, enter_date date,
  enter_by varchar2(20), last_modify_date date, last_modify_by varchar2(20), divide_flag varchar2(1) default 'N', origin_unit_weight number)
/
create index ix_imtl_raw_sf_inventory01 on imtl_raw_sf_inventory (organization_id, machine_code, receipt_no, receipt_seq, heat_no)
/
create table icom_machine (
  organization_id number default 1 not null, machine_code varchar2(10) not null, machine_name varchar2(100),
  attribute01 varchar2(30), attribute02 varchar2(30), attribute04 varchar2(30), attribute05 varchar2(30), set_wo varchar2(30),
  raw_mtl_lotid varchar2(30), raw_mtl_receipt_no varchar2(30), raw_mtl_receipt_seq number, raw_mtl_heat_no varchar2(30),
  raw_mtl_puton_date date, last_modify_date date, last_modify_by varchar2(20))
/
create table ipln_work_order_master (
  organization_id number not null, machine_code varchar2(10) not null, work_order_date date not null, work_order_no varchar2(30) not null, item_code varchar2(30))
/
-- 시험 조작용 : 키오스크 화면에 보이는 작업지시를 따로 정하거나(화면과 설비 표가 다른 경우) 줄을 숨긴다
create table t_screen (machine_code varchar2(10) not null, wo varchar2(30), hide varchar2(1) default 'N', twice varchar2(1) default 'N')
/
create table t_mode (k varchar2(20) not null, v varchar2(100))
/
-- 시험 조작용 : T_MODE 에 viewsleep=초 가 있으면 화면(뷰)을 읽을 때 그만큼 멈춘다 (실제 화면 뷰는 무겁다)
create or replace function t_wait return number is
  v varchar2(100); t date; n number;
begin
  select max(v) into v from t_mode where k = 'viewsleep';
  if v is not null then
    t := sysdate + to_number(v) / 86400;
    while sysdate < t loop n := 0; end loop;
  end if;
  return 1;
end;
/
create or replace view icom_app_tablet_ui as
  select m.organization_id, m.machine_code, m.machine_name, case when s.machine_code is null then m.attribute01 else s.wo end as current_wo
    from icom_machine m left join t_screen s on s.machine_code = m.machine_code
    cross join (select 1 n from dual union all select 2 from dual) d
   where nvl(s.hide, 'N') = 'N' and (d.n = 1 or nvl(s.twice, 'N') = 'Y') and (select t_wait from dual) = 1
/
create sequence seq_mat_issue start with 1 maxvalue 999 cycle nocache
/
create or replace function f_get_item_child_qpu(p_org number, p_parent varchar2, p_item varchar2) return number is
begin
  return 12.5;
end;
/
-- 불출 기록이 생기면 : 그 설비의 앞 코일을 사용완료로 바꾸고, 투입현황에 새 줄을 넣고, 설비에 걸린 코일을 바꾼다
create or replace trigger trg_imtl_raw_mtl_issue_ins before insert on imtl_raw_material_issue for each row
begin
  if :new.io_flag = '4' then return; end if;
  update imtl_raw_sf_inventory set put_out_date = sysdate, stock_status = '2', last_modify_date = sysdate, last_modify_by = :new.enter_by
   where organization_id = :new.organization_id and machine_code = :new.machine_code and put_out_date is null;
  insert into imtl_raw_sf_inventory (put_on_date, stock_status, issue_no, issue_date, receipt_no, receipt_seq, heat_no, unit_weight, action_weight, use_weight,
      item_code, unit_per_qty, parent_item_code, work_order_no, work_order_date, machine_code, shot_qty, normal_shot, abnormal_shot, organization_id,
      enter_date, enter_by, last_modify_date, last_modify_by)
    values (sysdate, '1', :new.issue_no, :new.issue_date, :new.receipt_no, :new.receipt_seq, :new.heat_no, :new.net_weight, :new.net_weight * 1000, 0,
      :new.item_code, f_get_item_child_qpu(:new.organization_id, :new.parent_item_code, :new.item_code), :new.parent_item_code, :new.work_order_no, trunc(sysdate),
      :new.machine_code, 0, 0, 0, :new.organization_id, sysdate, :new.enter_by, sysdate, :new.last_modify_by);
  update icom_machine x set x.raw_mtl_receipt_no = :new.receipt_no, x.raw_mtl_receipt_seq = :new.receipt_seq, x.raw_mtl_heat_no = :new.heat_no,
         x.raw_mtl_lotid = :new.heat_no, x.attribute04 = :new.heat_no, x.raw_mtl_puton_date = sysdate, x.attribute05 = :new.item_code,
         x.last_modify_date = sysdate, x.last_modify_by = :new.enter_by
   where x.organization_id = :new.organization_id and x.machine_code = :new.machine_code;
end;
/
-- 키오스크 [투입장착] 이 부르는 프로시저의 대역.  T_MODE :
--   commit=Y    안에서 스스로 확정한다          okword=S   성공했을 때 OK 가 아닌 다른 글자를 돌려준다
--   noop=Y      재고가 없어도 OK 라고 한다        ng=글자    무조건 NG 와 그 글자를 돌려준다
--   raise=Y     안에서 오류가 난다 (NG 와 오류 글)  sleep=초   그만큼 멈춘다 (응답 없음 시험)
--   reraise=Y   오류를 부른 쪽으로 그대로 던진다
create or replace procedure p_imtl_raw_mat_issue(p_org number, p_machine_code varchar2, p_work_order_no varchar2, p_receipt_no varchar2,
    p_receipt_seq number, p_heat_no varchar2, p_userid varchar2, p_out out varchar2, p_msg out varchar2) is
  lvs_parent varchar2(30); n number; t date;
  function mode_(p_k varchar2) return varchar2 is v varchar2(100);
  begin select max(v) into v from t_mode where k = p_k; return v; end;
begin
  if mode_('sleep') is not null then
    t := sysdate + to_number(mode_('sleep')) / 86400;
    while sysdate < t loop n := 0; end loop;
  end if;
  if mode_('raise') = 'Y' then raise_application_error(-20001, '시험용 오류'); end if;
  if mode_('ng') is not null then p_out := 'NG'; p_msg := mode_('ng'); return; end if;
  select max(item_code) into lvs_parent from ipln_work_order_master where organization_id = p_org and work_order_no = p_work_order_no;
  insert into imtl_raw_material_issue (issue_no, issue_date, receipt_no, receipt_seq, heat_no, item_code, qty, qty_unit, net_weight, total_weight,
      machine_code, work_order_no, parent_item_code, organization_id, enter_date, enter_by, last_modify_date, last_modify_by, io_flag, issue_type)
    select to_char(sysdate, 'YYMMDDHH24') || trim(to_char(seq_mat_issue.nextval, '000')), trunc(sysdate), x.receipt_no, x.receipt_seq, x.heat_no, x.item_code,
           x.qty, x.qty_unit, x.unit_weight, x.total_weight, p_machine_code, p_work_order_no, lvs_parent, p_org, sysdate, p_userid, sysdate, p_userid, '3', 'N'
      from imtl_raw_material_stock_lot x
     where x.organization_id = p_org and x.receipt_no = p_receipt_no and x.receipt_seq = p_receipt_seq and x.heat_no = p_heat_no;
  n := sql%rowcount;
  if n = 0 and nvl(mode_('noop'), 'N') <> 'Y' then
    p_out := 'NG'; p_msg := '재고에 없는 코일 ' || p_receipt_no; return;
  end if;
  delete from imtl_raw_material_stock_lot x where x.organization_id = p_org and x.receipt_no = p_receipt_no and x.receipt_seq = p_receipt_seq and x.heat_no = p_heat_no;
  if mode_('commit') = 'Y' then commit; end if;
  p_out := nvl(mode_('okword'), 'OK'); p_msg := '투입 성공';
exception when others then
  if mode_('reraise') = 'Y' then raise; end if;
  p_out := 'NG'; p_msg := sqlerrm; rollback;
end;
/
