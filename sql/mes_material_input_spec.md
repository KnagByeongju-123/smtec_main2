# PIMMES 원소재 투입 연동 사양 (동기화 프로그램 추가분)

작성 2026-11-03 · 개정 2026-12-29(투입 구조 확인, 자동 등록 제외 조건·켜는 순서 추가)
대상: 공장 PC의 동기화 프로그램 `mes_monitor.py` (소재 입고 `raw_material_receipt` 를 PIMMES 에 등록하는 프로그램) 담당

> **상태: 화면 쪽은 완료, 프로그램 쪽은 미적용.** QR 장착은 대기 목록에 쌓이지만 이 목록을 읽어 PIMMES 에 넣는 부분이 아직 없다.

## 1. 목적
현장에서 **휴대폰·키오스크로 코일 QR을 찍어 장착**하면, PIMMES 키오스크의 **[원소재 투입]**을 따로 누르지 않아도 PIMMES에 투입이 등록되게 한다.

소재 입고 연동(`raw_material_receipt`: pending → synced, `mes_receipt_no`)과 같은 구조로, 방향만 **투입**이다.

```
휴대폰/키오스크 QR 장착 ──▶ Supabase mes_material_input (status = pending)
                                        │
                     동기화 프로그램 (공장 PC, 주기 조회)
                                        │
                                        ▼
                         PIMMES 원소재 투입 등록 (키오스크 [원소재 투입]과 동일)
                                        │
                     status = synced (실패 시 error + error_msg)
```

## 2. 테이블 `public.mes_material_input` (생성 완료)
생성 SQL: `sql/mes_material_input.sql`

| 컬럼 | 예시 | 설명 |
|---|---|---|
| `id` | 1 | 자동 번호 |
| `machine_code` | `007` | **PIMMES 설비코드** (`machine_status.machine_code`) |
| `machine_name` | `01_200` | PIMMES 설비명 |
| `work_order_no` | `WO26B03P3425` | 장착 시점 작업지시 (`machine_status.current_wo`) |
| `item_code` | `1969-0030-01` | 장착 시점 품번 |
| `raw_item_code` | `SPCC_0.6X102` | 원소재 품목코드 (입고 때 PIMMES 품목코드 `mes_item_code`) |
| `heat_no` | `SB65954-1` | **코일 로트** = PIMMES 소재로트 |
| `receipt_no` | `261103000336` | **PIMMES 입고번호** (입고 동기화 때 받은 `mes_receipt_no`) |
| `net_weight` | `554` | 코일 입고 중량(kg) |
| `input_time` | `2026-11-03T14:30:00+09:00` | 장착(투입) 시각 |
| `worker` | `한영숙` | 장착자 |
| `status` | `pending` | 아래 상태표 |
| `mes_result` | | PIMMES 결과값(투입번호 등) 기록용 |
| `error_msg` | | 실패/수동 사유 |
| `synced_at` | | PIMMES 반영 시각 |
| `retry_count` | 0 | 재시도 횟수 |
| `attachment_id`, `cert_id`, `coil_seq`, `attach_machine`, `source` | | 우리 시스템 추적용 (PIMMES 등록에는 불필요) |

### 상태
| status | 의미 | 누가 바꾸나 |
|---|---|---|
| `pending` | PIMMES 반영 대기 | 화면이 저장 |
| `processing` | 처리 중 | 동기화 프로그램 |
| `synced` | PIMMES 투입 완료 | 동기화 프로그램 |
| `error` | PIMMES 등록 실패 (`error_msg`) | 동기화 프로그램 |
| `manual` | 입고번호를 못 찾았거나 자동 등록에서 제외됨(3장) → **PIMMES에서 직접 투입** | 화면 또는 동기화 프로그램 |
| `cancelled` | 잘못된 장착 또는 장착 후 5분 안에 탈착 → **투입 취소** | 화면이 저장 (동기화 프로그램은 건드리지 않음) |

## 3. 동기화 프로그램 처리 순서
1. `status = 'pending'` 을 `id` 순으로 1분마다 조회
   `GET /rest/v1/mes_material_input?status=eq.pending&order=id.asc&limit=50`
2. 한 건씩 `processing` 으로 바꾼다. `?id=eq.{id}&status=eq.pending` 조건으로 PATCH 하고 0건이면 건너뛴다 (다른 PC가 잡았거나 그 사이 취소됨)
3. 아래 **자동 등록하지 않는 경우**에 걸리면 등록하지 않고 상태만 바꾼다
4. **PIMMES 원소재 투입 등록** — 키오스크 [원소재 투입]과 같은 결과가 나와야 한다
   - 설비 `machine_code`, 입고번호 `receipt_no`, 소재로트 `heat_no`, 품목 `raw_item_code`, 투입시각 `input_time`, 작업지시 `work_order_no`
   - 이전 코일 종료와 새 코일 투입은 **한 트랜잭션**으로 처리하고, 하나라도 실패하면 모두 되돌린다
