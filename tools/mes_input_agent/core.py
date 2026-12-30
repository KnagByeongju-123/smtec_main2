# -*- coding: utf-8 -*-
# ======================================================================================
#  MES 자동 투입 — 사무실 PC 프로그램의 본체 (sql/mes_material_input_spec.md 3장)
#   QR 로 찍은 코일(서버의 대기 목록)을 PIMMES 에 투입 등록한다. 한 대가 모든 호기를 맡는다.
#   서버에서 받는 것은 켜짐·꺼짐, 설비, 입고번호 같은 값뿐이다. 실행할 문장이나 프로그램은 받지 않는다.
#   대기 목록에 남기는 사유는 앱에서 읽히므로 접속 주소·계정·SQL 문장을 적지 않는다.
# ======================================================================================
import json, re, time, urllib.request, urllib.error

VER = '1.0'
EVERY_DEF, EVERY_OFF, EVERY_MIN, EVERY_MAX = 5, 20, 3, 60   # 묻는 간격(초) : 켜짐 · 꺼짐(또는 응답 없음) · 서버가 정해 줄 때의 범위
MAX_RETRY = 3      # 등록이 이만큼 실패하면 오류로 두고 사람이 본다
NEAR_S = 10        # MES 투입 시각과 찍은 시각이 이 안이면 앞뒤를 가리지 않는다 (시계 오차) → 직접 투입으로 돌린다
HOLD_S = 90        # 등록 도중 응답이 끊기면 그 설비는 이만큼 건드리지 않는다 (끊긴 호출이 뒤늦게 끝나는 것과 겹쳐 두 번 들어가지 않게)
OUT = '자동 투입 제외: '


class Down(Exception):
    """PIMMES 가 응답하지 않는다 (접속 끊김·시간 초과). 아무것도 바꾸지 않고 다음 번에 다시 한다"""


class Unknown(Exception):
    """등록하는 도중에 접속이 끊겨 들어갔는지 알 수 없다. 다음 번에 PIMMES 를 다시 읽어 판단한다"""


class Refuse(Exception):
    """넣으면 안 되는 코일 (사유). 다시 해도 같으므로 직접 투입으로 돌린다"""


class Sb:
    """서버 함수 호출"""
    def __init__(self, url, key, timeout=10):
        self.url, self.key, self.timeout = url.rstrip('/'), key, timeout

    def rpc(self, fn, args):
        req = urllib.request.Request(self.url + '/rest/v1/rpc/' + fn, data=json.dumps(args).encode('utf-8'), method='POST',
                                     headers={'apikey': self.key, 'Authorization': 'Bearer ' + self.key, 'Content-Type': 'application/json'})
        with urllib.request.urlopen(req, timeout=self.timeout) as r:
            b = r.read()
        return json.loads(b.decode('utf-8')) if b.strip() else None


def norm(x):
    return re.sub(r'\s+', '', str(x or '')).upper()


HIDE = set()       # 기록에서 지울 값 (이 PC 의 접속 계정·주소 등. 시작할 때 채운다)
KEEP = {'MES', 'PIMMES'}   # 안내 글에 쓰는 낱말. 계정 이름이 우연히 같아도 지우지 않는다 (글이 읽을 수 없게 되므로)


def scrub(t):
    """기록에 남겨도 되는 글자만 : 주소·접속 문자열·긴 열쇠를 지운다"""
    t = str(t)
    for h in sorted(HIDE, key=len, reverse=True):
        if len(h) >= 3 and h.upper() not in KEEP:
            t = re.sub(r'(?<![A-Za-z0-9_])' + re.escape(h) + r'(?![A-Za-z0-9_])' if h.isalnum() else re.escape(h), '(가림)', t, flags=re.I)
    t = re.sub(r'\b\d{1,3}(?:\.\d{1,3}){3}\b(?::\d+)?', '(주소)', t)
    t = re.sub(r'(?i)\b[\w.-]+/[^\s@/]+@\S+', '(접속)', t)                     # 계정/비밀번호@주소
    t = re.sub(r'(?i)((?:password|passwd|pwd|user(?:name)?|dsn|host|service_name|sid)\s*[=:]\s*)\S+', r'\1(가림)', t)
    t = re.sub(r'\beyJ[\w-]{8,}(?:\.[\w-]+)*', '(열쇠)', t)
    return t[:600]


