# PIMMES 쪽(pimmes.py) 시험 : 진짜 오라클에 시험용 대역(ora_schema.sql)을 만들어 놓고 돌린다.
#   MIA_ORA_DSN=주소:포트/서비스  MIA_ORA_USER=시험계정  MIA_ORA_PW=비밀번호  python3 test_pimmes.py [시나리오…]
#   (선택) MIA_ORA_LIB=오라클 클라이언트 폴더 → 클라이언트 방식(thick)   MIA_ORA_ADMIN=관리자계정/비밀번호 → 접속 끊기 시험
#          MIA_ORA_EXTRA=대역 위에 덧씌울 정의 파일 (트리거 하나처럼 한 파일에 문장 하나)
#   ※ 시험 계정의 표를 모두 지우고 다시 만든다. 실제 PIMMES 계정으로 돌리면 안 된다 (표에 T_MODE 가 없으면 만들기 전에 멈춘다)
import os, re, sys, time
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, os.path.dirname(HERE))
DSN, USER, PW = (os.environ.get('MIA_ORA_' + k) for k in ('DSN', 'USER', 'PW'))
if not (DSN and USER and PW):
    print('건너뜀: 오라클 시험 DB 가 정해지지 않음 (MIA_ORA_DSN · MIA_ORA_USER · MIA_ORA_PW)'); sys.exit(0)
import oracledb
if os.environ.get('MIA_ORA_LIB'): oracledb.init_oracle_client(lib_dir=os.environ['MIA_ORA_LIB'])
import core; from core import Down, Unknown, Refuse; import pimmes; from pimmes import Pimmes

def conn(): return oracledb.connect(user=USER, password=PW, dsn=DSN)
A = conn(); A.autocommit = True                     # 시험 준비·확인용 (프로그램과 다른 접속)
def x(sql, **b):
    with A.cursor() as c:
        c.execute(sql, b)
        return c.fetchall() if c.description else None
def one(sql, **b): r = x(sql, **b); return r[0][0] if r else None

def build():
    have = {r[0] for r in x("select table_name from user_tables")}
    assert not have or 'T_MODE' in have, '이 계정에는 시험용이 아닌 표가 있습니다. 시험 전용 계정으로 돌리세요'
    for kind, name in x("select object_type, object_name from user_objects where object_type in ('TABLE','VIEW','SEQUENCE','PROCEDURE','FUNCTION')"):
        try: x('drop %s "%s"%s' % (kind.lower(), name, ' cascade constraints purge' if kind == 'TABLE' else ''))
        except oracledb.Error: pass
    for st in open(HERE + '/ora_schema.sql', encoding='utf-8').read().split('\n/\n'):
        st = '\n'.join(l for l in st.split('\n') if not l.startswith('--')).strip().rstrip('/').strip()
        if st: x(st)
    for f in filter(None, os.environ.get('MIA_ORA_EXTRA', '').split(os.pathsep)):      # (선택) 시험 대역 위에 덧씌울 정의 파일들
        x(open(f, encoding='utf-8').read().strip().rstrip('/').strip())
    bad = x("select name, line, text from user_errors")
    assert not bad, bad

TABLES = ('imtl_raw_material_receipt', 'imtl_raw_material_stock_lot', 'imtl_raw_material_stock', 'imtl_raw_material_issue', 'imtl_raw_sf_inventory',
          'icom_machine', 'ipln_work_order_master', 't_screen', 't_mode')
def reset():
    for t in TABLES: x('truncate table ' + t)
    for mc, wo in (('025', 'WO26C30P9001'), ('007', 'WO26C30P9002'), ('009', '*')):
        x("insert into icom_machine (machine_code, machine_name, attribute01, attribute02, set_wo) values (:m, :n, :w, 'P-1', :w)", m=mc, n=mc + '호', w=wo)
    for mc, wo in (('025', 'WO26C30P9001'), ('007', 'WO26C30P9002')):
        x("insert into ipln_work_order_master values (1, :m, trunc(sysdate), :w, 'P-' || :m)", m=mc, w=wo)
