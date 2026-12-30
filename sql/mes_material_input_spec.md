# PIMMES 원소재 투입 연동 사양 (동기화 프로그램 추가분)

작성 2026-11-03 · 개정 2026-12-29(투입 구조 확인, 자동 등록 제외 조건·켜는 순서, MES가 멈췄을 때 처리, 켜고 끄는 설정 추가)
대상: 공장 PC의 동기화 프로그램 `mes_monitor.py` (소재 입고 `raw_material_receipt` 를 PIMMES 에 등록하는 프로그램) 담당

> **2026-12-30 방식 결정: 키오스크 PC 에는 프로그램을 설치하지 않는다. 동기화 프로그램이 있는 사무실 PC 한 대가 모든 호기를 처리한다 = 이 문서의 3장·7장·8장.**
> 작업자는 QR 만 찍는다. 키오스크마다 설치하는 도우미(`sql/kiosk_input_spec.md`, `tools/키오스크자동투입.bat`)는 만들어 가짜 화면으로 시험까지 했지만 **설치하지 않았다.** 대안으로 남겨 둔다. 두 방식을 함께 켜면 안 된다.
> **남은 일**: 그 PC 에서 `tools/MES연동확인.bat` 실행(읽기 전용) → PIMMES 가 [투입장착] 때 남기는 기록 확인 → 프로그램 작성 → 연습(`dry`) → 1호기부터 켜기.
> - 그 PC 찾기: 그 PC 의 브라우저에서 `localhost:5100/api/health` 가 열린다 (동기화 프로그램의 주소. [소재입고 오류 관리]의 [전체 동기화 실행]도 그 PC 에서만 된다)
> - 그 PC 가 꺼져 있는 동안에는 투입이 밀린다. 저녁·야간 작업까지 자동으로 하려면 켜 두는 시간을 정해야 한다
> - 완료 화면은 **프로그램이 살아 있을 때만** 자동으로 안내해야 한다. 지금 `material_qr.js` 는 키오스크 도우미의 신호(`kiosk_helper.active`)를 보므로, 프로그램을 만들 때 그 신호를 사무실 PC 프로그램의 것으로 바꾼다

## 1. 목적
현장에서 **휴대폰·키오스크로 코일 QR을 찍어 장착**하면, PIMMES 키오스크의 **[원소재 투입] → [투입장착]**을 따로 누르지 않아도 PIMMES에 투입이 등록되게 한다.
**PIMMES 키오스크가 멈춰(퍼짐) 버튼을 누를 수 없을 때도 QR 한 번으로 끝나야 한다.**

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
| `work_order_no` | `WO26B03P3425` | 장착 시점 작업지시 (`machine_status.current_wo`, 참고용. 등록 때는 PIMMES 에서 다시 읽음) |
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
| `processing` | 처리 중 (꺼졌다 켜지면 다시 판단) | 동기화 프로그램 |
| `synced` | PIMMES 투입 완료 | 동기화 프로그램 |
| `error` | PIMMES 등록 실패 (`error_msg`) | 동기화 프로그램 |
| `manual` | 입고번호를 못 찾음 → **PIMMES에서 직접 투입**. 또는 이미 교체된 코일 등 자동 등록에서 제외됨(3장) | 화면 또는 동기화 프로그램 |
| `cancelled` | 잘못된 장착 또는 장착 후 5분 안에 탈착 → **투입 취소** | 화면이 저장 (동기화 프로그램은 건드리지 않음) |

### 켜고 끄는 설정 (화면과 프로그램이 같은 값을 본다)
`kv_store` 의 `mes_input_link_v1`. 줄이 없거나 읽지 못하면 꺼진 것으로 본다.

| 값 | 프로그램 | 완료 화면 |
|---|---|---|
| 없음, `{"mode":"off"}` | 아무것도 하지 않음 | 지금처럼 `[원소재 투입]을 눌러 주세요` |
| `{"mode":"dry","machines":["007"]}` | 넣지 않고 어떻게 처리할지 기록만 | 위와 같음 |
| `{"mode":"on","machines":["007"]}` | 적힌 설비만 PIMMES 에 넣음 | 그 설비에서 `MES에 자동으로 투입하는 중` → `MES 투입 완료`. 자동으로 안 되면(`manual`·`error`) 지금 안내와 사유 |
| `{"mode":"on"}` | 모든 설비 | 모든 설비 |