def clean(x):
    """기록에 넣을 값을 속까지 훑어 글자마다 scrub (통째로 글자로 바꿔 지우면 모양이 깨져 기록을 잃는다)"""
    if isinstance(x, str):
        return scrub(x)
    if isinstance(x, dict):
        return {str(k): clean(v) for k, v in x.items()}
    if isinstance(x, (list, tuple)):
        return [clean(v) for v in x]
    return x if x is None or isinstance(x, (int, float, bool)) else scrub(str(x))


def short(e):
    """대기 목록(앱에서 읽힘)에 남길 짧은 사유 : 오류 번호만"""
    m = re.search(r'\b(ORA|DPY|DPI|PLS)-\d{3,5}\b', str(e))
    return 'MES 등록 실패 (' + (m.group(0) if m else type(e).__name__) + ')'


def same_value(k, a, b):
    """연습 비교용. 항번은 숫자로 견준다 (같은 1 이 표에 따라 1 과 1.0 으로 읽힐 수 있다)"""
    if k == 'seq':
        try:
            return float(a) == float(b)
        except (TypeError, ValueError):
            pass
    return str(a) == str(b)


def decide(pm, r, skew):
    """이 행을 PIMMES 에 넣어도 되는가 → None(넣는다) 또는 (상태, 사유).   skew = PIMMES 시계 − 서버 시계(초)
       같은 설비의 뒤 코일 · 탈착 · 규격 불일치 · 3일 지남은 서버(mes_input_pick)가 이미 걸렀다"""
    mc = r['mc']
    own = [str(k) for k in (r.get('own') or [])]
    mine = lambda x: bool(x.get('mine')) or (x.get('key') is not None and str(x['key']) in own)   # 프로그램이 넣은 투입인가
    cur = pm.current(mc)
    if cur and str(cur.get('receipt_no')) == str(r['receipt_no']):
        # 작업자가 키오스크에서 먼저 투입했거나, 프로그램이 넣은 뒤 결과를 못 남기고 꺼졌다(이때는 투입번호를 남긴다)
        return 'synced', str(cur['key'])[:60] if cur.get('mine') and cur.get('key') else '기존 투입'
    last = pm.last_input(mc)
    # 찍은 뒤에 '키오스크에서' 다른 코일을 투입했으면 그쪽이 맞다. 프로그램이 앞서 찍은 코일을 넣은 것은 해당하지 않는다
    if last and not mine(last) and last['on'] - skew >= r['made'] - NEAR_S:
        return 'manual', OUT + '찍은 뒤에 MES 에서 다른 코일을 투입함'
    c = pm.coil(r['receipt_no'], r['heat_no'])
    if not c:
        return 'manual', OUT + 'MES 에 이 입고번호가 없음'
    if norm(c.get('heat_no')) != norm(r['heat_no']):
        return 'error', 'MES 의 로트가 찍은 코일과 다름'
    if not c.get('ok'):
        return 'manual', OUT + (c.get('why') or 'MES 에서 투입할 수 없는 코일')
    if not pm.work_order(mc):
        return 'wait', '그 설비에 작업지시가 없어 기다리는 중'
    return None