def coil(no, heat, kg=1154, seq=1, stock=True, item='SPCC_1.0X100'):
    if not one("select count(*) from imtl_raw_material_receipt where receipt_no = :n and seq = :s", n=no, s=seq):
        x("insert into imtl_raw_material_receipt (receipt_no, seq, receipt_date, item_code, net_weight, heat_no, io_flag) values (:n, :s, trunc(sysdate), :i, :k, :h, '1')", n=no, s=seq, i=item, k=kg, h=heat)
    if stock:
        x("insert into imtl_raw_material_stock_lot (receipt_no, receipt_seq, heat_no, item_code, unit_weight, enter_date) values (:n, :s, :h, :i, :k, sysdate)", n=no, s=seq, h=heat, i=item, k=kg)
def kiosk(mc, no, heat, by='1', seq=1, ago=0):
    """작업자가 키오스크에서 [투입장착] 을 누른 것 (다른 접속에서 같은 프로시저)"""
    with A.cursor() as c:
        o, m = c.var(str), c.var(str)
        c.execute("begin p_imtl_raw_mat_issue(1, :mc, :wo, :n, :s, :h, :u, p_out => :o, p_msg => :m); end;", mc=mc, wo=one("select attribute01 from icom_machine where machine_code = :m", m=mc), n=no, s=seq, h=heat, u=by, o=o, m=m)
        assert o.getvalue() == 'OK', m.getvalue()
    if ago: x("update imtl_raw_sf_inventory set put_on_date = put_on_date - :a / 86400 where receipt_no = :n", a=ago, n=no)
def mode(**kw):
    x('truncate table t_mode')
    for k, v in kw.items(): x("insert into t_mode values (:k, :v)", k=k, v=str(v))
def inv(mc=None): return x("select machine_code, receipt_no, stock_status, case when put_out_date is null then 'on' else 'off' end, enter_by, issue_no from imtl_raw_sf_inventory" + (" where machine_code = :m" if mc else '') + " order by put_on_date, issue_no", **({'m': mc} if mc else {}))
def lots(): return [r[0] for r in x("select receipt_no from imtl_raw_material_stock_lot order by 1")]
def issues(): return one("select count(*) from imtl_raw_material_issue")
def snap(): return (inv(), lots(), issues(), x("select machine_code, raw_mtl_receipt_no from icom_machine order by 1"))
def mk(**kw): return Pimmes(conn, **kw)

R = []; ok = lambda n, c, d='': R.append((n, bool(c), d))
T = {}
def sc(f): T[f.__name__] = f; return f
def raises(exc, f, *a):
    try: f(*a)
    except exc as e: return e
    except Exception as e: return ('다른 오류', type(e).__name__, str(e)[:200])
    return None

@sc
def structure():
    reset(); p = mk(); ok('처음 접속하면 구조를 확인하고 준비됨', p.alive() is True and p.bad is None, (p.bad, p.facts))
    ok('프로시저 인자 9개를 읽음', len(p.facts.get('args', [])) == 9 and p.facts['args'][0].startswith('P_ORG:NUMBER:IN') and p.facts['args'][8] == 'P_MSG:VARCHAR2:OUT', p.facts.get('args'))
    ok('빠진 칸 없음 · 이름도 예상대로', p.facts.get('missing') == [] and p.facts.get('odd') == [], p.facts)
    ok('확인 내용에 접속 정보가 없음', USER.lower() not in str(p.facts).lower() and PW not in str(p.facts) and DSN.split('/')[0] not in str(p.facts), p.facts)
    c0 = p.clock(); c1 = one("select (sysdate - date '1970-01-01') * 86400 from dual"); ok('시계를 초로 읽음', abs(c0 - float(c1)) < 5 and c0 > 1.7e9, (c0, c1))