## 3. 동기화 프로그램 처리 순서
한 대의 PC에서만 실행한다. **5초마다** 아래를 되풀이한다 (완료 화면을 보고 있는 동안 결과가 나와야 한다).

1. `status` 가 `pending`·`processing` 인 행을 `id` 순으로 조회
   `GET /rest/v1/mes_material_input?status=in.(pending,processing)&order=id.asc&limit=50`
   (`processing` 은 처리하다 프로그램이 꺼진 행이다. 처음부터 다시 판단하므로 두 번 등록되지 않는다)
2. 아래 **자동 등록하지 않는 경우**를 확인한다. PIMMES 가 응답하지 않으면 아무것도 바꾸지 않고 다음 번에 다시 한다
3. 한 건씩 `processing` 으로 바꾼다. `?id=eq.{id}&status=eq.{읽은 상태}` 조건으로 PATCH 하고 0건이면 건너뛴다 (그 사이 취소됨)
4. **PIMMES 원소재 투입 등록** — 키오스크 [원소재 투입]과 같은 결과가 나와야 한다
   - 행에서는 설비 `machine_code`, 입고번호 `receipt_no`, 투입시각 `input_time` 만 쓴다
   - 로트·품목·중량은 그 입고번호로, 작업지시·소요량은 그 설비로 **등록할 때 PIMMES 에서 다시 읽는다** (대기 목록의 값은 참고용이고, 멈춘 동안 작업이 바뀌었을 수 있다). 다시 읽은 로트가 `heat_no` 와 다르면 넣지 않고 `error`
   - 키오스크가 읽는 설비 상태(지금 로트·중량)도 같은 트랜잭션에서 맞춘다
   - 이전 코일 종료와 새 코일 투입은 **한 트랜잭션**으로 처리하고, 하나라도 실패하면 모두 되돌린다
5. PIMMES 를 다시 읽어 그 설비에 걸린 코일이 `receipt_no` 와 같은지 확인
   - 같으면 `status='synced', synced_at=now(), mes_result=<투입번호>`
   - 등록이 실패하면 `retry_count+1` 하고 `pending` 으로 돌려 다시 한다. 3번째 실패면 `status='error', error_msg=<사유>`
   - 등록은 됐는데 걸린 코일이 다르면 다시 하지 않고 바로 `error` (두 번 투입 방지)

### MES 가 멈췄을 때 (퍼짐)
| 멈춘 곳 | QR 장착 | PIMMES 투입 |
|---|---|---|
| 현장 PIMMES 키오스크만 | 그대로 된다 | 동기화 프로그램이 바로 넣는다 |
| PIMMES 서버, 또는 동기화 프로그램이 있는 PC | 그대로 된다 | 대기로 두었다가 **살아나면 넣는다**. 작업자가 다시 찍거나 누를 것이 없다 |

멈춘 동안 코일을 여러 번 바꿨으면 **지금 걸려 있는 마지막 코일만** 넣는다. 앞의 코일은 우리 장착 기록(`material_attachment`)에만 남는다.

### 자동 등록하지 않는 경우 (위에서부터 순서대로 확인)
| 순서 | 경우 | 처리 | 이유 |
|---|---|---|---|
| 1 | 그 설비에 같은 `receipt_no` 가 이미 걸려 있음 | `synced` (mes_result `기존 투입`) | 작업자가 키오스크에서 먼저 투입 |
| 2 | 같은 설비에 더 나중에 찍은 코일이 있음 | `manual` | 이미 교체된 코일 |
| 3 | 우리 장착 기록이 더 이상 장착중(`attached`)이 아님 | `manual` | 이미 탈착했거나 다 쓴 코일 |
| 4 | 찍은 시각(`input_time`) 뒤에 PIMMES 에서 그 설비에 다른 코일을 투입함 | `manual` | 키오스크에서 나중에 투입한 것이 맞다. 지난 코일이 뒤늦게 투입되는 것을 막는다 |
| 5 | 찍은 지 72시간이 넘음 | `manual` | 주말 동안 멈춘 것까지만 이어서 처리 |
| 6 | 그 코일이 PIMMES 에서 이미 종료·분할됐거나 다른 설비에 걸려 있음 | `manual` | 다 쓴 코일을 잘못 찍은 경우, 분할해서 입고번호가 바뀐 경우 |
| 7 | PIMMES 에 그 설비의 작업지시가 없음 | `pending` 그대로 | 투입 기록에는 작업지시가 항상 있다. 작업지시가 잡히면 그때 넣는다 |

