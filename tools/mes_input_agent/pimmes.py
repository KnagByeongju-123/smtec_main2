# -*- coding: utf-8 -*-
# ======================================================================================
#  MES 자동 투입 — PIMMES(오라클) 쪽
#   키오스크의 [투입장착] 버튼은 PIMMES 안의 프로시저 P_IMTL_RAW_MAT_ISSUE 하나를 부른다.
#   이 프로그램도 같은 프로시저를 같은 값으로 부른다. 표에 직접 쓰는 문장은 하나도 없다.
#   (앞 코일 사용완료 · 투입 기록 · 설비에 걸린 코일 · 재고 차감은 모두 그 프로시저와 PIMMES 의 트리거가 한다)
#   읽기 : 재고(IMTL_RAW_MATERIAL_STOCK_LOT) · 투입현황(IMTL_RAW_SF_INVENTORY) · 설비(ICOM_MACHINE) · 키오스크 화면(ICOM_APP_TABLET_UI)
# ======================================================================================
import re, time

from core import Down, Unknown, Refuse, norm

ORG = 1                                   # PIMMES 의 사업장 번호 (모든 기록이 1)
PROC = 'P_IMTL_RAW_MAT_ISSUE'             # 키오스크가 부르는 투입 프로시저
# 프로시저의 인자 : 사업장 · 설비 · 작업지시 · 입고번호 · 항번 · 로트 · 등록자 → 결과(OK/NG) · 설명
SHAPE = [('NUMBER', 'IN'), ('VARCHAR2', 'IN'), ('VARCHAR2', 'IN'), ('VARCHAR2', 'IN'), ('NUMBER', 'IN'),
         ('VARCHAR2', 'IN'), ('VARCHAR2', 'IN'), ('VARCHAR2', 'OUT'), ('VARCHAR2', 'OUT')]
HINT = ['ORG', 'MACH|MC|LINE|EQUIP', 'WO|WORK|ORDER', 'RECEIPT|RCPT|RCV', 'SEQ', 'HEAT|LOT', 'USER|ID|BY|EMP']
NEED = {   # 읽는 칸. 하나라도 없으면 PIMMES 가 바뀐 것이므로 일하지 않는다
    'IMTL_RAW_SF_INVENTORY': 'ORGANIZATION_ID MACHINE_CODE STOCK_STATUS RECEIPT_NO RECEIPT_SEQ HEAT_NO ISSUE_NO PUT_ON_DATE ENTER_BY WORK_ORDER_NO',
    'IMTL_RAW_MATERIAL_STOCK_LOT': 'ORGANIZATION_ID RECEIPT_NO RECEIPT_SEQ HEAT_NO UNIT_WEIGHT',
    'IMTL_RAW_MATERIAL_RECEIPT': 'ORGANIZATION_ID RECEIPT_NO',
    'ICOM_MACHINE': 'ORGANIZATION_ID MACHINE_CODE ATTRIBUTE01',
    'ICOM_APP_TABLET_UI': 'ORGANIZATION_ID MACHINE_CODE CURRENT_WO',
}
EPOCH = "(%s - date '1970-01-01') * 86400"     # PIMMES 시계로 잰 초. 서버 시계와의 차이는 core 가 clock() 으로 맞춘다
# 접속이 끊겼거나 응답이 없을 때의 오류 번호
# 계정이 거부됨 (비밀번호 틀림 · 잠김 · 만료 · 권한 없음). 되풀이해 접속하면 PIMMES 계정이 잠겨 MES 전체가 멈출 수 있으므로 한 번만 해 본다
DENY = re.compile(r'\bORA-0*(?:1017|1045|28000|28001|28002|28003|1005)\b')
SLOW = re.compile(r'\b(?:DPI-1067|DPY-4024|ORA-0*3156)\b')      # 응답이 늦어 끊음
LOST = re.compile(r'\b(?:ORA-0*(?:28|1012|1033|1034|1089|1090|1092|2396|3113|3114|3135|3136|3156|12\d{3})|DPI-(?:1010|1067|1080)|DPY-(?:1001|4011|4024|6000|6001|6005))\b')