@sc
def read_coil():
    reset(); p = mk(); coil('261230000901', 'T26A0001-01-001B'); c = p.coil('261230000901', 'T26A0001-01-001B')
    ok('재고에 있는 코일', c and c['ok'] and c['seq'] == 1 and c['heat_no'] == 'T26A0001-01-001B' and c['kg'] == 1154, c)
    ok('없는 입고번호 → 없음', p.coil('999999999999', 'X') is None)
    coil('261223000900', 'H-900', stock=False); c = p.coil('261223000900', 'H-900'); ok('입고는 있는데 재고에 없음 → 넣을 수 없음', c and not c['ok'] and '재고에 없는' in c['why'], c)
    coil('26122811111', 'HA', seq=1); coil('26122811111', 'HB', seq=2); c = p.coil('26122811111', 'hb '); ok('같은 번호에 로트가 둘이면 찍은 로트의 줄(항번 2)', c and c['ok'] and c['seq'] == 2 and c['heat_no'] == 'HB', c)
    c = p.coil('26122811111', 'HZ'); ok('맞는 로트가 없으면 로트가 다르다고 알 수 있게 첫 줄을 돌려줌', c and c['heat_no'] == 'HA', c)
    coil('26122822222', 'HC', seq=1); coil('26122822222', 'HC', seq=2); c = p.coil('26122822222', 'HC'); ok('같은 로트가 두 줄이면 넣지 않음', c and not c['ok'] and '여러 줄' in c['why'], c)
    ok("따옴표가 든 값도 그냥 '없음'", p.coil("x' or '1'='1", "a'b") is None)

@sc
def read_machine():
    reset(); p = mk(); ok('작업지시 읽기', p.work_order('025') == 'WO26C30P9001'); ok("작업지시가 '*' 이면 없음", p.work_order('009') is None); ok('없는 설비 → 없음', p.work_order('999') is None)
    ok('빈 설비 : 걸린 코일 없음', p.current('025') is None and p.last_input('025') is None)
    coil('A1', 'HA1'); coil('A2', 'HA2'); kiosk('025', 'A1', 'HA1', ago=600); kiosk('025', 'A2', 'HA2', by='ADMIN', ago=60)
    c, l = p.current('025'), p.last_input('025'); ok('걸린 코일 = 가장 최근 투입', c['receipt_no'] == 'A2' and l['receipt_no'] == 'A2' and c['by'] == 'ADMIN' and re.fullmatch(r'\d{11}', c['key']), c)
    ok('투입 시각이 PIMMES 시계 기준 초', 50 < p.clock() - c['on'] < 75, p.clock() - c['on'])
    x("update imtl_raw_sf_inventory set stock_status = '2', put_out_date = sysdate where receipt_no = 'A2'"); ok('해제된 뒤 : 걸린 코일 없음, 최근 투입은 그대로', p.current('025') is None and p.last_input('025')['receipt_no'] == 'A2')
    ok('다른 설비와 섞이지 않음', p.current('007') is None and p.last_input('007') is None)

@sc
def put_basic():
    reset(); p = mk(); coil('A1', 'HA1'); coil('261230000901', 'T26A0001-01-001B'); kiosk('025', 'A1', 'HA1', by='1', ago=3600)
    k = p.put('025', '261230000901', ' t26a0001-01-001b')
    ok('투입번호(시각 8자리 + 일련 3자리)를 돌려줌', re.fullmatch(time.strftime('%y%m%d') + r'\d{5}', str(k)), k)
    v = inv('025'); ok('앞 코일은 사용완료, 새 코일이 걸림', [(r[1], r[2], r[3]) for r in v] == [('A1', '2', 'off'), ('261230000901', '1', 'on')], v)
    ok('등록자는 그 설비의 키오스크가 쓰던 값', v[1][4] == '1' and v[1][5] == k, v)
    ok('재고에서 빠짐', lots() == []); ok('설비에 걸린 코일이 바뀜', one("select raw_mtl_receipt_no || '|' || attribute04 from icom_machine where machine_code = '025'") == '261230000901|T26A0001-01-001B')
    r = x("select machine_code, work_order_no, receipt_seq, heat_no, net_weight, parent_item_code, enter_by, io_flag from imtl_raw_material_issue where receipt_no = '261230000901'")
    ok('불출 기록 : 설비 · 작업지시 · 항번 · MES 의 로트 글자 · 중량', r == [('025', 'WO26C30P9001', 1, 'T26A0001-01-001B', 1154, 'P-025', '1', '3')], r)
    ok('투입현황에 작업지시가 남음', p.current('025')['wo'] == 'WO26C30P9001', p.current('025'))
    B = conn(); ok('확정되어 다른 접속에서도 보임', B.cursor().execute("select count(*) from imtl_raw_sf_inventory where receipt_no = '261230000901' and stock_status = '1'").fetchone()[0] == 1); B.close()
    ok('걸린 코일 읽기와 일치', p.current('025')['key'] == k and p.current('025')['receipt_no'] == '261230000901')
    reset(); p = mk(); coil('B1', 'HB1'); k = p.put('007', 'B1', 'HB1'); v = inv('007'); ok("앞 투입이 없는 설비 : 등록자 'ADMIN'", k and v and v[0][4] == 'ADMIN', v)
    reset(); p = mk(); coil('D1', 'HD', seq=1, stock=False); coil('D1', 'HD', seq=2, kg=600); k = p.put('025', 'D1', 'HD')
    r = x("select receipt_seq, net_weight from imtl_raw_material_issue where receipt_no = 'D1'"); ok('분할되어 항번 2 로 남은 코일 → 항번 2 로 넘김', k and r == [(2, 600)] and p.current('025')['seq'] == 2 and lots() == [], r)