- 로트번호(`heat_no`)만으로 같은 코일인지 판단하지 않는다. 입고마다 같은 번호를 다시 쓰는 업체가 있어 **`receipt_no` 로 비교**한다
- 4번은 PIMMES 서버 시계(`SYSDATE`)와 실제 시각의 차이를 보정해서 비교한다

### 참고 코드 (Python)
`sb_get`·`sb_patch` 는 프로그램에 있는 Supabase 조회·수정 함수, `pimmes_…` 다섯 개는 새로 만들 함수다. PIMMES 에 접속되지 않으면 예외를 낸다.
```python
MAX_AGE_H = 72             # 멈췄다 살아난 뒤 이어서 넣어 주는 한도 (주말 포함)
MAX_RETRY = 3

def link():
    """켜고 끄는 설정 → (mode, 설비 목록 또는 None). 못 읽으면 꺼진 것으로 본다"""
    try:
        v = (sb_get("kv_store", key="eq.mes_input_link_v1") or [{}])[0].get("value") or {}
        return v.get("mode"), v.get("machines")
    except Exception:
        return None, None

def decide(r, now):
    """등록해도 되면 None, 아니면 (상태, 사유). 'pending' 은 다음 번에 다시 확인"""
    mc, at = r["machine_code"], datetime.fromisoformat(r["input_time"])
    if pimmes_current_receipt(mc) == r["receipt_no"]:
        return "synced", "기존 투입"
    last = sb_get("mes_material_input", machine_code=f"eq.{mc}", status="neq.cancelled", order="id.desc", limit=1)
    if last and last[0]["id"] != r["id"]:
        return "manual", "같은 설비에 다음 코일이 찍힘"
    if not sb_get("material_attachment", id=f"eq.{r['attachment_id']}", status="eq.attached", limit=1):
        return "manual", "우리 기록에서 이미 탈착된 코일"
    on = pimmes_last_input_time(mc)
    if on and on > at:
        return "manual", "찍은 뒤에 PIMMES 에서 다른 코일을 투입함"
    if (now - at).total_seconds() > MAX_AGE_H * 3600:
        return "manual", f"{MAX_AGE_H}시간이 지나 자동 등록하지 않음"
    if not pimmes_coil_available(r["receipt_no"]):
        return "manual", "PIMMES 에서 이미 종료·분할됐거나 다른 설비에 걸린 코일"
    if not pimmes_current_wo(mc):
        return "pending", "작업지시를 기다리는 중"
    return None

def sync_material_input():
    mode, machines = link()
    if mode not in ("dry", "on"):
        return
    now = datetime.now(timezone.utc)
    for r in sb_get("mes_material_input", status="in.(pending,processing)", order="id.asc", limit=50):
        if isinstance(machines, list) and r["machine_code"] not in machines:
            continue
        try:
            skip = decide(r, now)
        except Exception as e:                      # PIMMES 가 멈춤 → 대기로 두고 살아나면 넣는다
            print("[대기] PIMMES 응답 없음:", e)
            return
        if mode == "dry":                           # 시험: PIMMES 에 넣지 않고 기록만
            print("[시험]", r["id"], r["machine_code"], r["heat_no"], skip or "투입 등록 대상")
            continue
        if skip and skip[0] == "pending":
            continue
        mine = {"id": f"eq.{r['id']}"}
        if not sb_patch("mes_material_input", {**mine, "status": f"eq.{r['status']}"}, {"status": "processing"}):
            continue                                # 그 사이 취소됨
        if skip:
            st, why = skip
            sb_patch("mes_material_input", mine,
                     {"status": st, "mes_result": why, "synced_at": now.isoformat()} if st == "synced"
                     else {"status": st, "error_msg": why})
            continue
        try:
            key = pimmes_material_input(r)          # 이전 코일 종료 + 새 코일 투입 (한 트랜잭션)
        except Exception as e:                      # 모두 되돌려진 상태
            n = r["retry_count"] + 1
            sb_patch("mes_material_input", mine, {"status": "error" if n >= MAX_RETRY else "pending",
                                                  "error_msg": str(e)[:500], "retry_count": n})
            continue
        if pimmes_current_receipt(r["machine_code"]) == r["receipt_no"]:
            sb_patch("mes_material_input", mine, {"status": "synced", "mes_result": str(key), "error_msg": None,
                                                  "synced_at": datetime.now(timezone.utc).isoformat()})
        else:
            sb_patch("mes_material_input", mine, {"status": "error",
                                                  "error_msg": f"등록했지만 설비에 걸린 코일이 바뀌지 않음 (투입번호 {key})"})
```

