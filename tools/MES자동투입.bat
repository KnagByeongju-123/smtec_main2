@echo off
rem MES auto input (QR coil -> PIMMES). Keep this part ASCII. The Python part starts at the first MOD marker line.
setlocal
title MES auto input
set "MIA_SELF=%~f0"
set "PY="
for %%C in ("%~dp0venv\Scripts\python.exe" "%~dp0.venv\Scripts\python.exe") do if not defined PY if exist "%%~C" set "PY=%%~C"
if not defined PY for /f "delims=" %%P in ('py -3 -c "import sys;print(sys.executable)" 2^>nul') do if exist "%%P" set "PY=%%P"
if not defined PY for /f "delims=" %%P in ('python -c "import sys;print(sys.executable)" 2^>nul') do if exist "%%P" set "PY=%%P"
for %%V in (314 313 312 311 310 39 38) do for %%R in ("%LOCALAPPDATA%\Programs\Python" "%ProgramFiles%" "%SystemDrive%") do if not defined PY if exist "%%~R\Python%%V\python.exe" set "PY=%%~R\Python%%V\python.exe"
for %%C in ("%USERPROFILE%\anaconda3\python.exe" "%USERPROFILE%\miniconda3\python.exe" "%ProgramData%\anaconda3\python.exe") do if not defined PY if exist "%%~C" set "PY=%%~C"
if not defined PY for /f "delims=" %%Q in ('powershell -NoProfile -Command "(Get-Process python,pythonw -ErrorAction SilentlyContinue).Path" 2^>nul') do if not defined PY if exist "%%~dpQpython.exe" set "PY=%%~dpQpython.exe"
if not defined PY goto nopy
"%PY%" -X utf8 -c "import os,re,sys,types;s=open(os.environ['MIA_SELF'],encoding='utf-8').read();p=re.split(r'\n#==MOD (\w+)==#\n',s)[1:];m=dict(zip(p[0::2],p[1::2]));[(sys.modules.__setitem__(n,types.ModuleType(n)),exec(compile(m[n],n+'.py','exec'),sys.modules[n].__dict__)) for n in m if n not in ['main']];exec(compile(m['main'],'main.py','exec'),{'__name__':'__main__'})"
if "%ERRORLEVEL%"=="3" exit /b 0
goto fin
:nopy
echo.
echo   Python was not found on this PC.
echo   Run this file on the PC that has the MES sync program (mes_monitor).
:fin
echo.
if not defined MIA_QUIET pause
exit /b
#==MOD core==#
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
#==MOD login==#
# -*- coding: utf-8 -*-
# ======================================================================================
#  MES 자동 투입 — 이 PC 에 있는 동기화 프로그램(mes_monitor*.py)에서 PIMMES 접속 정보를 읽는다
#   접속 정보(주소·계정·비밀번호)는 이 PC 의 그 파일에만 있다. 저장소에도 서버에도 두지 않고, 기록에도 적지 않는다.
#   프로그램을 실행하지 않고 글자만 따라가 값을 계산한다 (tools/MES연동확인.bat 에서 실제 PC 로 확인된 부분을 그대로 옮김)
# ======================================================================================
import ast, base64, collections, configparser, glob, json, os, re, subprocess, time
from urllib.parse import quote

WIN = os.name == 'nt'
HERE = os.getcwd()          # 실행 파일이 있는 폴더 (main 에서 바꾼다)
SECRET = set()              # 기록에서 지울 값 (계정, 비밀번호, 주소)

def read(p):
    with open(p, 'rb') as f: b = f.read()
    for e in ('utf-8-sig', 'cp949'):
        try: return b.decode(e).replace('\r\n', '\n')
        except UnicodeDecodeError: pass
    return b.decode('utf-8', 'replace').replace('\r\n', '\n')

def procs():
    """실행 중인 파이썬 [(실행파일, 명령줄)]"""
    if not WIN: return []
    ps = ("[Console]::OutputEncoding=[Text.Encoding]::UTF8; Get-CimInstance Win32_Process | "
          "Where-Object { $_.Name -match '^(py|mes)' } | Select-Object ExecutablePath,CommandLine | ConvertTo-Json -Compress")
    try:
        o = subprocess.run(['powershell', '-NoProfile', '-NonInteractive', '-Command', ps], capture_output=True, timeout=25)
        j = json.loads(o.stdout.decode('utf-8', 'replace').strip() or '[]')
        return [(x.get('ExecutablePath') or '', x.get('CommandLine') or '') for x in (j if isinstance(j, list) else [j])]
    except Exception:
        return []

def cmd_scripts(cmd):
    return [a or b for a, b in re.findall(r'"([^"]+\.pyw?)"|([^\s"]+\.pyw?)(?=\s|$)', cmd, re.I)]

SKIP = {'windows', 'program files', 'program files (x86)', 'programdata', 'system volume information', 'node_modules',
        'appdata', '__pycache__', 'site-packages', 'perflogs', 'recovery', 'windows.old', 'proc', 'sys'}
IS_MON = re.compile(r'mes_?monitor.*\.pyw?$', re.I)

def drives():
    if not WIN: return []
    try:
        import ctypes
        return [d + ':\\' for d in 'CDEFGH' if ctypes.windll.kernel32.GetDriveTypeW(d + ':\\') == 3]   # 내장 디스크만
    except Exception:
        return ['C:\\']