@sc
def put_again():
    reset(); p = mk(); coil('A1', 'HA1'); kiosk('025', 'A1', 'HA1'); s = snap(); k = p.put('025', 'A1', 'HA1')
    ok('이미 걸려 있으면 그 투입번호만 돌려주고 아무것도 안 함', k == s[0][0][5] and snap() == s, (k, s))
    coil('A2', 'HA2'); k1 = p.put('025', 'A2', 'HA2'); s = snap(); k2 = p.put('025', 'A2', 'HA2'); ok('두 번 불러도 한 번만 들어감', k1 == k2 and snap() == s and issues() == 2, (k1, k2))

@sc
def put_refuse():
    for n, pre, args, word in (
            ('없는 입고번호', None, ('025', 'NOPE', 'H'), '입고번호가 없음'),
            ('재고에 없는 코일', lambda: coil('U1', 'HU', stock=False), ('025', 'U1', 'HU'), '재고에 없는'),
            ('로트가 다름', lambda: coil('L1', 'HL'), ('025', 'L1', 'OTHER'), '로트가'),
            ('작업지시 없음', lambda: coil('W1', 'HW'), ('009', 'W1', 'HW'), '작업지시가 없음'),
            ('키오스크 화면의 작업지시가 다름', lambda: (coil('S1', 'HS'), x("insert into t_screen (machine_code, wo) values ('025', 'WO-OTHER')")), ('025', 'S1', 'HS'), '확인되지 않음'),
            ('키오스크 화면에 작업지시가 비어 있음', lambda: (coil('S1', 'HS'), x("insert into t_screen (machine_code, wo) values ('025', null)")), ('025', 'S1', 'HS'), '확인되지 않음'),
            ('키오스크 화면에 그 설비가 없음', lambda: (coil('S1', 'HS'), x("insert into t_screen (machine_code, wo, hide) values ('025', 'WO26C30P9001', 'Y')")), ('025', 'S1', 'HS'), '확인되지 않음'),
            ('키오스크 화면에 그 설비가 두 줄', lambda: (coil('S1', 'HS'), x("insert into t_screen (machine_code, wo, twice) values ('025', 'WO26C30P9001', 'Y')")), ('025', 'S1', 'HS'), '확인되지 않음')):
        reset(); p = mk(); coil('A1', 'HA1'); kiosk('025', 'A1', 'HA1'); pre and pre(); s = snap(); e = raises(Refuse, p.put, *args)
        ok(n + ' → 거절, 아무것도 안 바뀜', isinstance(e, Refuse) and word in str(e) and snap() == s, e)
    reset(); p = mk(); coil('S1', 'HS'); x("insert into t_screen (machine_code, wo) values ('025', 'WO26C30P9001')"); ok('화면의 작업지시가 같으면 넣음', p.put('025', 'S1', 'HS'))