## 4. 입고번호 찾는 규칙 (화면 쪽, 참고)
- 코일 라벨 QR = `material_attach.html?cert=<inspection_certs.id>&c=<코일순번>`
- 코일 로트 = `inspection_certs.lots_detail` 의 (코일순번)번째 값 (예: `SB65954-1`)
- 입고번호 = `raw_material_receipt` 에서 `heat_no = 코일 로트`, 두께·폭 일치, `status='synced'` 인 최신 행의 `mes_receipt_no`
- 2026-11-03 기준 최근 IQC OK 80건 중 77건이 모든 코일 매칭됨 (나머지는 우리 입고 화면을 거치지 않은 입고)
- 못 찾으면 `status='manual'` 로 저장 → 동기화 대상 아님

## 5. 확인 방법
- 화면: QR 장착 완료 화면(휴대폰·키오스크)에 PIMMES 로트가 장착한 코일과 다르면 `⚠️ MES는 아직 …입니다 / PIMMES에서 [원소재 투입]을 눌러 주세요` 안내가 뜬다. 투입이 반영되면 안내가 사라진다. 자동 등록을 켠 설비에서는 `MES에 자동으로 투입하는 중` → `MES 투입 완료` 로 바뀐다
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
| 재고 목록 | 입고 기록의 입출 구분이 1이고 투입 기록이 없는 코일. **투입해도 입고 기록의 구분은 바뀌지 않는다** | 투입 기록이 있는 4,209개는 모두 구분 1, 구분 2·9인 159개는 투입 기록이 없음 |
| [투입장착] 창의 값 | 8가지 모두 QR 대기 목록이나 서버 자료에 있다: 품목코드, 소재로트, 항번(`raw_material_receipt.mes_seq`), 입고번호, 중량, 소요량(`machine_status.unit_per_qty`), 라인코드(`machine_code`), 작업지시번호 | 2026-12-29 01호기 화면과 대조 |
| 사용 기록 | 투입할 때가 아니라 **첫 타발 때** 생긴다. 투입 후 첫 타발까지 보통 8분 | 타발 0인 사용 기록 없음 |
| QR 연동 대상 | 10월 이후 라벨이 있는 코일 투입 706건 중 649건(약 92%)이 입고번호까지 일치 | 나머지는 분할 코일, 송원테크(코일 번호가 모두 같음) |

라벨이 없는 코일(PIMMES 에서 직접 입고 처리)은 QR 로 찍을 수 없으므로 지금처럼 키오스크에서 투입한다.

## 7. 켜는 순서
1. **투입 때 바뀌는 표 확인**: `tools/MES연동확인.bat` 을 동기화 프로그램이 있는 PC에서 실행해 투입 표와 키오스크 상태 표의 구조·프로시저·최근 투입 흔적을 모은다 (읽기만, 비밀번호는 지워짐)
2. **시험**: `mode` 를 `dry` 로 하루 돌려, 등록 대상으로 판단한 코일이 실제 PIMMES 투입과 같은지 본다
3. **1개 설비**: `on` 과 설비 1개로 코일 1개를 확인한다 (소재로트, 이전 코일 종료, 재고 차감, 첫 타발 후 사용량). 완료 화면의 안내는 이 설정을 따라 저절로 바뀐다
4. **전체 설비**로 넓힌다 (`machines` 를 뺀다). 문제가 생기면 `off` 로 바꾸면 바로 지금 방식으로 돌아간다

자동 등록을 켜면 QR 을 잘못 찍은 것도 PIMMES 에 바로 들어간다. 등록된 뒤에는 화면의 [장착 취소]나 '잘못된 장착' 탈착으로 PIMMES 가 되돌아가지 않는다. 이때 화면이 `MES도 바꿔 주세요` 라고 알려 주므로 키오스크 [원소재 투입]에서 바로잡는다.

## 8. 남은 확인 (동기화 프로그램 담당)
1. 투입 등록 방법: 표에 직접 넣는지, PIMMES 프로시저가 있는지 (7장 1번 결과로 확인). 직접 넣는다면 PIMMES 업체에 문제가 없는지 먼저 확인
2. 투입번호 일련번호를 어디서 받는지
3. 투입 때 재고·출고 표도 함께 바뀌는지