def search(limit=40):
    """가까운 폴더부터 차례로 찾는다"""
    home, od = os.path.expanduser('~'), os.environ.get('OneDrive') or ''
    roots = [HERE] + [os.path.join(b, s) for b in (home, od) if b for s in ('Desktop', '바탕 화면', 'Documents', '문서', 'Downloads', '')] + drives()
    que, seen, hit, t, first = collections.deque((r, 0) for r in roots if os.path.isdir(r)), set(), [], time.time(), 0
    while que and time.time() - t < limit and not (hit and time.time() - first > 8):
        d, dep = que.popleft()
        k = os.path.normcase(os.path.realpath(d))
        if k in seen: continue
        seen.add(k)
        try: es = list(os.scandir(d))
        except OSError: continue
        for e in es:
            try:
                if e.is_dir(follow_symlinks=False):
                    if dep < 6 and e.name.lower() not in SKIP and e.name[:1] not in '.$': que.append((e.path, dep + 1))
                elif IS_MON.search(e.name) and e.path not in hit: hit.append(e.path); first = first or time.time()
            except OSError: pass
    return hit

def active(p):
    """그 폴더에서 가장 최근에 바뀐 파일의 시각 — 돌고 있는 프로그램은 기록 파일을 계속 쓴다"""
    d, t = os.path.dirname(p), [os.path.getmtime(p)]
    for f in os.listdir(d):
        if not f.startswith(('MES연동확인', 'MES자동투입')):
            try: t.append(os.path.getmtime(os.path.join(d, f)))
            except OSError: pass
    return max(t)

def pick(run):
    """(고른 파일, 찾은 파일 모두)"""
    live = [os.path.abspath(p) for _, c in run for p in cmd_scripts(c) if IS_MON.search(p) and os.path.isabs(p) and os.path.isfile(p)]
    if live: return live[0], list(dict.fromkeys(live))
    here = [os.path.join(HERE, f) for f in sorted(os.listdir(HERE)) if IS_MON.search(f)]
    hit = here or search()
    exact = [p for p in hit if os.path.basename(p).lower() in ('mes_monitor.py', 'mes_monitor.pyw')] or hit
    return (max(exact, key=active) if exact else None), hit

def callname(n):
    f = n.func
    return f.attr if isinstance(f, ast.Attribute) else f.id if isinstance(f, ast.Name) else ''

class Unk(Exception): pass
class Box(dict): pass          # 클래스에 적힌 설정값