5. PIMMES 를 다시 읽어 그 설비에 걸린 코일이 `receipt_no` 와 같은지 확인
   - 같으면 `status='synced', synced_at=now(), mes_result=<투입번호>`
   - 다르거나 실패하면 `status='error', error_msg=<사유>, retry_count=retry_count+1`

### 자동 등록하지 않는 경우 (위에서부터 순서대로 확인)
| 순서 | 경우 | 처리 | 이유 |
|---|---|---|---|
| 1 | 그 설비에 같은 `receipt_no` 가 이미 걸려 있음 | `synced` (mes_result `기존 투입`) | 작업자가 키오스크에서 먼저 투입 |
| 2 | `input_time` 이 30분보다 오래됨 | `manual` | 프로그램이 꺼져 있던 동안 쌓인 것. 지난 코일이 뒤늦게 투입되는 것을 막는다 |
| 3 | 같은 설비에 더 나중에 찍은 코일이 있음 | `manual` | 이미 교체된 코일 |
| 4 | 그 코일이 PIMMES 에서 이미 종료·분할됐거나 다른 설비에 걸려 있음 | `manual` | 다 쓴 코일을 잘못 찍은 경우, 분할해서 입고번호가 바뀐 경우 |
| 5 | 설비의 작업지시가 없음 | `manual` | 투입 기록에는 작업지시가 항상 있다 |

- 로트번호(`heat_no`)만으로 같은 코일인지 판단하지 않는다. 입고마다 같은 번호를 다시 쓰는 업체가 있어 **`receipt_no` 로 비교**한다
- `processing` 으로 10분 넘게 남은 행은 다시 등록하지 말고 PIMMES 를 확인해 `synced` 또는 `manual` 로 정리한다

### 참고 코드 (Python)
`sb_get`·`sb_patch` 는 프로그램에 있는 Supabase 조회·수정 함수, `pimmes_…` 세 개는 새로 만들 함수다.
```python
MAX_AGE_MIN = 30           # 이보다 오래된 대기는 자동 등록하지 않음
ONLY_MACHINES = {"007"}    # 처음에는 1개 설비만. 전체로 넓힐 때 None
DRY_RUN = True             # 시험: PIMMES 에 넣지 않고 어떻게 처리할지 기록만

def decide(r, now):
    """등록해도 되면 None, 아니면 (상태, 사유)"""
    if pimmes_current_receipt(r["machine_code"]) == r["receipt_no"]:
        return "synced", "기존 투입"
    if (now - datetime.fromisoformat(r["input_time"])).total_seconds() > MAX_AGE_MIN * 60:
        return "manual", f"{MAX_AGE_MIN}분이 지나 자동 등록하지 않음"
    last = sb_get("mes_material_input", machine_code=f"eq.{r['machine_code']}",
                  status="neq.cancelled", order="id.desc", limit=1)
    if last and last[0]["id"] != r["id"]:
        return "manual", "같은 설비에 다음 코일이 찍힘"
    if not pimmes_coil_available(r["receipt_no"]):
        return "manual", "PIMMES 에서 이미 종료·분할됐거나 다른 설비에 걸린 코일"
    if not r["work_order_no"]:
        return "manual", "설비에 작업지시가 없음"
    return None

def sync_material_input():
    now = datetime.now(timezone.utc)
    for r in sb_get("mes_material_input", status="eq.pending", order="id.asc", limit=50):
        if ONLY_MACHINES and r["machine_code"] not in ONLY_MACHINES:
            continue
        if DRY_RUN:
            print("[시험]", r["id"], r["machine_code"], r["heat_no"], decide(r, now) or "투입 등록 대상")
            continue
        mine = {"id": f"eq.{r['id']}"}
        if not sb_patch("mes_material_input", {**mine, "status": "eq.pending"}, {"status": "processing"}):
            continue
        try:
            skip = decide(r, now)
            if skip:
                st, why = skip
                sb_patch("mes_material_input", mine,
                         {"status": st, "mes_result": why, "synced_at": now.isoformat()} if st == "synced"
                         else {"status": st, "error_msg": why})
                continue
            key = pimmes_material_input(r)          # 이전 코일 종료 + 새 코일 투입 (한 트랜잭션)
            if pimmes_current_receipt(r["machine_code"]) != r["receipt_no"]:
                raise RuntimeError(f"등록했지만 설비에 걸린 코일이 바뀌지 않음 (투입번호 {key})")
            sb_patch("mes_material_input", mine, {"status": "synced", "mes_result": str(key),
                                                  "synced_at": datetime.now(timezone.utc).isoformat()})
        except Exception as e:
            sb_patch("mes_material_input", mine, {"status": "error", "error_msg": str(e)[:500],
                                                  "retry_count": r["retry_count"] + 1})
```