@sc
def proc_variants():
    def go(**m):
        reset(); p = mk(); coil('A1', 'HA1'); kiosk('025', 'A1', 'HA1'); coil('N1', 'HN'); mode(**m); return p, snap()
    p, s = go(commit='Y'); k = p.put('025', 'N1', 'HN'); ok('프로시저가 스스로 확정해도 같음', k and p.current('025')['receipt_no'] == 'N1' and issues() == 2, k)
    p, s = go(okword='S'); e = raises(Refuse, p.put, '025', 'N1', 'HN'); ok("OK 가 아닌 답 → 되돌리고 직접 투입으로 (아무것도 안 바뀜)", isinstance(e, Refuse) and '받지 않음' in str(e) and snap() == s, e)
    p, s = go(okword='S', commit='Y'); k = p.put('025', 'N1', 'HN'); ok('답은 달라도 실제로 들어갔으면 완료로 본다', k and p.current('025')['receipt_no'] == 'N1', k)
    p, s = go(ng='재고 수량 확인이 필요합니다.'); e = raises(Refuse, p.put, '025', 'N1', 'HN'); ok('NG(사유) → 직접 투입으로, 사유 전달', isinstance(e, Refuse) and '재고 수량 확인' in str(e) and snap() == s, e)
    p, s = go(ng='5.오류:ORA-00060: deadlock detected while waiting for resource'); e = raises(RuntimeError, p.put, '025', 'N1', 'HN')
    ok('NG(오라클 오류) → 다시 해 볼 실패', isinstance(e, RuntimeError) and not isinstance(e, Refuse) and core.short(e) == 'MES 등록 실패 (ORA-00060)' and snap() == s, e)
    p, s = go(**{'raise': 'Y'}); e = raises(RuntimeError, p.put, '025', 'N1', 'HN'); ok('프로시저 안의 오류(NG + ORA) → 다시 해 볼 실패, 아무것도 안 바뀜', isinstance(e, RuntimeError) and 'ORA-20001' in str(e) and snap() == s, e)
    p, s = go(**{'raise': 'Y', 'reraise': 'Y'}); e = raises(oracledb.Error, p.put, '025', 'N1', 'HN'); ok('프로시저가 오류를 던짐 → 다시 해 볼 실패, 아무것도 안 바뀜, 접속은 유지', isinstance(e, oracledb.Error) and 'ORA-20001' in str(e) and snap() == s and p.c is not None, e)
    mode(); ok('그 뒤 정상으로 돌아오면 들어감', p.put('025', 'N1', 'HN') and p.current('025')['receipt_no'] == 'N1')
    # 재고 확인과 호출 사이에 재고가 사라진 경우 (키오스크에서 같은 코일을 다른 설비에 먼저 넣음)
    p, s = go(); f = p.coil
    def late(no, heat=None):
        c = f(no, heat); kiosk('007', 'N1', 'HN'); return c
    p.coil = late; e = raises(Refuse, p.put, '025', 'N1', 'HN'); ok('확인한 직후 다른 설비에 투입됨 → 거절, 이 설비는 그대로', isinstance(e, Refuse) and p.current('025')['receipt_no'] == 'A1' and issues() == 2, e)
    p, s = go(noop='Y'); f2 = p.coil
    def gone(no, heat=None):
        c = f2(no, heat); x("delete from imtl_raw_material_stock_lot where receipt_no = 'N1'"); return c
    p.coil = gone; k = p.put('025', 'N1', 'HN'); ok('OK 라는데 걸린 코일이 안 바뀜 → 빈 투입번호 (흐름에서 오류로 둔다)', k == '' and p.current('025')['receipt_no'] == 'A1', k)

@sc
def timeout():
    reset(); p = mk(timeout_ms=1500); coil('A1', 'HA1'); kiosk('025', 'A1', 'HA1'); coil('N1', 'HN'); ok('준비', p.alive()); mode(sleep=6); s = snap(); t = time.time()
    e = raises(Unknown, p.put, '025', 'N1', 'HN'); took = time.time() - t
    ok('응답이 없으면 끊고 "알 수 없음"', isinstance(e, Unknown) and took < 5, (e, took)); ok('접속을 버림', p.c is None)
    time.sleep(6); ok('끊긴 호출은 반영되지 않음', snap() == s, snap()); mode(); ok('다시 접속해 준비됨', p.alive() and p.c is not None); ok('그 뒤 들어감', p.put('025', 'N1', 'HN'))

