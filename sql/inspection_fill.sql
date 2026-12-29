-- ============================================================
--  치수검사 기록(qc_shipping_inspection)의 빈칸을 서버가 채운다
--   · 생산일(production_date_from/to) · LOT(lot_no) : 새 검사(프레스)는 검사일로 저장한다
--     (공정검사는 생산하는 날 하므로 생산일 = 검사일. 다르면 inspection_review.html 에서 고친다)
--   · 검토자·승인자 : 자동으로 채우지 않는다. 본인이 검토·승인 화면에서 누를 때만 들어간다
--     검토한 뒤 측정값·판정·품번·검사일이 바뀌면 검토·승인을 지우고 reviewed_at 만 남긴다 = '다시 볼 것'
--   · 이미 있는 기록은 바꾸지 않는다 (지난 기록은 inspection_backfill.sql 로 한 번 채웠다). 채우기가 실패해도 검사 저장은 막지 않는다
--   · 상태: 2026-12-29 운영 서버에 적용함 (새로 저장하는 기록부터)
-- ============================================================
alter table public.qc_shipping_inspection
  add column if not exists reviewed_at timestamptz,
  add column if not exists approved_at timestamptz;
comment on column public.qc_shipping_inspection.reviewed_at is '검토 시각 (reviewer 가 비어 있는데 이 값이 있으면 검토 뒤 기록이 바뀐 것)';
comment on column public.qc_shipping_inspection.approved_at is '승인 시각';

create or replace function public.qc_inspection_fill() returns trigger
language plpgsql set search_path to 'public' as $$
begin
  begin
    if tg_op = 'INSERT' then
      if coalesce(new.process_type, 'press') = 'press' and new.inspection_date is not null then
        new.production_date_from := coalesce(new.production_date_from, new.inspection_date);
        new.production_date_to   := coalesce(new.production_date_to, new.production_date_from);
        new.lot_no               := coalesce(nullif(btrim(new.lot_no), ''), to_char(new.production_date_from, 'YYMMDD'));
      end if;
    else
      -- 검사일을 고치면 자동으로 넣은 생산일·LOT 도 따라간다 (사람이 다르게 적은 값은 그대로 둔다)
      if new.inspection_date is distinct from old.inspection_date
         and (old.production_date_from, old.production_date_to, old.lot_no) = (old.inspection_date, old.inspection_date, to_char(old.inspection_date, 'YYMMDD'))
         and (new.production_date_from, new.production_date_to, new.lot_no) = (old.production_date_from, old.production_date_to, old.lot_no) then
        new.production_date_from := new.inspection_date;
        new.production_date_to   := new.inspection_date;
        new.lot_no               := to_char(new.inspection_date, 'YYMMDD');
      end if;
      -- 검토한 뒤 측정값(측정 표의 트리거가 이 줄을 고친다)·판정·품번·검사일이 바뀌면 검토·승인을 비워 다시 보게 한다
      if old.reviewer is not null and new.reviewer is not distinct from old.reviewer and new.reviewed_at is not distinct from old.reviewed_at
         and new.approver is not distinct from old.approver
         and (pg_trigger_depth() > 1 or (new.part_id, new.inspection_date, new.result) is distinct from (old.part_id, old.inspection_date, old.result)) then
        new.reviewer := null; new.approver := null; new.approved_at := null;
      end if;
    end if;
  exception when others then
    raise warning 'qc_inspection_fill: %', sqlerrm;
  end;
  return new;
end $$;

drop trigger if exists qc_inspection_fill on public.qc_shipping_inspection;
create trigger qc_inspection_fill before insert or update on public.qc_shipping_inspection
  for each row execute function public.qc_inspection_fill();

notify pgrst, 'reload schema';

-- 되돌리기: drop trigger qc_inspection_fill on public.qc_shipping_inspection; drop function public.qc_inspection_fill();
--          (reviewed_at · approved_at 칸은 비어 있으면 그대로 두어도 된다)