class Ev:
    def __init__(s, src, base, seen=()):
        s.base, s.g, s.env, s.mods, s.seen, s.deep = base, {}, dict(os.environ), {}, seen, 0
        s.tree = ast.parse(src)
        s.funcs = {n.name: n for n in ast.walk(s.tree) if isinstance(n, ast.FunctionDef)}
        s.batenv()
        for n in ast.walk(s.tree):
            if isinstance(n, ast.Import):
                for a in n.names: s.mods[a.asname or a.name] = a.name
            elif isinstance(n, ast.ImportFrom):
                for a in n.names: s.mods[a.asname or a.name] = (n.module or '') + '.' + a.name
        s.run(s.tree.body, s.g)
    def batenv(s):
        """프로그램을 켜는 배치 파일에서 정한 환경 값"""
        try: fs = [f for f in os.listdir(s.base) if f.lower().endswith(('.bat', '.cmd'))]
        except OSError: fs = []
        for f in fs:
            p = os.path.join(s.base, f)
            if os.path.getsize(p) > 30000: continue
            t = read(p)
            if '.py' in t:
                for k, v in re.findall(r'(?im)^\s*@?set\s+"?(\w+)=([^"\n]*)', t): s.env.setdefault(k, v.strip())
    def module(s, name):
        """같은 폴더의 설정 모듈(config.py 등)에 적힌 값"""
        p = os.path.join(s.base, *name.split('.')) + '.py'
        if name in s.seen or len(s.seen) > 6 or not os.path.isfile(p) or os.path.getsize(p) > 1500000: raise Unk(name)
        e = Ev(read(p), s.base, (*s.seen, name)); s.env.update({k: v for k, v in e.env.items() if k not in s.env}); return Box(e.g)
    def path(s, p): return p if os.path.isabs(str(p)) else os.path.join(s.base, str(p))
    def put(s, t, v, env):
        if isinstance(t, ast.Name): env[t.id] = v
        elif isinstance(t, (ast.Tuple, ast.List)):
            for a, b in zip(t.elts, v): s.put(a, b, env)
        elif isinstance(t, ast.Subscript):
            s.ev(t.value, env)[s.ev(t.slice, env)] = v
        elif isinstance(t, ast.Attribute):
            try: s.ev(t.value, env)[t.attr] = v
            except Exception: env['.' + t.attr] = v       # self.user = …
    def run(s, body, env):
        for n in body:
            try:
                if isinstance(n, ast.Assign):
                    v = s.ev(n.value, env)
                    for t in n.targets: s.put(t, v, env)
                elif isinstance(n, ast.AnnAssign) and n.value is not None: s.put(n.target, s.ev(n.value, env), env)
                elif isinstance(n, ast.Expr) and isinstance(n.value, ast.Call): s.ev(n.value, env)
                elif isinstance(n, ast.Import):
                    for a in n.names: env[a.asname or a.name.split('.')[0]] = s.module(a.name)
                elif isinstance(n, ast.ImportFrom):
                    m = s.module(n.module or '')
                    for a in n.names:
                        if a.name == '*': env.update(m)
                        elif a.name in m: env[a.asname or a.name] = m[a.name]
                elif isinstance(n, ast.ClassDef):
                    c = Box(); s.run(n.body, c); env[n.name] = c
                    for m in n.body:
                        if isinstance(m, ast.FunctionDef) and m.name == '__init__': s.run(m.body, env)
                elif isinstance(n, (ast.If, ast.Try, ast.With, ast.For, ast.While)):
                    for w in getattr(n, 'items', []):                      # with open(…) as f
                        if w.optional_vars is not None: s.put(w.optional_vars, s.ev(w.context_expr, env), env)
                    s.run(n.body, env)
                    for alt in [getattr(n, 'orelse', [])] + [h.body for h in getattr(n, 'handlers', [])]:
                        e2 = dict(env); s.run(alt, e2)
                        for k, v in e2.items(): env.setdefault(k, v)
            except Exception: pass
    def name(s, n):
        if isinstance(n, ast.Name): return s.mods.get(n.id, n.id)
        if isinstance(n, ast.Attribute): return s.name(n.value) + '.' + n.attr
        return '?'
    def ev(s, n, env):
        if isinstance(n, ast.Constant): return n.value
        if isinstance(n, ast.Name):
            for e in (env, s.g):
                if n.id in e: return e[n.id]
            if n.id == '__file__': return os.path.join(s.base, 'mes_monitor.py')
            raise Unk(n.id)
        if isinstance(n, ast.JoinedStr):
            return ''.join(str(s.ev(p.value if isinstance(p, ast.FormattedValue) else p, env)) for p in n.values)
        if isinstance(n, ast.BinOp):
            a, b = s.ev(n.left, env), s.ev(n.right, env)
            if isinstance(n.op, ast.Add): return a + b
            if isinstance(n.op, ast.Mod): return a % b
            if isinstance(n.op, ast.Div): return os.path.join(str(a), str(b))
            raise Unk('op')
        if isinstance(n, ast.Dict):
            o = {}
            for k, v in zip(n.keys, n.values):
                try:
                    if k is None: o.update(s.ev(v, env))
                    else: o[s.ev(k, env)] = s.ev(v, env)
                except Unk: pass
            return o
        if isinstance(n, ast.List): return [s.ev(x, env) for x in n.elts]
        if isinstance(n, ast.Tuple): return tuple(s.ev(x, env) for x in n.elts)
        if isinstance(n, ast.Subscript):
            if s.name(n.value) == 'os.environ': return s.env[s.ev(n.slice, env)]
            return s.ev(n.value, env)[s.ev(n.slice, env)]
        if isinstance(n, ast.Attribute):
            try: o = s.ev(n.value, env)
            except Unk: o = None
            if isinstance(o, dict) and n.attr in o: return o[n.attr]
            for e in (env, s.g):
                if '.' + n.attr in e: return e['.' + n.attr]
                if isinstance(n.value, ast.Name) and n.value.id in ('self', 'cls') and n.attr in e: return e[n.attr]
            if n.attr == 'parent' and isinstance(o, str): return os.path.dirname(o)
            raise Unk(n.attr)
        if isinstance(n, ast.BoolOp):
            for v in n.values:
                try:
                    x = s.ev(v, env)
                    if x or isinstance(n.op, ast.And): return x
                except (Unk, KeyError): pass
            raise Unk('bool')
        if isinstance(n, ast.IfExp):
            try: return s.ev(n.body, env)
            except Unk: return s.ev(n.orelse, env)
        if isinstance(n, ast.Call): return s.call(n, env)
        raise Unk(type(n).__name__)
    def call(s, n, env):
        f = s.name(n.func)
        a = [s.ev(x, env) for x in n.args if not isinstance(x, ast.Starred)]
        k = {x.arg: s.ev(x.value, env) for x in n.keywords if x.arg}
        last = f.split('.')[-1]
        if f in ('os.environ.get', 'os.getenv'): return s.env.get(a[0], a[1] if len(a) > 1 else k.get('default'))
        if last == 'load_dotenv': return s.dotenv(a[0] if a else '.env')
        if last == 'makedsn':
            v = dict(zip(('host', 'port', 'sid', 'service_name'), a)); v.update(k); return mkdsn(v)
        if f in ('json.load', 'json.loads'): return json.loads(a[0])
        if last in ('open', 'read_text'):
            p = s.path(a[0] if a else s.ev(n.func.value, env))
            if not os.path.isfile(p) or os.path.getsize(p) > 1000000: raise Unk(p)          # 설정 파일만. 큰 기록 파일은 읽지 않는다
            return read(p)
        if last in s.funcs and f in (last, 'self.' + last, 'cls.' + last) and s.deep < 5:      # 설정을 돌려주는 함수
            fn, e2 = s.funcs[last], {}
            ps = [x.arg for x in fn.args.posonlyargs + fn.args.args]
            for x, d in zip(ps[len(ps) - len(fn.args.defaults):], fn.args.defaults):
                try: e2[x] = s.ev(d, env)
                except Exception: pass
            e2.update(zip([x for x in ps if x not in ('self', 'cls')], a)); e2.update(k)
            s.deep += 1
            try:
                s.run(fn.body, e2)
                for r in ast.walk(fn):
                    if isinstance(r, ast.Return) and r.value is not None:
                        try: return s.ev(r.value, e2)
                        except Exception: pass
            finally: s.deep -= 1
            raise Unk(last)
        if last == 'ConfigParser': return configparser.ConfigParser(interpolation=None)
        if f in ('str', 'int', 'dict'): return {'str': str, 'int': int, 'dict': lambda *z, **y: dict(*z, **y)}[f](*a, **k)
        if last in ('Path', 'abspath', 'realpath', 'resolve', 'expanduser'):
            return os.path.expanduser(str(a[0] if a else s.ev(n.func.value, env)))
        if f == 'os.path.join': return os.path.join(*map(str, a))
        if f == 'os.path.dirname': return os.path.dirname(a[0])
        if f == 'os.getcwd': return s.base
        if last == 'b64decode': return base64.b64decode(a[0])
        if isinstance(n.func, ast.Attribute):
            o = s.ev(n.func.value, env)
            if isinstance(o, configparser.ConfigParser):
                if last == 'read':
                    for p in (a[0] if isinstance(a[0], list) else [a[0]]): o.read_string(read(s.path(p)))
                    return o
                if last in ('get', 'getint'):
                    v = o.get(a[0], a[1], fallback=k.get('fallback')); return v
            if isinstance(o, (dict, configparser.SectionProxy)) and last == 'get': return o.get(a[0], a[1] if len(a) > 1 else None)
            if isinstance(o, str) and last in ('strip', 'format', 'replace', 'upper', 'lower', 'read', 'rstrip'):
                return o if last == 'read' else getattr(o, last)(*a, **k)
            if isinstance(o, bytes) and last == 'decode': return o.decode(*a)
        raise Unk(f)
    def dotenv(s, p):
        for l in read(s.path(p)).split('\n'):
            m = re.match(r'\s*(?:export\s+)?([A-Za-z_]\w*)\s*=\s*(.*?)\s*$', l)
            if m: s.env.setdefault(m.group(1), m.group(2).strip('\'"'))
        return True
    def calls(s, names):
        """함수 호출과 그 함수 안에서 보이는 값"""
        out = []
        def walk(n, chain):
            if isinstance(n, (ast.FunctionDef, ast.AsyncFunctionDef)): chain = chain + [n]
            if isinstance(n, ast.Call) and callname(n) in names: out.append((n, chain))
            for c in ast.iter_child_nodes(n): walk(c, chain)
        walk(s.tree, [])
        for n, chain in out:
            env = {}
            for fn in chain:
                ar = fn.args; ps = ar.posonlyargs + ar.args
                for p, d in list(zip(ps[len(ps) - len(ar.defaults):], ar.defaults)) + [(p, d) for p, d in zip(ar.kwonlyargs, ar.kw_defaults) if d]:
                    try: env[p.arg] = s.ev(d, env)
                    except Exception: pass
                s.run(fn.body, env)
            yield n, env