## 4. 입고번호 찾는 규칙 (화면 쪽, 참고)
- 코일 라벨 QR = `material_attach.html?cert=<inspection_certs.id>&c=<코일순번>`
- 코일 로트 = `inspection_certs.lots_detail` 의 (코일순번)번째 값 (예: `SB65954-1`)
- 입고번호 = `raw_material_receipt` 에서 `heat_no = 코일 로트`, 두께·폭 일치, `status='synced'` 인 최신 행의 `mes_receipt_no`
- 2026-11-03 기준 최근 IQC OK 80건 중 77건이 모든 코일 매칭됨 (나머지는 우리 입고 화면을 거치지 않은 입고)
- 못 찾으면 `status='manual'` 로 저장 → 동기화 대상 아님

## 5. 확인 방법
- 화면: QR 장착 완료 화면(휴대폰·키오스크)에 PIMMES 로트가 장착한 코일과 다르면 `⚠️ MES는 아직 …입니다 / PIMMES에서 [원소재 투입]을 눌러 주세요` 안내가 뜬다. 투입이 반영되면 안내가 사라진다
- 조회: `select id, machine_code, heat_no, receipt_no, status, error_msg, input_time from mes_material_input order by id desc;`
- PIMMES 키오스크 화면의 **소재로트**가 `heat_no` 로 바뀌면 정상

## 6. PIMMES 투입 구조 (자료로 확인한 것, 2026-12-29)
PIMMES 가 매일 보내는 투입현황(`raw_inventory`)·소재사용(`raw_use`)으로 확인했다.

| 항목 | 확인 결과 | 근거 |
|---|---|---|
| 이전 코일 종료 | 새 코일을 투입하면 **자동으로 종료**된다 (`stock_status` 1→2, `put_out_date` 기록) | 10월 이후 이어진 투입 882번 중 881번이 같은 시각대 |
| 동시에 걸리는 코일 | 한 설비에 1개 | 지금 걸린 23대 모두 1개 |
| 투입번호 | 투입마다 새 번호 1개. 연월일시 8자리 + 일련번호 3자리 | 투입 기록 4,392건에 겹친 번호 없음 |
| 작업지시 | 항상 값이 있다 → 필수로 본다 | 4,392건 모두 |
| 사용 기록 | 투입할 때가 아니라 **첫 타발 때** 생긴다. 투입 후 첫 타발까지 보통 8분 | 타발 0인 사용 기록 없음 |
| QR 연동 대상 | 10월 이후 라벨이 있는 코일 투입 706건 중 649건(약 92%)이 입고번호까지 일치 | 나머지는 분할 코일, 송원테크(코일 번호가 모두 같음) |

라벨이 없는 코일(PIMMES 에서 직접 입고 처리)은 QR 로 찍을 수 없으므로 지금처럼 키오스크에서 투입한다.

## 7. 켜는 순서
1. **투입 때 바뀌는 표 확인**: 키오스크에서 코일 1개를 투입하기 직전과 직후에 투입 관련 표를 읽어 비교한다 (읽기만)
2. **시험**: `DRY_RUN = True` 로 하루 돌려, 등록 대상으로 판단한 코일이 실제 PIMMES 투입과 같은지 본다
3. **1개 설비**: `ONLY_MACHINES` 의 설비에서 코일 1개로 확인한다 (소재로트, 이전 코일 종료, 재고 차감, 첫 타발 후 사용량)
4. **화면 안내 문구 변경**: 지금은 완료 화면이 `PIMMES에서 [원소재 투입]을 눌러 주세요` 라고 안내한다. 자동 등록을 켠 설비에서 그대로 두면 두 번 투입될 수 있으므로 함께 바꾼다
5. **전체 설비**로 넓힌다

자동 등록을 켜면 QR 을 잘못 찍은 것도 PIMMES 에 바로 들어간다. 등록된 뒤에는 화면의 [장착 취소]로 PIMMES 가 되돌아가지 않으므로 키오스크 [원소재 투입]에서 바로잡는다.

## 8. 남은 확인 (동기화 프로그램 담당)
1. 투입 등록 방법: 표에 직접 넣는지, PIMMES 프로시저가 있는지 (7장 1번으로 확인). 직접 넣는다면 PIMMES 업체에 문제가 없는지 먼저 확인
2. 투입번호 일련번호를 어디서 받는지
3. 투입 때 재고·출고 표도 함께 바뀌는지