def lost(e):
    return bool(LOST.search(str(e))) or type(e).__name__ == 'InterfaceError'


def code(e):
    """오류에서 번호만 (원격 기록용. 주소나 계정이 들어가지 않는다)"""
    m = re.search(r'\b(?:ORA|DPY|DPI|TNS)-\d{3,5}\b', str(e))
    return m.group(0) if m else type(e).__name__


def blank(x):
    x = str(x or '').strip()
    return '' if x in ('*', '-') else x


class Pimmes:
    def __init__(self, connect, timeout_ms=20000):
        self.connect = connect            # () → 오라클 접속 (접속 정보는 이 안에만 있다)
        self.timeout_ms = timeout_ms
        self.c = None
        self.bad = None                   # 구조가 예상과 달라 일하지 않는 까닭
        self.denied = False               # 계정이 거부됨 → 다시 접속해 보지 않는다 (프로그램을 다시 켜거나 접속 정보가 바뀔 때까지)
        self.facts = {}                   # 처음 접속했을 때 확인한 것 (원격 기록용. 접속 정보는 없다)
        self.err = None                   # 접속이 안 될 때의 오류 번호

    # ── 접속 ─────────────────────────────────────────────────────────────
    def _open(self):
        if self.c is not None:
            return self.c
        if self.denied:
            raise Down('MES 접속 계정이 거부되어 다시 접속하지 않음')
        try:
            c = self.connect()
        except Exception as e:
            self.err = code(e)
            if DENY.search(str(e)):
                self.denied, self.bad = True, 'MES 접속 계정이 거부됨 (비밀번호·잠김 확인 필요)'
            raise Down(str(e))
        self.err = None
        try:
            c.autocommit = False
        except Exception:
            pass
        try:
            c.call_timeout = self.timeout_ms      # 응답이 없으면 끊는다 (옛 클라이언트는 미지원)
        except Exception:
            pass
        self.c = c
        return c

    def _drop(self):
        c, self.c = self.c, None
        if c is not None:
            try:
                c.close()
            except Exception:
                pass

    def close(self):
        self._drop()

    def _q(self, sql, **b):
        """읽기. 접속이 끊겼으면 Down"""
        c = self._open()
        try:
            cur = c.cursor()
            try:
                cur.execute(sql, b)
                return cur.fetchall()
            finally:
                cur.close()
        except Down:
            raise
        except Exception as e:
            if lost(e):
                self._drop()
                raise Down(str(e))
            raise

    # ── 구조 확인 (접속할 때마다 한 번) ───────────────────────────────────
    def _check(self):
        f, bad = {}, None
        rows = self._q("select position, argument_name, data_type, in_out from user_arguments "
                       "where object_name = :p and package_name is null and data_level = 0 and argument_name is not null order by position", p=PROC)
        if not rows:                                # 다른 계정의 것을 별칭으로 부르는 경우 : 보이는 것이 하나뿐일 때만 그 모양을 본다
            own = self._q("select distinct owner from all_arguments where object_name = :p and package_name is null", p=PROC)
            if len(own) == 1:
                rows = self._q("select position, argument_name, data_type, in_out from all_arguments where owner = :w and object_name = :p "
                               "and package_name is null and data_level = 0 and argument_name is not null order by position", w=own[0][0], p=PROC)
                f['via'] = 'all'
        args = [(str(n or '').upper(), str(t or '').upper(), str(io or '').upper()) for _, n, t, io in rows]
        f['args'] = [n + ':' + t + ':' + io for n, t, io in args]
        if not args:
            bad = 'MES 에 투입 프로시저가 없음'
        elif [(t, io) for _, t, io in args] != SHAPE or [n for n, _, _ in args[7:]] != ['P_OUT', 'P_MSG']:
            bad = 'MES 투입 프로시저의 모양이 예상과 다름'
        else:
            odd = [n for (n, _, _), h in zip(args, HINT) if not re.search(h, n)]
            f['odd'] = odd                                                      # 이름이 예상 밖이면 기록만 한다
            if re.search('SEQ', args[0][0]) or re.search('ORG', args[4][0]):   # 사업장과 항번의 자리가 바뀐 것이 분명할 때만 멈춘다
                bad = 'MES 투입 프로시저의 인자 순서가 예상과 다름'
        have = {}
        for t, c in self._q("select table_name, column_name from user_tab_columns where table_name in (%s)" % ', '.join("'%s'" % t for t in NEED)):
            have.setdefault(t, set()).add(c)
        miss = [t + '.' + c for t, cs in NEED.items() for c in cs.split() if c not in have.get(t, ())]
        f['missing'] = miss
        if miss and not bad:
            bad = 'MES 표의 구조가 예상과 다름'
        try:
            f['server'] = str(self.c.version)
        except Exception:
            pass
        self.facts, self.bad = f, bad

    def alive(self):
        fresh = self.c is None
        try:
            self._q('select 1 from dual')
            if fresh or not self.facts:
                self._check()
        except Down:
            return False
        return not self.bad

    def clock(self):
        return float(self._q('select ' + EPOCH % 'sysdate' + ' from dual')[0][0])

    # ── 읽기 ─────────────────────────────────────────────────────────────
    def _inv(self, mc, only_on):
        rows = self._q("select receipt_no, receipt_seq, heat_no, issue_no, on_s, enter_by, work_order_no from ("
                       "select receipt_no, receipt_seq, heat_no, issue_no, " + EPOCH % 'put_on_date' + " as on_s, enter_by, work_order_no "
                       "from imtl_raw_sf_inventory where organization_id = :o and machine_code = :mc" + (" and stock_status = '1'" if only_on else '') +
                       " order by put_on_date desc nulls last, issue_no desc) where rownum = 1", o=ORG, mc=mc)
        if not rows:
            return None
        rno, seq, heat, key, on, by, wo = rows[0]
        return {'receipt_no': rno, 'seq': seq, 'heat_no': heat, 'key': key, 'on': float(on or 0), 'by': by, 'wo': wo, 'mine': False}

    def current(self, mc):
        """그 설비에 지금 걸린 코일 (키오스크가 읽는 것과 같은 조건)"""
        return self._inv(mc, True)

    def last_input(self, mc):
        """그 설비의 가장 최근 투입 (끝난 것 포함)"""
        return self._inv(mc, False)

    def coil(self, receipt_no, heat_no=None):
        """투입할 수 있는 코일인가 : 자재창고 재고에 있어야 한다 (투입하면 재고에서 빠진다)"""
        rows = self._q("select receipt_seq, heat_no, unit_weight from imtl_raw_material_stock_lot "
                       "where organization_id = :o and receipt_no = :r order by receipt_seq", o=ORG, r=str(receipt_no))
        if not rows:
            n = self._q("select count(*) from imtl_raw_material_receipt where organization_id = :o and receipt_no = :r", o=ORG, r=str(receipt_no))[0][0]
            if not n:
                return None
            return {'heat_no': heat_no, 'kg': None, 'seq': None, 'ok': False, 'why': 'MES 재고에 없는 코일 (이미 투입했던 코일)'}
        same = [x for x in rows if norm(x[1]) == norm(heat_no)] if heat_no is not None else rows
        seq, heat, kg = (same or rows)[0]
        if len(same) > 1:
            return {'heat_no': heat, 'kg': kg, 'seq': seq, 'ok': False, 'why': 'MES 재고에 같은 번호의 코일이 여러 줄'}
        return {'heat_no': heat, 'kg': kg, 'seq': seq, 'ok': True, 'why': None}

    def work_order(self, mc):
        """그 설비의 지금 작업지시 (가벼운 조회. 투입 직전에는 키오스크 화면의 값과 한 번 더 맞춰 본다)"""
        rows = self._q("select attribute01 from icom_machine where organization_id = :o and machine_code = :mc", o=ORG, mc=mc)
        return blank(rows[0][0]) or None if rows else None

    def _screen_wo(self, mc):
        """키오스크 화면(뷰)에 보이는 작업지시. 무거운 뷰라서 투입 직전에만 읽는다"""
        rows = self._q("select current_wo from icom_app_tablet_ui where organization_id = :o and machine_code = :mc", o=ORG, mc=mc)
        return [blank(x[0]) for x in rows]

    def peek(self, mc, receipt_no, heat_no):
        """연습 때 : 넣는다면 프로시저에 넘길 값(작업지시 · 항번 · 로트 · 등록자)과 화면 조회에 걸리는 시간을 읽어 본다 (아무것도 바꾸지 않는다)"""
        t = time.time()
        wo = self.work_order(mc)
        t1 = time.time()
        shown = self._screen_wo(mc)
        t2 = time.time()
        last = self.last_input(mc)
        lot = self.coil(receipt_no, heat_no)
        return {'wo': wo, 'screen': shown, 'same': shown == [wo], 'ms': [int((t1 - t) * 1000), int((t2 - t1) * 1000)],      # 걸린 시간 : 설비 표 · 화면(뷰)
                'by': str(last['by']) if last and last.get('by') else 'ADMIN', 'seq': lot and lot.get('seq'), 'heat': lot and lot.get('heat_no'), 'kg': lot and lot.get('kg')}

    # ── 투입 ─────────────────────────────────────────────────────────────
    def put(self, mc, receipt_no, heat_no):
        """키오스크의 [투입장착] 과 같은 호출 → 투입번호.  넣으면 안 되면 Refuse, 응답이 없으면 Down, 들어갔는지 모르면 Unknown"""
        cur = self.current(mc)
        if cur and str(cur['receipt_no']) == str(receipt_no):        # 그 사이 키오스크에서 넣었다
            return cur['key']
        lot = self.coil(receipt_no, heat_no)
        if not lot:
            raise Refuse('MES 에 이 입고번호가 없음')
        if norm(lot['heat_no']) != norm(heat_no):
            raise Refuse('MES 의 로트가 찍은 코일과 다름')
        if not lot['ok']:
            raise Refuse(lot['why'])
        wo = self.work_order(mc)
        if not wo:
            raise Refuse('그 설비에 작업지시가 없음')
        try:
            shown = self._screen_wo(mc)
        except Down as e:
            if SLOW.search(str(e)):                                  # 화면 조회가 너무 늦다 → 되풀이해 MES 를 무겁게 하지 않고 사람이 누르게 둔다
                raise Refuse('MES 화면 조회가 늦어 작업지시를 확인하지 못함')
            raise
        if shown != [wo]:                                            # 키오스크 화면의 작업지시와 다르면 사람이 누르게 둔다
            raise Refuse('MES 의 작업지시가 확인되지 않음')
        last = self.last_input(mc)
        by = str(last['by']) if last and last.get('by') else 'ADMIN'   # 등록자 : 그 설비의 키오스크가 쓰던 값 그대로

        c = self._open()
        out = msg = None
        try:
            k = c.cursor()
            try:
                o, m = k.var(str, 200), k.var(str, 4000)
                k.execute('begin ' + PROC + '(:org, :mc, :wo, :rno, :seq, :heat, :usr, p_out => :o, p_msg => :m); end;',
                          dict(org=ORG, mc=mc, wo=wo, rno=str(receipt_no), seq=lot['seq'], heat=lot['heat_no'], usr=by, o=o, m=m))
                out, msg = o.getvalue(), m.getvalue()
            finally:
                k.close()
            if out == 'OK':
                c.commit()
            else:
                c.rollback()
        except Exception as e:
            gone = lost(e)
            try:
                c.rollback()
            except Exception:
                gone = True
            if gone:                                                 # 들어갔는지 알 수 없다 → 다음 번에 다시 읽어 판단
                self._drop()
                raise Unknown(str(e))
            raise
        cur = self.current(mc)
        if cur and str(cur['receipt_no']) == str(receipt_no):
            return cur['key']
        if out != 'OK':
            t = re.sub(r'\s+', ' ', str(msg or '')).strip()[:100]
            if re.search(r'ORA-\d+', t):                             # 잠금·일시 오류 → 다시 해 본다
                raise RuntimeError('MES 가 받지 않음 ' + t)
            raise Refuse('MES 가 받지 않음' + (' (' + t + ')' if t else ''))
        return ''                                                    # 됐다고 했는데 걸린 코일이 안 바뀜 → core 가 오류로 둔다