def mkdsn(v):
    if v.get('dsn'): return str(v['dsn'])
    if not v.get('host'): return ''
    for x in ('host', 'service_name', 'sid'):
        if v.get(x): SECRET.add(str(v[x]))
    port = v.get('port') or 1521
    if v.get('sid') and not v.get('service_name'):
        return f"(DESCRIPTION=(ADDRESS=(PROTOCOL=TCP)(HOST={v['host']})(PORT={port}))(CONNECT_DATA=(SID={v['sid']})))"
    return f"{v['host']}:{port}/{v.get('service_name') or ''}"

def split_dsn(d):
    for x in re.findall(r'HOST\s*=\s*([^)\s]+)|(?:SID|SERVICE_NAME)\s*=\s*([^)\s]+)', d, re.I): SECRET.update(y for y in x if y)
    m = re.match(r'^(?://)?([^:/()]+)(?::(\d+))?(?:/(.+))?$', d)
    if m: SECRET.update(x for x in (m.group(1), (m.group(3) or '').split(':')[0]) if x)
    SECRET.add(d)

def find_login(src, base):
    """소스에서 오라클 접속 정보 → ([{user,password,dsn}], init_oracle_client 인자 또는 None)"""
    ev, got, init = Ev(src, base), [], None
    for n, env in ev.calls({'connect', 'create_pool', 'SessionPool', 'create_engine'}):
        try:
            mod = ev.name(n.func).lower()
            a, k = [], {}
            for x in n.args: a.append(ev.ev(x, env))
            for x in n.keywords:
                if x.arg: k[x.arg] = ev.ev(x.value, env)
                else: k.update(ev.ev(x.value, env))
        except Exception: continue
        if a and isinstance(a[0], str):
            m = re.match(r'oracle(?:\+\w+)?://([^:]+):([^@]+)@([^/:]+)(?::(\d+))?/(?:\?service_name=)?(\w+)', a[0])
            if m:
                from urllib.parse import unquote
                k, a = {'user': unquote(m.group(1)), 'password': unquote(m.group(2)), 'host': m.group(3), 'port': m.group(4), 'service_name': m.group(5)}, []
            elif len(a) == 1 and re.match(r'^[^/\s]+/[^@]+@.+$', a[0]):
                u, r = a[0].split('/', 1); p, d = r.rsplit('@', 1); k, a = {'user': u, 'password': p, 'dsn': d}, []
        k = {str(x).lower(): y for x, y in k.items()}
        for nm, v in zip(('user', 'password', 'dsn'), a): k.setdefault(nm, v)
        if not (k.get('user') and k.get('password')) or not re.search('oracle|ora|\\?|pool|engine|db', mod): continue
        d = mkdsn(k)
        if not d: continue
        for x in (str(k['user']), str(k['password'])):
            SECRET.update((x, x[::-1], base64.b64encode(x.encode()).decode(), x.encode().hex(), quote(x, safe='')))      # 뒤집거나 바꿔 적은 꼴도 지운다
        split_dsn(d)
        c = {'user': str(k['user']), 'password': str(k['password']), 'dsn': d}
        if c not in got: got.append(c)
    for n, env in ev.calls({'init_oracle_client'}):
        init = init or {}
        try: init.update({x.arg: ev.ev(x.value, env) for x in n.keywords if x.arg})
        except Exception: pass
    return got, init