@sc
def peek():
    reset(); p = mk(); coil('A1', 'HA1'); kiosk('025', 'A1', 'HA1', by='1'); coil('N1', 'HN'); s = snap(); v = p.peek('025', 'N1', 'HN')
    ok('미리 보기 : 작업지시 · 화면 · 등록자 · 항번 · 중량 · 걸린 시간', v['wo'] == 'WO26C30P9001' and v['screen'] == ['WO26C30P9001'] and v['same'] is True and v['by'] == '1' and v['seq'] == 1 and v['kg'] == 1154
       and len(v['ms']) == 2 and all(isinstance(m, int) and 0 <= m < 5000 for m in v['ms']), v)
    ok('미리 보기는 아무것도 바꾸지 않음', snap() == s and p.c is not None)
    x("insert into t_screen (machine_code, wo) values ('025', 'WO-OTHER')"); v = p.peek('025', 'N1', 'HN'); ok('화면의 작업지시가 다르면 다르다고 알려 줌', v['same'] is False and v['screen'] == ['WO-OTHER'], v)
    v = p.peek('009', 'NOPE', 'X'); ok('작업지시도 코일도 없을 때', v['wo'] is None and v['same'] is False and v['seq'] is None and v['by'] == 'ADMIN', v)
    import json; ok('기록에 그대로 넣을 수 있는 값', json.loads(json.dumps(core.clean(p.peek('025', 'N1', 'HN'))))['kg'] == 1154)
    # 연습 비교 : 미리 본 값으로 넣었을 때와 작업자가 키오스크에서 넣은 것이 같은 칸에 같은 값을 남기는가
    reset(); p = mk(); coil('A1', 'HA1'); kiosk('025', 'A1', 'HA1', by='1'); coil('N1', 'hn-1'); v = p.peek('025', 'N1', 'HN-1 '); kiosk('025', 'N1', 'hn-1', by='1'); c = p.current('025')
    ok('미리 본 값 = 키오스크가 실제로 남긴 값 (작업지시 · 항번 · 로트 · 등록자)', (v['wo'], v['seq'], v['heat'], v['by']) == (c['wo'], c['seq'], c['heat_no'], str(c['by'])) == ('WO26C30P9001', 1, 'hn-1', '1'), (v, c))

@sc
def slow_screen():
    reset(); p = mk(timeout_ms=1500); coil('A1', 'HA1'); kiosk('025', 'A1', 'HA1'); coil('N1', 'HN'); ok('준비', p.alive()); mode(viewsleep=6); s = snap(); t = time.time()
    e = raises(Refuse, p.put, '025', 'N1', 'HN'); took = time.time() - t
    ok('키오스크 화면 조회가 늦으면 넣지 않고 직접 투입으로 (아무것도 안 바뀜)', isinstance(e, Refuse) and '늦어' in str(e) and took < 5 and snap() == s, (e, took))
    e = raises(Down, p.peek, '025', 'N1', 'HN'); ok('미리 보기에서는 "응답 없음"', isinstance(e, Down), e)
    time.sleep(6); mode(); ok('그 뒤 정상이면 다시 접속해 들어감', p.alive() and p.put('025', 'N1', 'HN') and p.current('025')['receipt_no'] == 'N1')

@sc
def killed():
    adm = os.environ.get('MIA_ORA_ADMIN')
    if not adm: ok('접속 끊기 시험 건너뜀 (MIA_ORA_ADMIN 없음)', True); return
    reset(); p = mk(); coil('N1', 'HN'); ok('준비', p.alive()); sid = p._q("select sys_context('userenv', 'sid') from dual")[0][0]
    S = oracledb.connect(user=adm.split('/')[0], password=adm.split('/', 1)[1], dsn=DSN); c = S.cursor()
    ser = c.execute("select serial# from v$session where sid = :s", s=int(sid)).fetchone()[0]; c.execute("alter system kill session '%s,%s' immediate" % (sid, ser)); S.close()
    e = raises(Down, p.current, '025'); ok('접속이 끊기면 "응답 없음"', isinstance(e, Down), e); ok('끊긴 접속을 버림', p.c is None)
    ok('다음 번에 스스로 다시 접속', p.alive() and p.current('025') is None); ok('다시 접속한 뒤 투입', p.put('025', 'N1', 'HN'))