class Agent:
    def __init__(self, sb, pm, inst, log=None):
        self.sb, self.pm, self.inst = sb, pm, inst
        self.log = log or (lambda *a: None)
        self.mode, self.every, self.ready, self.told = 'off', EVERY_DEF, False, {}
        self.net = None                       # 서버(대기 목록)에 닿는가. 창에 보여 준다
        self.about, self.said = {}, None      # about : 시작할 때 한 번 남길 환경 (파이썬·드라이버 판 등. 접속 정보는 넣지 않는다)
        self.hold = {}                        # 설비 → 이 시각까지는 건드리지 않는다 (HOLD_S)
        self.plan = {}                        # 연습 : 대기 번호 → 넣었다면 넘겼을 값. 작업자가 키오스크에서 실제로 넣은 값과 견준다

    def note(self, what, e=None):
        self.log(scrub(what + (': ' + type(e).__name__ + ' ' + str(e) if e is not None else '')))

    def report(self, kind, r=None, data=None):
        """자세한 기록 (앱에서는 읽을 수 없는 표). 못 남겨도 일은 계속한다"""
        try:
            self.sb.rpc('kiosk_report', {'p_machine': r['mc'] if r else '*', 'p_ver': VER, 'p_kind': kind, 'p_input': r['id'] if r else None,
                                         'p_data': clean(data) if data is not None else None, 'p_imgs': None})
        except Exception:
            pass

    def poll(self, state=None):
        return self.sb.rpc('mes_agent_poll', {'p_inst': self.inst, 'p_ver': VER, 'p_ready': self.ready,
                                              'p_state': state or ('wrong' if getattr(self.pm, 'bad', None) else 'db' if not self.ready
                                                                   else self.mode if self.mode in ('on', 'dry') else 'off')})

    def hello(self):
        """PIMMES 에 처음 닿았을 때(또는 확인 결과가 바뀌었을 때) 한 번 : 무엇을 확인했는지 남긴다"""
        d = dict(self.about, bad=getattr(self.pm, 'bad', None), facts=getattr(self.pm, 'facts', None), ready=self.ready, err=getattr(self.pm, 'err', None))
        sig = json.dumps(d, ensure_ascii=False, sort_keys=True, default=str)
        if (d['facts'] or d['bad'] or d['err']) and sig != self.said:
            self.said = sig
            if d['bad']:
                self.note('일하지 않음: ' + str(d['bad']))
            self.report('hello', None, json.loads(sig))

    def bye(self):
        """끌 때 : 완료 화면이 곧바로 '직접 눌러 주세요'로 돌아가게 한다"""
        try:
            self.poll('bye')
        except Exception:
            pass

    def step(self):
        """한 번 돌기 → 다음까지 쉴 시간(초). 서버나 PIMMES 가 응답하지 않으면 아무것도 바꾸지 않는다"""
        try:
            self.ready = bool(self.pm.alive())
        except Exception as e:
            self.ready = False
            self.note('PIMMES 확인 실패', e)
        try:
            p = self.poll()
        except urllib.error.HTTPError as e:
            self.net = False
            self.note('서버에 자동 투입 기능이 아직 없음 (생기면 스스로 시작합니다)' if e.code == 404 else '서버 응답 없음: HTTP %s' % e.code)
            return EVERY_OFF
        except Exception as e:
            self.net = False
            self.note('서버 응답 없음', e)
            return EVERY_OFF
        if not isinstance(p, dict):
            self.net = False
            return EVERY_OFF
        self.net = True
        self.hello()
        if p.get('other'):                                    # 다른 PC(또는 다른 창)에서 이미 돌고 있다
            if self.mode != 'other':
                self.note('다른 곳에서 이미 돌고 있어 쉽니다')
            self.mode = 'other'
            return EVERY_OFF
        mode = p.get('mode')
        if mode != self.mode:
            self.note('설정: ' + str(mode))
        self.mode = mode if mode in ('on', 'dry') else 'off'
        ev = p.get('every')
        self.every = min(max(int(ev), EVERY_MIN), EVERY_MAX) if isinstance(ev, (int, float)) and not isinstance(ev, bool) else EVERY_DEF
        if self.mode == 'off':
            return EVERY_OFF
        rows = p.get('rows') or []
        if not self.ready or not rows:
            return self.every
        try:
            skew = float(self.pm.clock()) - float(p['now'])
        except Exception as e:
            self.ready = False
            self.note('PIMMES 시각 확인 실패', e)
            return self.every
        for r in rows:
            if self.hold.get(r['mc'], 0) > time.time():      # 방금 등록 도중에 끊긴 설비 : 조금 기다렸다가 다시 읽는다
                continue
            try:
                self.one(r, skew)
            except Down as e:                                 # PIMMES 가 멈춤 → 남은 것도 다음 번에
                self.ready = False
                self.note('PIMMES 응답 없음', e)
                break
            except Exception as e:                            # 한 설비의 문제로 다른 설비가 멈추지 않게
                self.note('처리 오류 (대기 %s)' % r.get('id'), e)
        return self.every

    def compare(self, mc, plan):
        """연습 : 넘기려던 값 과 키오스크가 실제로 넣은 값 (작업지시 · 항번 · 로트 · 등록자)"""
        try:
            cur = self.pm.current(mc) or {}
            chk = {k: [plan.get(a), cur.get(b)] for k, a, b in (('wo', 'wo', 'wo'), ('seq', 'seq', 'seq'), ('heat', 'heat', 'heat_no'), ('by', 'by', 'by'))}
            diff = [k for k, (a, b) in chk.items() if not same_value(k, a, b)]
            same = not diff
            self.note('연습 %s 키오스크가 넣은 값과 비교 → %s' % (mc, '같음' if same else '다름 ' + ', '.join(diff)))
            return {'check': chk, 'match': same}
        except Exception as e:
            return {'e': type(e).__name__ + ' ' + str(e)}

    def one(self, r, skew):
        mc, rid = r['mc'], r['id']

        def res(st, msg=None):
            return self.sb.rpc('kiosk_result', {'p_machine': mc, 'p_id': rid, 'p_status': st, 'p_msg': scrub(msg)[:300] if msg else msg})

        d = decide(self.pm, r, skew)
        if self.mode == 'dry':                                # 연습 : 넣지 않고 어떻게 할지만 남긴다
            sig = json.dumps(d, ensure_ascii=False)
            if self.told.get(rid) != sig:
                if len(self.told) > 500:
                    self.told.clear()
                self.told[rid] = sig
                self.note('연습 %s 대기 %s → %s' % (mc, rid, '투입' if d is None else d[0] + ' ' + d[1]))
                see = None
                if d is None and hasattr(self.pm, 'peek'):   # 넣는다면 넘길 값을 미리 읽어 둔다 (작업지시가 화면과 같은지, 조회가 얼마나 걸리는지도)
                    try:
                        see = self.pm.peek(mc, r['receipt_no'], r['heat_no'])
                        if len(self.plan) > 500:
                            self.plan.clear()
                        self.plan[rid] = see
                    except Exception as e:
                        see = {'e': type(e).__name__ + ' ' + str(e)}
                elif d and d[0] == 'synced' and rid in self.plan:      # 작업자가 키오스크에서 넣었다 → 프로그램이 넘기려던 값과 같은가
                    see = self.compare(mc, self.plan.pop(rid))
                self.report('dry', r, {'would': 'put' if d is None else d[0], 'why': d[1] if d else None, 'receipt_no': r['receipt_no'], 'heat_no': r['heat_no'], 'see': see})
            return
        if d:
            st, why = d
            done = res(st, why)
            if st != 'wait':
                self.note('%s 대기 %s → %s (%s)%s' % (mc, rid, st, why, '' if done else ' · 반영 안 됨'))
                self.report('skip', r, {'to': st, 'why': why, 'done': bool(done)})
            return
        if r.get('status') == 'pending' and not res('processing'):
            return                                            # 그 사이 취소됨
        try:
            key = self.pm.put(mc, r['receipt_no'], r['heat_no'])
        except Unknown as e:                                  # 들어갔는지 모름 → 처리 중으로 둔다. 다음 번에 PIMMES 를 읽어 판단
            self.hold[mc] = time.time() + HOLD_S
            self.note('%s 대기 %s 등록 도중 끊김' % (mc, rid), e)
            self.report('lost', r, {'e': str(e)})
            raise Down(str(e))
        except Down:                                          # 시작도 못 함 → 대기로 돌리고(횟수는 그대로) 다음 번에
            res('pending')
            raise
        except Refuse as e:                                   # 트랜잭션 안에서 다시 보니 넣으면 안 되는 코일
            res('manual', OUT + str(e)[:120])
            self.note('%s 대기 %s → manual (%s)' % (mc, rid, e))
            self.report('skip', r, {'to': 'manual', 'why': str(e), 'at': 'put'})
            return
        except Exception as e:                                # 등록 실패 (모두 되돌려진 상태)
            n = int(r.get('retry') or 0) + 1
            st = 'error' if n >= MAX_RETRY else 'pending'
            res(st, short(e))
            self.note('%s 대기 %s 등록 실패 %d번째 → %s' % (mc, rid, n, st), e)
            self.report('fail', r, {'n': n, 'to': st, 'e': type(e).__name__ + ' ' + str(e)})
            return
        cur = self.pm.current(mc)
        if cur and str(cur.get('receipt_no')) == str(r['receipt_no']):
            res('synced', str(key)[:60])
            self.note('%s 대기 %s 투입 완료 (%s)' % (mc, rid, key))
            self.report('put', r, {'key': str(key)})
        else:                                                 # 두 번 넣지 않도록 다시 하지 않는다
            res('error', '등록했지만 설비에 걸린 코일이 바뀌지 않음')
            self.note('%s 대기 %s 등록했지만 걸린 코일이 다름 (%s)' % (mc, rid, key))
            self.report('fail', r, {'key': str(key), 'cur': cur and cur.get('receipt_no')})


def run(agent, stop, sleep=None):
    """끌 때까지 되풀이. stop = threading.Event"""
    while not stop.is_set():
        try:
            gap = agent.step()
        except Exception as e:
            agent.note('예상하지 못한 오류', e)
            gap = EVERY_OFF
        (sleep or stop.wait)(gap)
    agent.bye()