def clients(src, base):
    """오라클 클라이언트 폴더 후보: 프로그램에 적힌 위치부터, 없으면 흔한 위치"""
    pats = [x.replace('\\\\', '\\') for x in re.findall(r'''['"]([^'"\n]*(?:instant_?client|oraclient)[^'"\n]*)['"]''', src, re.I)]
    pats += [d + x for d in ('C:\\', 'D:\\') for x in ('oracle\\instantclient*', 'instantclient*', 'oracle\\*\\instantclient*')] if WIN else []
    pats += ['instantclient*'] + [os.path.join(os.environ[k], 'bin') for k in ('ORACLE_HOME',) if os.environ.get(k)]
    out = []
    for x in pats:
        x = x if os.path.isabs(x) else os.path.join(base, x)
        out += [d for d in sorted(glob.glob(x), reverse=True) if os.path.isdir(d) and d not in out]
    return out
#==MOD pimmes==#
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
#==MOD main==#
# -*- coding: utf-8 -*-
# ======================================================================================
#  MES 자동 투입 — 실행 부분 (창 · 접속 준비 · 중복 실행 방지 · 자동 시작 · 기록 파일)
#   과장님 PC(동기화 프로그램이 있는 PC)에서 tools/MES자동투입.bat 을 더블클릭하면 이 부분이 돈다.
#   켜고 끄기는 서버 설정(kv_store 의 mes_input_link_v1)으로 한다. 설정이 없으면 아무것도 넣지 않고 기다린다.
# ======================================================================================
import datetime, glob, os, platform, re, shutil, subprocess, sys, threading, time, uuid
import core, login, pimmes
from core import Agent, Sb, EVERY_OFF
from pimmes import Pimmes

URL = 'https://omngtyewdaqpphnzeate.supabase.co'
KEY = 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6Im9tbmd0eWV3ZGFxcHBobnplYXRlIiwicm9sZSI6ImFub24iLCJpYXQiOjE3NzQ4ODk4ODksImV4cCI6MjA5MDQ2NTg4OX0.Zxur3t02JHtOcXforCMSwO3i2mMaf5sViE0tXXUC0-s'   # 앱 화면에도 들어 있는 공개 열쇠 (서버 함수 호출용)
# 한 파일(tools/MES자동투입.bat)로 묶였을 때 그 파일을 실행하는 한 줄. build.py 가 배치 머리에 그대로 넣는다
#  (큰따옴표·퍼센트·꺾쇠(^)·느낌표 없이 적는다 : 명령 창(cmd)의 설정에 따라 달리 읽힐 수 있는 글자들)
BOOT = ("import os,re,sys,types;s=open(os.environ['MIA_SELF'],encoding='utf-8').read();p=re.split(r'\\n#==MOD (\\w+)==#\\n',s)[1:];m=dict(zip(p[0::2],p[1::2]));"
        "[(sys.modules.__setitem__(n,types.ModuleType(n)),exec(compile(m[n],n+'.py','exec'),sys.modules[n].__dict__)) for n in m if n not in ['main']];"
        "exec(compile(m['main'],'main.py','exec'),{'__name__':'__main__'})")
NAME = 'MES자동투입'
WIN = os.name == 'nt'
SELF = os.environ.get('MIA_SELF') or ''
HOME = os.path.join(os.environ.get('LOCALAPPDATA') or os.path.expanduser('~'), 'MesAutoInput')     # 설치 번호 · 기록 · 자동 시작용 사본
STARTUP = os.path.join(os.environ.get('APPDATA') or '', 'Microsoft', 'Windows', 'Start Menu', 'Programs', 'Startup', 'mes_auto_input.bat')
MODE_KO = {'on': '켜짐', 'dry': '연습 (넣지 않고 기록만)', 'off': '꺼짐 (서버에서 켜면 시작합니다)', 'other': '다른 PC 나 다른 창에서 이미 돌고 있어 쉽니다'}


class Out:
    """창과 기록 파일에 같은 줄을 남긴다. 같은 줄이 되풀이되면 10분에 한 번만"""
    def __init__(self, folder):
        self.folder, self.last, self.at, self.lock = folder, None, 0, threading.Lock()

    def __call__(self, text, quiet=False):
        text = core.scrub(text)
        with self.lock:
            now = time.time()
            if text == self.last and now - self.at < 600:
                return
            self.last, self.at = text, now
            line = datetime.datetime.now().strftime('%H:%M:%S') + '  ' + text
            if not quiet:
                try:
                    print('  ' + line, flush=True)
                except Exception:
                    pass
            try:
                os.makedirs(self.folder, exist_ok=True)
                with open(os.path.join(self.folder, datetime.date.today().strftime('%Y-%m-%d') + '.txt'), 'a', encoding='utf-8') as f:
                    f.write(line + '\n')
                old = sorted(glob.glob(os.path.join(self.folder, '????-??-??.txt')))[:-30]
                for p in old:
                    os.remove(p)
            except OSError:
                pass


def say(t=''):
    try:
        print(t, flush=True)
    except Exception:
        pass


def inst_id():
    p = os.path.join(HOME, 'inst.txt')
    try:
        v = open(p, encoding='ascii').read().strip()
        if re.fullmatch(r'[0-9a-f]{12}', v):
            return v
    except (OSError, ValueError):
        pass
    v = uuid.uuid4().hex[:12]
    try:
        os.makedirs(HOME, exist_ok=True)
        with open(p, 'w', encoding='ascii') as f:
            f.write(v)
    except OSError:
        pass
    return v