@sc
def db_down():
    p = Pimmes(lambda: oracledb.connect(user=USER, password=PW, dsn=re.sub(r':\d+/', ':1/', DSN), tcp_connect_timeout=3)); t = time.time()
    ok('접속이 안 되면 준비 안 됨 (오류로 죽지 않음)', p.alive() is False and p.bad is None, p.bad); e = raises(Down, p.clock); ok('읽기는 "응답 없음"', isinstance(e, Down), e)
    ok('접속 오류 번호만 남김 (주소 없음)', re.fullmatch(r'(?:ORA|DPY|DPI|TNS)-\d{3,5}|\w+', p.err or '') and DSN.split(':')[0] not in p.err, p.err)
    e = raises(Down, p.put, '025', 'N1', 'HN'); ok('투입은 시작도 못 함 → "응답 없음"(알 수 없음이 아님)', isinstance(e, Down) and not isinstance(e, Unknown), e)
    n = []
    def wrongpw(): n.append(1); return oracledb.connect(user=USER, password=PW + 'x', dsn=DSN)
    bad = Pimmes(wrongpw); r = [bad.alive() for _ in range(5)]; e = raises(Down, bad.put, '025', 'N1', 'HN')
    ok('비밀번호가 틀리면 준비 안 됨 · 접속은 한 번만 해 봄 (계정 잠김 방지)', r == [False] * 5 and len(n) == 1 and bad.denied and '거부' in (bad.bad or '') and isinstance(e, Down), (r, len(n), bad.bad))
    ok('거부된 오류 번호', bad.err == 'ORA-01017', bad.err); good = mk(); ok('붙으면 오류 번호가 지워짐', good.alive() and good.err is None, good.err)
    n2 = []
    def nolisten(): n2.append(1); return oracledb.connect(user=USER, password=PW, dsn=re.sub(r':\d+/', ':1/', DSN), tcp_connect_timeout=2)
    off = Pimmes(nolisten); [off.alive() for _ in range(3)]; ok('DB 가 꺼진 것은 계속 다시 해 봄', len(n2) == 3 and not off.denied and off.bad is None, (len(n2), off.bad))

@sc
def wrong_shape():
    reset(); src = [r[0] for r in x("select text from user_source where name = 'P_IMTL_RAW_MAT_ISSUE' order by line")]; body = 'create or replace ' + ''.join(src)
    try:
        x('drop procedure p_imtl_raw_mat_issue'); p = mk(); ok('프로시저가 없으면 일하지 않음', p.alive() is False and '프로시저가 없음' in (p.bad or ''), p.bad)
        x("create or replace procedure p_imtl_raw_mat_issue(p_org number, p_machine_code varchar2, p_out out varchar2, p_msg out varchar2) is begin p_out := 'OK'; end;")
        p = mk(); ok('인자 모양이 다르면 일하지 않음', p.alive() is False and '모양' in (p.bad or ''), p.bad)
        x("create or replace procedure p_imtl_raw_mat_issue(p_receipt_seq number, p_machine_code varchar2, p_work_order_no varchar2, p_receipt_no varchar2, p_org number, p_heat_no varchar2, p_userid varchar2, p_out out varchar2, p_msg out varchar2) is begin p_out := 'OK'; end;")
        p = mk(); ok('사업장과 항번의 자리가 바뀌어 있으면 일하지 않음', p.alive() is False and '순서' in (p.bad or ''), p.bad)
        x("create or replace procedure p_imtl_raw_mat_issue(a number, b varchar2, c varchar2, d varchar2, e number, f varchar2, g varchar2, p_out out varchar2, p_msg out varchar2) is begin p_out := 'OK'; end;")
        p = mk(); ok('이름만 낯설면 일은 하되 기록에 남김', p.alive() is True and len(p.facts.get('odd') or []) == 7, (p.bad, p.facts))
    finally:
        x(body)
    p = mk(); ok('되돌리면 다시 준비됨', p.alive() is True and 'via' not in p.facts, p.bad)
    try:
        x('alter table imtl_raw_material_stock_lot rename column unit_weight to unit_wt'); p = mk()
        ok('읽는 칸이 없어지면 일하지 않음', p.alive() is False and '구조' in (p.bad or '') and p.facts.get('missing') == ['IMTL_RAW_MATERIAL_STOCK_LOT.UNIT_WEIGHT'], (p.bad, p.facts))
    finally:
        x('alter table imtl_raw_material_stock_lot rename column unit_wt to unit_weight')
    p = mk(); ok('되돌리면 다시 준비됨 (2)', p.alive() is True, p.bad)