# ── 한 대에서 한 번만 ───────────────────────────────────────────────────────
def lock_file(f):
    """파일 잠금 (프로그램이 죽으면 운영체제가 풀어 준다) → 잡았으면 True"""
    try:
        if WIN:
            import msvcrt
            f.seek(0)
            msvcrt.locking(f.fileno(), msvcrt.LK_NBLCK, 1)
        else:
            import fcntl
            fcntl.flock(f.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
        return True
    except OSError:
        return False


TOOK = threading.Event()        # 새 판에게 자리를 내주고 꺼지는 중


def hold(stop):
    """이 PC 에서 하나만 돌게 한다. 이미 도는 것이 있으면 꺼 달라는 쪽지를 남기고, 그것이 꺼지면 자리를 이어받는다 → 잠근 파일"""
    os.makedirs(HOME, exist_ok=True)
    note, me = os.path.join(HOME, 'quit.txt'), '%d %s' % (os.getpid(), uuid.uuid4().hex[:8])
    f = open(os.path.join(HOME, 'run.lock'), 'a+')
    t0, told = time.time(), 0
    while not lock_file(f):
        if not told:
            say('  이미 실행 중인 창을 닫고 이어받습니다 ...')
            told = 1
        elif told == 1 and time.time() - t0 > 45:
            say('  아직 닫히지 않았습니다. 먼저 켜져 있던 "MES 자동 투입" 창을 직접 닫아 주세요. (닫히면 바로 시작합니다)')
            told = 2
        try:
            with open(note, 'w', encoding='ascii') as q:
                q.write(me)
        except OSError:
            pass
        time.sleep(1)
    try:
        os.remove(note)
    except OSError:
        pass

    def watch():                               # 새 판이 실행되면 스스로 꺼진다
        while not stop.wait(1):
            try:
                if open(note, encoding='ascii').read().strip() != me:
                    TOOK.set()
                    stop.set()
            except OSError:
                pass
    threading.Thread(target=watch, daemon=True).start()
    return f


# ── PC 를 켤 때 자동으로 시작 ───────────────────────────────────────────────
def installed():
    return os.path.join(HOME, 'mes_auto_input.bat')


def autostart(on):
    """시작프로그램에 등록(해제). 사본을 고정된 자리에 두고 그것을 켠다 (내려받은 파일을 옮기거나 지워도 되게)"""
    if not on:
        for p in (STARTUP, installed()):
            try:
                os.remove(p)
            except OSError:
                pass
        return True
    try:
        os.makedirs(HOME, exist_ok=True)
        if os.path.normcase(os.path.abspath(SELF)) != os.path.normcase(installed()):
            tmp = installed() + '.new'
            shutil.copyfile(SELF, tmp)
            os.replace(tmp, installed())
        os.makedirs(os.path.dirname(STARTUP), exist_ok=True)
        with open(STARTUP, 'w', encoding='ascii', newline='\r\n') as f:       # 한글 없이 적는다 (PC 설정에 따라 글자가 깨지지 않게)
            f.write('@echo off\nrem MES auto input - start at logon (minimized). Delete this file to stop starting it automatically.\n'
                    'cd /d "%LOCALAPPDATA%\\MesAutoInput" 2>nul || exit /b\n'
                    'if exist mes_auto_input.bat start "MES" /min cmd /c mes_auto_input.bat\n')
        return True
    except OSError:
        return False


def ask_yes(wait=90):
    """Y/N 을 묻는다 (기본 예). 기다려도 답이 없으면 None → 이번에는 넘어가고 다음에 다시 묻는다"""
    try:
        import msvcrt
    except ImportError:
        try:
            return input().strip().lower() in ('', 'y', 'yes', 'ㅛ', '예')
        except (EOFError, KeyboardInterrupt):
            return None
    while msvcrt.kbhit():                      # 묻기 전에 눌러 둔 키는 버린다 (찾는 동안 누른 Enter 가 '예'가 되지 않게)
        msvcrt.getwch()
    end = time.time() + wait
    while time.time() < end:
        if msvcrt.kbhit():
            ch = msvcrt.getwch().lower()
            if ch in ('y', 'ㅛ', '\r', '\n'):
                return True
            if ch in ('n', 'ㅜ'):
                return False
        time.sleep(0.1)
    return None


def setup_autostart(out):
    """처음 한 번 묻는다. 이미 등록돼 있으면 사본만 새 판으로 바꾼다"""
    if not (WIN and SELF and os.path.isfile(SELF) and os.environ.get('LOCALAPPDATA') and os.environ.get('APPDATA')) or os.environ.get('MIA_ONCE'):
        return
    flag = os.path.join(HOME, 'autostart.txt')
    try:
        ans = open(flag, encoding='ascii').read().strip()
    except OSError:
        ans = ''
    if ans == 'no':
        return
    if ans == 'yes':
        if os.path.normcase(os.path.abspath(SELF)) != os.path.normcase(installed()):
            try:
                same = open(SELF, 'rb').read() == open(installed(), 'rb').read()
            except OSError:
                same = False
            if not same and autostart(True):
                out('자동 시작용 사본을 새 판으로 바꿈')
        return
    say()
    say('  PC 를 켤 때마다 이 프로그램을 자동으로 시작할까요?  (권장: 예)')
    say('    Y = 예,  N = 아니오   (키 하나만 누르세요. 90초 동안 누르지 않으면 이번에는 등록하지 않고 시작합니다)')
    yes = ask_yes()
    if yes is None:
        say('    → 이번에는 등록하지 않고 시작합니다. 다음에 실행할 때 다시 묻습니다.')
        say()
        return
    done = autostart(True) if yes else True
    try:
        os.makedirs(HOME, exist_ok=True)
        with open(flag, 'w', encoding='ascii') as f:
            f.write('yes' if yes and done else 'no')
    except OSError:
        pass
    say('    → ' + ('등록했습니다. 다음부터는 PC 를 켜면 작은 창으로 알아서 시작합니다.' if yes and done else
                  '등록하지 못했습니다. 필요할 때 이 파일을 직접 실행해 주세요.' if yes else '등록하지 않았습니다. 필요할 때 이 파일을 직접 실행해 주세요.'))
    say()


# ── PIMMES 접속 준비 ────────────────────────────────────────────────────────
def find_program(out):
    """이 PC 의 동기화 프로그램(mes_monitor*.py) → (경로, 내용)"""
    memo = os.path.join(HOME, 'found.txt')
    try:
        p = open(memo, encoding='utf-8').read().strip()
    except OSError:
        p = ''
    if not (p and os.path.isfile(p)):
        say('  동기화 프로그램(mes_monitor)을 찾는 중 ... 최대 1분')
        login.HERE = os.path.dirname(os.path.abspath(SELF)) if SELF else os.getcwd()
        p, _ = login.pick(login.procs())
        if not p:
            say('  찾지 못했습니다. mes_monitor 파일을 이 창으로 끌어다 놓고 Enter 를 누르세요. (없으면 그냥 Enter)')
            try:
                x = input('    > ').strip().strip('"').strip("'")
            except (EOFError, KeyboardInterrupt):
                x = ''
            p = os.path.abspath(x) if x and os.path.isfile(x) else None
        if p:
            try:
                os.makedirs(HOME, exist_ok=True)
                with open(memo, 'w', encoding='utf-8') as f:
                    f.write(p)
            except OSError:
                pass
    if not p:
        return None, None
    out('동기화 프로그램: ' + os.path.basename(p), quiet=True)
    return p, login.read(p)


def driver():
    try:
        import oracledb as D
    except ImportError:
        try:
            import cx_Oracle as D
        except ImportError:
            return None
    return D


def has_driver(exe):
    try:
        return subprocess.run([exe, '-c', "import importlib.util as i,sys;sys.exit(0 if i.find_spec('oracledb') or i.find_spec('cx_Oracle') else 1)"],
                              capture_output=True, timeout=20).returncode == 0
    except Exception:
        return False


def reexec(path):
    """이 파이썬에 오라클 드라이버가 없으면, 드라이버가 있는 파이썬(동기화 프로그램이 쓰는 것)으로 바꿔 실행 → 그 종료 값 (못 바꾸면 None)"""
    if os.environ.get('MIA_RE') or not (WIN and SELF):
        return None
    d = os.path.dirname(path) if path else os.getcwd()
    cs = [re.sub('pythonw.exe$', 'python.exe', e, flags=re.I) for e, _ in login.procs() if e.lower().endswith(('python.exe', 'pythonw.exe'))]
    cs += [os.path.join(d, v, 'Scripts', 'python.exe') for v in ('venv', '.venv', 'env')]
    try:
        o = subprocess.run(['py', '-0p'], capture_output=True, timeout=15).stdout.decode('cp949', 'replace')
        cs += re.findall(r'([A-Za-z]:\\[^\r\n]*python\.exe)', o)
    except Exception:
        pass
    for e in dict.fromkeys(cs):
        if os.path.isfile(e) and os.path.normcase(e) != os.path.normcase(sys.executable) and has_driver(e):
            return subprocess.call([e, '-X', 'utf8', '-c', BOOT], env=dict(os.environ, MIA_RE='1'))
    return None


def thick(D, init, homes):
    """오라클 클라이언트 준비 (11g 는 이 방식이라야 붙는다). 프로그램에 적힌 값 → 찾은 폴더 → 기본 위치 차례로"""
    for k in ([init] if init else []) + [{'lib_dir': d} for d in homes] + [{}]:
        try:
            D.init_oracle_client(**k)
            return True
        except Exception:
            pass
    return False


def connector(D, logins):
    """접속 함수. 거부된 계정은 다시 해 보지 않는다 (되풀이하면 계정이 잠긴다)"""
    st = {'i': None, 'deny': set()}

    def connect():
        if st['i'] is not None:
            return D.connect(**logins[st['i']])
        last = None
        for i, a in enumerate(logins):
            if i in st['deny']:
                continue
            try:
                c = D.connect(**a)
                st['i'] = i
                return c
            except Exception as e:
                if pimmes.DENY.search(str(e)):
                    st['deny'].add(i)
                    last = last or e
                else:
                    last = e
        if len(st['deny']) == len(logins):
            raise RuntimeError('ORA-01017: 접속 계정이 모두 거부됨')
        raise last or RuntimeError('접속 정보 없음')
    return connect


def versions(D):
    v = {'ver': core.VER, 'py': platform.python_version(), 'os': platform.system() + ' ' + platform.release(), 'drv': D.__name__ + ' ' + str(getattr(D, '__version__', ''))}
    try:
        v['thin'] = bool(D.is_thin_mode())
    except Exception:
        pass
    try:
        v['client'] = '.'.join(map(str, D.clientversion()[:2]))
    except Exception:
        pass
    return v


def on_close(fn):
    """창을 닫을 때(X) 도 꺼짐을 알리게 한다"""
    if not WIN:
        return None
    try:
        import ctypes
        H = ctypes.WINFUNCTYPE(ctypes.c_int, ctypes.c_uint)

        def handler(kind):
            if kind in (2, 5, 6):          # 창 닫기 · 로그오프 · PC 끄기 : 꺼짐을 알리고 곧바로 끝낸다 (그 뒤에 다시 '켜짐'을 알리지 않게)
                try:
                    fn()
                finally:
                    os._exit(0)
            return 0
        h = H(handler)
        ctypes.windll.kernel32.SetConsoleCtrlHandler(h, 1)
        return h                             # 살아 있어야 한다
    except Exception:
        return None


def no_select():
    """창 안을 마우스로 누르면(글자 선택 상태) 화면에 쓰는 순간 프로그램이 멈춘다 → 이 창에서는 그 기능을 끈다"""
    if not WIN:
        return
    try:
        import ctypes
        k = ctypes.WinDLL('kernel32')            # 따로 연다 (아래에서 돌려받는 값의 모양을 바꾸는 것이 다른 곳에 번지지 않게)
        k.GetStdHandle.restype = ctypes.c_void_p
        h = k.GetStdHandle(ctypes.c_ulong(-10 & 0xFFFFFFFF))          # 입력 쪽 손잡이
        m = ctypes.c_ulong()
        if h and k.GetConsoleMode(ctypes.c_void_p(h), ctypes.byref(m)):
            k.SetConsoleMode(ctypes.c_void_p(h), ctypes.c_ulong((m.value & ~0x0040) | 0x0080))   # 빠른 편집 끔
    except Exception:
        pass


def main():
    if WIN:
        try:
            import ctypes
            ctypes.windll.kernel32.SetConsoleTitleW('MES 자동 투입 - 닫지 마세요')
        except Exception:
            pass
        no_select()
    say()
    say('  MES 자동 투입 v%s   (QR 로 찍은 코일을 MES 에 자동으로 투입합니다)' % core.VER)
    say('  이 창을 닫으면 자동 투입이 멈춥니다. 닫지 말고 최소화해 두세요.')
    say()
    out = Out(os.path.join(HOME, 'log'))
    stop = threading.Event()
    lock = hold(stop)
    path, src = find_program(out)
    D = driver()
    if D is None:
        lock.close()
        code = reexec(path)
        if code is not None:
            return code
        say('  이 PC 의 파이썬에 오라클 드라이버(oracledb)가 없습니다. 동기화 프로그램이 도는 PC 에서 실행해 주세요.')
        return 1
    if not path:
        say('  이 PC 에서 동기화 프로그램(mes_monitor)을 찾지 못했습니다. MES 접속 정보를 그 파일에서 읽기 때문에 시작할 수 없습니다.')
        return 1
    base = os.path.dirname(path)
    try:
        logins, init = login.find_login(src, base)
    except Exception as e:
        logins, init = [], None
        out('접속 정보 해석 실패: ' + type(e).__name__, quiet=True)
    core.HIDE.update(x for x in login.SECRET if x)
    if not logins:
        try:
            os.remove(os.path.join(HOME, 'found.txt'))
        except OSError:
            pass
        say('  %s 에서 MES 접속 정보를 읽지 못했습니다. 이 화면을 찍어 Claude 대화창에 올려 주세요.' % os.path.basename(path))
        return 1
    for a in logins:
        core.HIDE.update(str(v) for v in a.values())
    if not thick(D, init, login.clients(src, base)):
        out('오라클 클라이언트를 찾지 못해 직접 접속 방식으로 해 봅니다')
    pm = Pimmes(connector(D, logins))
    agent = Agent(Sb(URL, KEY), pm, inst_id(), out)
    agent.about = versions(D)
    setup_autostart(out)
    keep = on_close(lambda: (stop.set(), setattr(agent.sb, 'timeout', 3), agent.bye()))
    out('시작 (v%s)' % core.VER)
    seen = {}
    once = os.environ.get('MIA_ONCE')
    n = 0
    try:
        while not stop.is_set():
            try:
                gap = agent.step()
            except Exception as e:
                agent.note('예상하지 못한 오류', e)
                gap = EVERY_OFF
            if pm.denied and not seen.get('forgot'):          # 접속 정보가 바뀌었을 수 있다 → 다음에 켤 때 동기화 프로그램을 다시 찾는다
                seen['forgot'] = True
                try:
                    os.remove(os.path.join(HOME, 'found.txt'))
                except OSError:
                    pass
            now = {'서버 연결': '됨' if agent.net else '안 됨 (계속 다시 해 봅니다)',
                   'MES 접속': '거부됨 — ' + str(pm.bad) + ' · 고친 뒤 이 프로그램을 다시 실행해 주세요' if pm.denied else '구조가 달라 멈춤 — ' + str(pm.bad) if pm.bad
                   else '됨' if agent.ready else '안 됨 (계속 다시 해 봅니다)' + (' · ' + str(pm.err) if pm.err else ''),
                   '자동 투입': MODE_KO.get(agent.mode, agent.mode) if agent.net else '서버에 닿지 않아 쉬는 중'}
            for k, v in now.items():
                if seen.get(k) != v:
                    seen[k] = v
                    out(k + ': ' + v)
            n += 1
            if once and n >= int(once):
                break
            end = time.time() + gap
            while not stop.is_set() and time.time() < end:    # 잘게 나눠 쉰다 (Ctrl+C 가 바로 듣게)
                stop.wait(0.5)
    except KeyboardInterrupt:
        pass
    stop.set()
    agent.sb.timeout = 4
    agent.bye()
    pm.close()
    out('새 판에게 넘기고 끔' if TOOK.is_set() else '끔')
    try:
        lock.close()
    except OSError:
        pass
    del keep
    return 3 if TOOK.is_set() else 0


if __name__ == '__main__':
    try:
        code = main()
    except KeyboardInterrupt:
        code = 0
    except Exception as e:
        say('  오류로 멈췄습니다: %s %s' % (type(e).__name__, core.scrub(str(e))[:200]))
        code = 1
    sys.exit(code)