@sc
def other_owner():
    """프로시저가 다른 계정에 있고 별칭으로 부르는 경우"""
    adm = os.environ.get('MIA_ORA_ADMIN')
    if not adm: ok('다른 계정의 프로시저 시험 건너뜀 (MIA_ORA_ADMIN 없음)', True); return
    reset(); src = [r[0] for r in x("select text from user_source where name = 'P_IMTL_RAW_MAT_ISSUE' order by line")]; body = 'create or replace ' + ''.join(src)
    S = oracledb.connect(user=adm.split('/')[0], password=adm.split('/', 1)[1], dsn=DSN); c = S.cursor()
    def tidy():
        for st in ('drop synonym %s.p_imtl_raw_mat_issue' % USER, 'drop user mia_other cascade'):
            try: c.execute(st)
            except oracledb.Error: pass
    try:
        tidy(); c.execute('create user mia_other identified by "Other_Pw9x"')
        c.execute("create procedure mia_other.p_imtl_raw_mat_issue(p_org number, p_machine_code varchar2, p_work_order_no varchar2, p_receipt_no varchar2, p_receipt_seq number, "
                  "p_heat_no varchar2, p_userid varchar2, p_out out varchar2, p_msg out varchar2) is begin p_out := 'OK'; p_msg := 'other'; end;")
        c.execute('grant execute on mia_other.p_imtl_raw_mat_issue to ' + USER); x('drop procedure p_imtl_raw_mat_issue')
        c.execute('create synonym %s.p_imtl_raw_mat_issue for mia_other.p_imtl_raw_mat_issue' % USER)
        p = mk(); ok('다른 계정의 프로시저도 하나뿐이면 모양을 확인하고 준비됨', p.alive() is True and p.facts.get('via') == 'all' and len(p.facts.get('args', [])) == 9, (p.bad, p.facts))
        coil('N1', 'HN'); k = p.put('025', 'N1', 'HN'); ok('별칭으로 불러짐 (이 대역은 아무것도 하지 않으므로 빈 투입번호)', k == '', k)
    finally:
        tidy(); x(body); S.close()
    p = mk(); ok('되돌리면 자기 계정의 것을 씀', p.alive() is True and 'via' not in p.facts and not x("select 1 from user_errors"), (p.bad, p.facts))

@sc
def many():
    """여러 설비에 이어서 투입 : 설비끼리 섞이지 않고, 같은 설비는 앞 코일만 끝난다"""
    reset(); p = mk(); x("insert into icom_machine (machine_code, attribute01) values ('026', 'WO-26')")
    for i in range(6): coil('M%d' % i, 'H%d' % i)
    ks = [p.put(mc, 'M%d' % i, 'H%d' % i) for i, mc in enumerate(('025', '007', '026', '025', '007', '025'))]
    ok('투입번호가 모두 다름', len(set(ks)) == 6 and all(ks), ks)
    ok('설비마다 마지막 코일만 걸려 있음', sorted((r[0], r[1]) for r in inv() if r[3] == 'on') == [('007', 'M4'), ('025', 'M5'), ('026', 'M2')], inv())
    ok('재고는 모두 빠짐 · 불출 6건', lots() == [] and issues() == 6)

if __name__ == '__main__':
    t0 = time.time(); build()
    for n in (sys.argv[1:] or list(T)):
        try: T[n]()
        except Exception: import traceback; ok(n + ' (시험이 멈춤)', False, traceback.format_exc()[-600:])
    for n, c, d in R: print(('  ○ ' if c else '  ✗ ') + n + ('' if c else '\n        ' + str(d)[:500]))
    bad = sum(1 for _, c, _ in R if not c); print('통과 %d / 실패 %d (%d초) · 오라클 %s · %s' % (len(R) - bad, bad, time.time() - t0, A.version, 'thin' if oracledb.is_thin_mode() else 'thick'))
    sys.exit(1 if bad else 0)
