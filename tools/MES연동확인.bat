@echo off
rem MES link check (read-only). Keep this part ASCII. Python part starts after the marker line.
setlocal
title MES link check
set "MLC_SELF=%~f0"
set "PY="
for %%C in ("%~dp0venv\Scripts\python.exe" "%~dp0.venv\Scripts\python.exe") do if not defined PY if exist "%%~C" set "PY=%%~C"
if not defined PY for /f "delims=" %%P in ('py -3 -c "import sys;print(sys.executable)" 2^>nul') do if exist "%%P" set "PY=%%P"
if not defined PY for /f "delims=" %%P in ('python -c "import sys;print(sys.executable)" 2^>nul') do if exist "%%P" set "PY=%%P"
for %%V in (314 313 312 311 310 39 38) do for %%R in ("%LOCALAPPDATA%\Programs\Python" "%ProgramFiles%" "%SystemDrive%") do if not defined PY if exist "%%~R\Python%%V\python.exe" set "PY=%%~R\Python%%V\python.exe"
for %%C in ("%USERPROFILE%\anaconda3\python.exe" "%USERPROFILE%\miniconda3\python.exe" "%ProgramData%\anaconda3\python.exe") do if not defined PY if exist "%%~C" set "PY=%%~C"
if not defined PY for /f "delims=" %%Q in ('powershell -NoProfile -Command "(Get-Process python,pythonw -ErrorAction SilentlyContinue).Path" 2^>nul') do if not defined PY if exist "%%~dpQpython.exe" set "PY=%%~dpQpython.exe"
if not defined PY goto nopy
"%PY%" -X utf8 -c "import os;s=open(os.environ['MLC_SELF'],encoding='utf-8').read();exec(compile(s.split('#==PY==#'+chr(10),1)[1],'mlc','exec'),{'__name__':'__main__'})"
goto fin
:nopy
chcp 65001 >nul
echo.
echo   Python not found on this PC.
echo   이 PC에는 동기화 프로그램(mes_monitor.py)이 없습니다. 같은 네트워크에서 그 PC를 찾는 중 ... (10~20초)
powershell -NoProfile -ExecutionPolicy Bypass -Command "$m='#==P'+'S==#';$e='#==/P'+'S==#';$s=[IO.File]::ReadAllText($env:MLC_SELF,[Text.Encoding]::UTF8);$a=$s.IndexOf($m)+$m.Length;Invoke-Expression $s.Substring($a,$s.IndexOf($e)-$a)"
:fin
echo.
if not defined MLC_QUIET pause
exit /b
#==PS==#
# 같은 네트워크에서 동기화 프로그램의 주소(5100번)가 열린 PC 를 찾는다. PC 이름과 주소는 화면에만 보여 준다
$ErrorActionPreference = 'SilentlyContinue'
$port = 5100
function Say($t) { [Console]::Out.WriteLine($t) }
function Priv($ip) { return ($ip -match '^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.)') }
function Sweep($ips, $ms) {
  $cs = @()
  foreach ($ip in $ips) {
    $c = New-Object Net.Sockets.TcpClient
    try { [void]$c.BeginConnect($ip, $port, $null, $null) } catch {}
    $cs += ,@($ip, $c)
  }
  Start-Sleep -Milliseconds $ms
  $o = @()
  foreach ($x in $cs) { if ($x[1].Connected) { $o += $x[0] }; try { $x[1].Close() } catch {} }
  return $o
}
function Health($ip) {
  try {
    $r = [Net.WebRequest]::Create('http://' + $ip + ':' + $port + '/api/health'); $r.Timeout = 3000; $r.Proxy = $null
    $p = $r.GetResponse(); $t = (New-Object IO.StreamReader($p.GetResponseStream())).ReadToEnd(); $p.Close()
    return 'OK ' + $t
  } catch {
    $e = $_.Exception
    while ($e -and -not ($e -is [Net.WebException])) { $e = $e.InnerException }
    if ($e -and $e.Response) { return 'HTTP ' + [int]$e.Response.StatusCode }
    return $null
  }
}
function PcName($ip) {
  $n = $null
  try {
    $o = nbtstat -A $ip 2>$null
    foreach ($l in $o) { if ($l -match '^\s*(\S+)\s+<20>') { $n = $matches[1]; break } }
    if (-not $n) { foreach ($l in $o) { if ($l -match '^\s*(\S+)\s+<00>') { $n = $matches[1]; break } } }
  } catch {}
  if (-not $n) { try { $h = [Net.Dns]::GetHostEntry($ip).HostName; if ($h -and $h -ne $ip) { $n = $h } } catch {} }
  return $n
}
$mine = @(); $near = @()
try { foreach ($a in [Net.Dns]::GetHostAddresses([Net.Dns]::GetHostName())) { if ($a.AddressFamily -eq 'InterNetwork') { $mine += $a.ToString() } } } catch {}
try { foreach ($l in (ipconfig)) { if (($l -match 'IPv4') -and ($l -match '(\d+\.\d+\.\d+\.\d+)')) { $mine += $matches[1] } } } catch {}
try { foreach ($l in (arp -a)) { if ($l -match '^\s*(\d+\.\d+\.\d+\.\d+)\s+([0-9a-fA-F]{2}-){5}[0-9a-fA-F]{2}') { $near += $matches[1] } } } catch {}
$mine = @($mine | Where-Object { Priv $_ } | Select-Object -Unique)
$near = @($near | Where-Object { (Priv $_) -and ($_ -notmatch '\.255$') })
$nets = @()
foreach ($ip in ($mine + $near)) { $n = $ip.Substring(0, $ip.LastIndexOf('.')); if ($nets -notcontains $n) { $nets += $n } }
$nets = @($nets | Select-Object -First 4)
$targets = @()
foreach ($n in $nets) { for ($i = 1; $i -le 254; $i++) { $ip = $n + '.' + $i; if ($mine -notcontains $ip) { $targets += $ip } } }
if ($env:MLC_NET) { $targets = @($env:MLC_NET.Split(',')); $nets = @('test') }
$self = @(Sweep @('127.0.0.1') 400).Count -gt 0
$open = @()
for ($i = 0; $i -lt $targets.Count; $i += 127) {
  $j = [Math]::Min($i + 126, $targets.Count - 1)
  $open += @(Sweep $targets[$i..$j] 1500)
}
$found = @(); $mute = @()
foreach ($ip in $open) { $h = Health $ip; if ($h) { $found += ,@($ip, (PcName $ip), $h) } else { $mute += $ip } }
try { [Console]::OutputEncoding = New-Object Text.UTF8Encoding $false } catch {}
if ($self) { Say '  이 PC 에 동기화 프로그램의 주소(5100번)가 열려 있습니다. 이 PC 가 맞습니다.' }
if ($found.Count -gt 0) {
  Say '  찾았습니다. 동기화 프로그램이 켜져 있는 PC :'
  foreach ($f in $found) {
    $nm = $f[1]; if (-not $nm) { $nm = '(이름을 알 수 없음)' }
    $tag = ''; if (-not $f[2].StartsWith('OK')) { $tag = '    (후보: 확인 주소의 대답이 다름)' }
    Say ('      PC 이름 : ' + $nm + '    주소 : ' + $f[0] + $tag)
  }
  Say '  그 PC 에서 이 파일(MES연동확인.bat)을 다시 실행해 주세요.'
  Say '  (PC 이름은 그 PC 의 [시작 - 설정 - 시스템 - 정보] 에 나오는 "디바이스 이름"입니다)'
} elseif (-not $self) {
  if ($nets.Count -eq 0) { Say '  이 PC 의 네트워크 주소를 알 수 없어 찾지 못했습니다.' }
  else {
    Say ('  같은 네트워크(' + ($nets -join '.x, ') + '.x)에서는 찾지 못했습니다.')
    Say '  그 PC 가 꺼져 있거나, 다른 네트워크에 있거나, 방화벽이 막고 있습니다.'
  }
}
if ($mute.Count -gt 0) { Say ('  (5100번은 열려 있지만 대답하지 않는 PC : ' + ($mute -join ', ') + ')') }
if ($env:MLC_PY) {
  Say ('@@N=' + $found.Count)
  foreach ($f in $found) { $t = ($f[2] -replace '\s+', ' '); if ($t.Length -gt 300) { $t = $t.Substring(0, 300) }; Say ('@@H=' + $t) }
}
#==/PS==#
#==PY==#
# -*- coding: utf-8 -*-
# MES 연동 확인 도구 v1.2 (읽기 전용)
#  QR 장착을 PIMMES 원소재 투입으로 자동 등록하려면 투입 표와 등록 방법을 알아야 한다.
#  공장 PC 의 동기화 프로그램(mes_monitor.py)과 PIMMES 표 구조를 읽어 결과 파일 하나로 모은다.
#  - 프로그램을 실행하거나 고치지 않는다. DB 는 읽기 전용 트랜잭션에서 SELECT 만 한다.
#  - 비밀번호, 접속 계정, 접속 주소, 열쇠 값, 전화번호, 메일은 결과에 적지 않는다.
import ast, base64, collections, configparser, datetime, glob, json, os, platform, re, subprocess, sys, threading, time
from urllib.parse import quote

VER, OUTNAME, BUDGET = '1.2', 'MES연동확인_결과.txt', 200
T0, WIN = time.time(), os.name == 'nt'
sys.setrecursionlimit(8000)
SELF = os.environ.get('MLC_SELF') or ''
HERE = os.path.dirname(os.path.abspath(SELF)) if SELF else os.getcwd()
REP, SECRET = [], set()

def say(t=''):
    try: print(t, flush=True)
    except Exception: pass
def rep(t=''): REP.append(str(t))
def head(t): rep(); rep('=' * 78); rep(t); rep('=' * 78)
def left(): return BUDGET - (time.time() - T0)

def read(p):
    with open(p, 'rb') as f: b = f.read()
    for e in ('utf-8-sig', 'cp949'):
        try: return b.decode(e).replace('\r\n', '\n')
        except UnicodeDecodeError: pass
    return b.decode('utf-8', 'replace').replace('\r\n', '\n')

# ── 1. 동기화 프로그램 찾기 ─────────────────────────────────────────────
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
        if not f.startswith('MES연동확인'):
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

# ── 2. 결과에서 지울 값 ─────────────────────────────────────────────────
KEYNAME = r'(?:pass(?:word|wd)?|pwd|pw|secret|token|api_?key|apikey|anon_?key|service_?(?:role|key)|sb_?key|supabase_?key|auth|credential|topic|account_?sid|webhook)'
RULES = [
    (re.compile(r'''((?:\b|_)''' + KEYNAME + r'''\w*['"]?\]?\s*(?::\s*\w+\s*)?[=:]\s*[rbfu]{0,2})(['"])(?:(?!\2).)+\2''', re.I), r'\1\2***\2'),
    (re.compile(r'''(['"])[^'"/\s:]{1,40}/[^'"@\s]{1,60}@'''), r'\1***/***@'),
    (re.compile(r'://[^\s/:@\'"]+:[^\s/@\'"]+@'), '://***:***@'),
    (re.compile(r'eyJ[A-Za-z0-9_\-]{8,}(?:\.[A-Za-z0-9_\-]+){0,2}'), '***KEY***'),
    (re.compile(r'\bsb_(?:secret|publishable)_[A-Za-z0-9_\-]+'), '***KEY***'),
    (re.compile(r'(ntfy\.sh/)[\w\-]+'), r'\1***'),
    (re.compile(r'[\w.+\-]+@[\w\-]+\.[\w.\-]+'), '***@***'),
    (re.compile(r'\b01[016789][\-. ]?\d{3,4}[\-. ]?\d{4}\b'), '***-****-****'),
    (re.compile(r'''(['"])[a-z]{4} [a-z]{4} [a-z]{4} [a-z]{4}\1'''), r'\1***\1'),
    (re.compile(r'(?<![\d.])(?!127\.0\.0\.1\b|0\.0\.0\.0\b)(?:\d{1,3}\.){3}\d{1,3}(?!\.?\d)'), '***.***.***.***'),
    (re.compile(r'''(['"])(?=[A-Za-z0-9+/=_\-]*[0-9])(?=[A-Za-z0-9+/=_\-]*[A-Za-z])[A-Za-z0-9+/=_\-]{32,}\1'''), r'\1***\1'),
]
BARE = re.compile(r'(?im)^(\s*(?:@?set\s+|export\s+|\$env:)?"?\w*' + KEYNAME + r'\w*\s*=\s*)\S.*$')
def scrub(t):
    for s in sorted(SECRET, key=len, reverse=True):
        if len(s) >= 3: t = re.sub(r'(?<![A-Za-z0-9_])' + re.escape(s) + r'(?![A-Za-z0-9_])' if s.isalnum() else re.escape(s), '***', t, flags=re.I)
    for r, w in RULES: t = r.sub(w, t)
    return t

DBCALL = {'connect', 'create_pool', 'SessionPool', 'makedsn', 'create_engine', 'connect_async', 'create_pool_async', 'login', 'b64decode', 'unhexlify', 'fromhex'}
ACCT = re.compile(r'''(\w*(?:user|uid|dsn|host|sid|svc|service|server|_ip|_id)\w*['"]?\]?\s*[=:]\s*[rbfu]{0,2})(['"])(?:(?!\2).)+\2''', re.I)
def mask_loose(src):
    """문법이 깨져 해석할 수 없는 소스: 접속·로그인 줄의 글자와 계정·주소로 보이는 값을 모두 지운다"""
    call = re.compile(r'\b(?:' + '|'.join(DBCALL) + r')\s*\(')
    out = [re.sub(r'''(['"])(?:(?!\1).)*\1''', "'***'", l) if call.search(l) else l for l in src.split('\n')]
    return ACCT.sub(r'\1\2***\2', '\n'.join(out))
def callname(n):
    f = n.func
    return f.attr if isinstance(f, ast.Attribute) else f.id if isinstance(f, ast.Name) else ''

def mask_calls(src):
    """접속·로그인 함수에 바로 적힌 글자를 지운다"""
    try: tree = ast.parse(src)
    except (SyntaxError, ValueError): return mask_loose(src)
    lines, cut = [l.encode('utf-8') for l in src.split('\n')], []
    for n in ast.walk(tree):
        if isinstance(n, ast.Call) and callname(n) in DBCALL:
            for c in ast.walk(n):
                if isinstance(c, ast.Constant) and isinstance(c.value, str) and c.value and c.lineno == c.end_lineno:
                    cut.append((c.lineno - 1, c.col_offset, c.end_col_offset))
    for i, a, b in sorted(set(cut), reverse=True):
        q = lines[i][a:b]
        if q[:1] in b'\'"rbfuRBFU' and q[-1:] in b'\'"': lines[i] = lines[i][:a] + b"'***'" + lines[i][b:]
    return b'\n'.join(lines).decode('utf-8', 'replace')

# ── 3. 접속 정보 계산 (프로그램을 실행하지 않고 글자만 따라간다) ────────────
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

# ── 4. PIMMES 표 구조 (읽기 전용) ──────────────────────────────────────
def err(e):
    t = str(e).strip().split('\n')[0]
    m = re.search(r'(?:ORA|DPY|DPI|TNS)-\d+', str(e))
    return scrub((m.group(0) + ' ' if m and m.group(0) not in t else '') + t)[:150]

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

def open_db(logins, init, homes=()):
    try: import oracledb as D
    except ImportError:
        try: import cx_Oracle as D
        except ImportError: return None, None, '이 파이썬에 오라클 드라이버(oracledb, cx_Oracle)가 없음'
    note, last = [], '접속 정보를 소스에서 찾지 못함'
    note.append(f"드라이버 {D.__name__} {getattr(D, '__version__', '')}")
    def thick(kw):
        """프로그램에 적힌 값 → 찾은 폴더 → 기본 위치 차례로 될 때까지"""
        why = ''
        for k in ([kw] if kw else []) + [{'lib_dir': d} for d in homes] + [{}]:
            try: D.init_oracle_client(**k); note.append('클라이언트 방식(thick) ' + (k.get('lib_dir') or '')); return
            except Exception as e: why = err(e)
        note.append('클라이언트 준비 실패 ' + why)
    if init is not None: thick(init)
    for a in logins:
        for retry in (0, 1):
            try: c = D.connect(**a)
            except Exception as e:
                last = err(e)
                if retry == 0 and re.search('DPY-(3010|3015|3001)', str(e)): thick({}); continue
                break
            try:
                c.autocommit = False
                with c.cursor() as cur: cur.execute('SET TRANSACTION READ ONLY')       # 이 뒤로는 고치기가 거부된다(ORA-01456)
            except Exception as e:
                c.close(); return None, D, '읽기 전용으로 바꾸지 못해 중단 ' + err(e)
            try: c.call_timeout = 40000
            except Exception: pass                 # 옛 클라이언트는 미지원 → Db.q 의 20초 제한으로 끊는다
            return c, D, ' · '.join(note)
    return None, D, ' · '.join(note + ['접속 실패: ' + last])

OWN = ("('SYS','SYSTEM','XDB','MDSYS','CTXSYS','ORDSYS','ORDDATA','ORDPLUGINS','OLAPSYS','WMSYS','DBSNMP','OUTLN','APPQOSSYS','EXFSYS','LBACSYS',"
       "'DVSYS','DVF','GSMADMIN_INTERNAL','AUDSYS','OJVMSYS','FLOWS_FILES','SYSMAN','SI_INFORMTN_SCHEMA','DBSFWUSER','REMOTE_SCHEDULER_AGENT','VECSYS')")
KEYCOL = ('RECEIPT_NO', 'RECEIPT_SEQ', 'HEAT_NO', 'STOCK_STATUS', 'PUT_ON_DATE', 'PUT_OUT_DATE', 'ISSUE_NO', 'ISSUE_DATE',
          'WORK_ORDER_NO', 'MACHINE_CODE', 'UNIT_WEIGHT', 'ACTION_WEIGHT')
HIDE = re.compile('PRICE|AMT|AMOUNT|COST|PASS|PWD|PHONE|TEL_|MOBILE|EMAIL|ADDR', re.I)
PERSON = re.compile('EMP|WORKER|USER|OPERATOR|CHARGER|_BY$|INSERT_ID|MODIFY_ID|REG_ID|UPD_ID', re.I)

def val(c, v):
    if HIDE.search(c): return '***'
    if isinstance(v, datetime.datetime): return v.strftime('%Y-%m-%d %H:%M:%S')
    s = re.sub(r'\s+', ' ', str(v))[:80]
    return s[0] + '**' if PERSON.search(c) and re.fullmatch('[가-힣]{2,4}', s) else s

class Db:
    def __init__(s, c): s.c, s.dead = c, False
    def q(s, what, sql, n=300, **b):
        """SELECT 만 한다. 안 되면 이유를 적고 빈 목록"""
        if not re.match(r'\s*SELECT\b', sql, re.I): raise ValueError('SELECT 만 허용')
        if s.dead or left() < 8:
            rep(f"  ({what}: {'접속이 끊겨' if s.dead else '시간 제한으로'} 건너뜀)"); return []
        stop = threading.Timer(20, s.cancel); stop.daemon = True; stop.start()
        try:
            with s.c.cursor() as cur:
                cur.execute(sql, b)
                cols = [d[0].upper() for d in cur.description]
                return [dict(zip(cols, [x.read() if hasattr(x, 'read') else x for x in r])) for r in cur.fetchmany(n)]
        except Exception as e:
            rep(f'  ({what}: 읽지 못함 {err(e)})')
            try: s.c.ping()
            except Exception: s.dead = True
            return []
        finally: stop.cancel()
    def cancel(s):
        try: s.c.cancel()
        except Exception: pass

def table(rows, cols):
    for r in rows: rep('  ' + ' | '.join('' if r.get(c) is None else re.sub(r'\s+', ' ', str(r[c])).strip()[:90] for c in cols))

def describe(db, o, t, full=True):
    rep(f'\n[{o}.{t}] 칸')
    cs = db.q('칸', 'SELECT column_name,data_type,data_length,data_precision,data_scale,nullable,data_default FROM all_tab_columns WHERE owner=:o AND table_name=:t ORDER BY column_id', 400, o=o, t=t)
    for c in cs:
        size = c['DATA_PRECISION'] if c['DATA_TYPE'] == 'NUMBER' else c['DATA_LENGTH']
        if c['DATA_TYPE'] == 'NUMBER' and c['DATA_SCALE']: size = f"{size},{c['DATA_SCALE']}"
        rep(f"  {c['COLUMN_NAME']:<28} {c['DATA_TYPE']}{'' if c['DATA_TYPE'] == 'DATE' or size is None else f'({size})'}{' 필수' if c['NULLABLE'] == 'N' else ''}"
            + (f" 기본값 {str(c['DATA_DEFAULT']).strip()}" if c['DATA_DEFAULT'] else ''))
    if full:
        rep('  · 키와 제약')
        cc = db.q('제약 칸', 'SELECT constraint_name,column_name FROM all_cons_columns WHERE owner=:o AND table_name=:t ORDER BY constraint_name,position', o=o, t=t)
        for c in db.q('제약', 'SELECT constraint_type,constraint_name,status,r_owner,r_constraint_name,search_condition FROM all_constraints WHERE owner=:o AND table_name=:t ORDER BY 1,2', o=o, t=t):
            on = ','.join(x['COLUMN_NAME'] for x in cc if x['CONSTRAINT_NAME'] == c['CONSTRAINT_NAME'])
            if c['CONSTRAINT_TYPE'] == 'C' and str(c['SEARCH_CONDITION']).strip().upper().endswith('IS NOT NULL'): continue      # 위 칸 목록의 '필수'와 같은 내용
            ref = db.q('참조', 'SELECT table_name FROM all_constraints WHERE owner=:o AND constraint_name=:c', 1, o=c['R_OWNER'], c=c['R_CONSTRAINT_NAME']) if c['CONSTRAINT_TYPE'] == 'R' else []
            rep(f"  {c['CONSTRAINT_TYPE']} | {c['CONSTRAINT_NAME']} | {c['STATUS']} | {on}" + (f" → {ref[0]['TABLE_NAME']}" if ref else '') + (f" | {c['SEARCH_CONDITION']}" if c['SEARCH_CONDITION'] else ''))
        rep('  · 색인')
        table(db.q('색인', 'SELECT i.index_name,i.uniqueness,c.column_position,c.column_name FROM all_indexes i JOIN all_ind_columns c ON c.index_owner=i.owner AND c.index_name=i.index_name WHERE i.table_owner=:o AND i.table_name=:t ORDER BY 1,3', o=o, t=t), ('INDEX_NAME', 'UNIQUENESS', 'COLUMN_NAME'))
        rep('  · 트리거')
        for g in db.q('트리거', 'SELECT owner,trigger_name,trigger_type,triggering_event,status,trigger_body FROM all_triggers WHERE table_owner=:o AND table_name=:t', o=o, t=t):
            rep(f"  -- {g['OWNER']}.{g['TRIGGER_NAME']} {g['TRIGGER_TYPE']} {g['TRIGGERING_EVENT']} {g['STATUS']}"); rep(str(g['TRIGGER_BODY']))
        rep('  · 권한')
        table(db.q('권한', 'SELECT grantee,privilege FROM all_tab_privs WHERE table_schema=:o AND table_name=:t', o=o, t=t), ('GRANTEE', 'PRIVILEGE'))
    return [c['COLUMN_NAME'] for c in cs if not re.search('LOB|LONG|RAW|BFILE|XML|OBJECT', c['DATA_TYPE'])]

def step(fn, *a):
    try: return fn(*a)
    except Exception as e: rep(f'  (이 부분은 읽지 못함: {type(e).__name__} {err(e)})')

def ident(x): return '"' + x.replace('"', '') + '"'
def line(r): return ', '.join(f'{c}={val(c, v)}' for c, v in r.items() if v is not None and c != 'RN')

def db_report(db, src, got):
    inl = ','.join(f"'{c}'" for c in KEYCOL)
    v = db.q('버전', "SELECT banner FROM v$version WHERE ROWNUM=1") or db.q('버전', "SELECT product||' '||version banner FROM product_component_version WHERE ROWNUM=1")
    u = db.q('계정', "SELECT USER u, SYS_CONTEXT('USERENV','CURRENT_SCHEMA') s, TO_CHAR(SYSDATE,'YYYY-MM-DD HH24:MI:SS') d FROM dual")
    me = u[0]['U'] if u else ''
    rep(f"DB {v[0]['BANNER'] if v else '-'} · DB 시각 {u[0]['D'] if u else '-'}{'' if not u or me == u[0]['S'] else ' · 기본 스키마 ' + u[0]['S']}")
    head('5. 투입 표 후보 (투입현황과 같은 칸을 가진 표)')
    grp = f"SELECT %s,table_name,COUNT(*) hit FROM %s WHERE column_name IN ({inl}) %s GROUP BY %s table_name HAVING COUNT(*)>=5"
    cand = (db.q('후보', grp % ('owner', 'all_tab_columns', f'AND owner NOT IN {OWN}', 'owner,'), 200)
            or db.q('후보(내 표)', grp % ('USER owner', 'user_tab_columns', '', ''), 200))
    cand = sorted(cand, key=lambda c: -c['HIT'])[:40]
    for c in cand:                         # 종류와 행 수는 따로 (한 번에 묶으면 옛 DB 에서 오래 걸린다)
        x = db.q('행 수', 'SELECT num_rows FROM all_tables WHERE owner=:o AND table_name=:t', 1, o=c['OWNER'], t=c['TABLE_NAME'])
        c['OBJECT_TYPE'], c['NUM_ROWS'] = ('TABLE', x[0]['NUM_ROWS']) if x else ('VIEW', None)
    cand.sort(key=lambda c: (-c['HIT'], c['OBJECT_TYPE'], -(c['NUM_ROWS'] or 0)))
    table(cand, ('OWNER', 'TABLE_NAME', 'OBJECT_TYPE', 'NUM_ROWS', 'HIT'))
    tabs = [c for c in cand if c['OBJECT_TYPE'] == 'TABLE' and c['HIT'] >= 8]
    top = got['top'] = tabs[0] if tabs else None
    said = []
    for w in re.findall(r'\b(?:FROM|JOIN|INTO|UPDATE)\s+("?[A-Za-z][\w$#."]{2,60})', src, re.I):
        w = w.replace('"', '').upper()
        if w not in said and w.split('.')[-1] not in ('SELECT', 'DUAL', 'THE', 'WHERE', 'SET'): said.append(w)
    names = [w.split('.')[-1] for w in said][:150]
    known = []
    for i in range(0, len(names), 50):
        part = names[i:i + 50]; ph = ','.join(f':n{j}' for j in range(len(part)))
        known += db.q('소스에 적힌 표', f"SELECT owner,object_name,object_type FROM all_objects WHERE object_name IN ({ph}) AND object_type IN ('TABLE','VIEW','SYNONYM') AND owner NOT IN {OWN}", **{f'n{j}': x for j, x in enumerate(part)})
    rep('\n동기화 프로그램이 쓰는 표'); table(known, ('OWNER', 'OBJECT_NAME', 'OBJECT_TYPE'))
    shown, a = set(), {}                   # 이미 적은 프로시저·문장, 지금 걸린 코일
    if top:
        o, t = top['OWNER'], top['TABLE_NAME']
        rep(f"\n투입 표: {o}.{t} · 접속 계정이 표 주인과 {'같음' if o == me else '다름'}")
        table(db.q('내 권한', "SELECT privilege p FROM all_tab_privs WHERE table_schema=:o AND table_name=:t AND grantee IN (USER,'PUBLIC') UNION SELECT privilege FROM session_privs WHERE privilege IN ('INSERT ANY TABLE','UPDATE ANY TABLE','SELECT ANY DICTIONARY','SELECT ANY TABLE')", o=o, t=t), ('P',))
        head(f'6. 투입 표 {t} 구조'); cols = step(describe, db, o, t) or []
        a = (step(rel, db, o, t, cols) if cols else None) or {}
        step(code, db, o, t, shown)
    else:
        rep('  투입 표를 자동으로 찾지 못함 → 소스에 적힌 표의 칸을 모두 적음')
    done = {(top['OWNER'], top['TABLE_NAME'])} if top else set()
    step(screen, db, known, (top['OWNER'], top['TABLE_NAME']) if top else None, a.get('MACHINE_CODE'), shown, done)
    head('11. 소스에 적힌 표의 칸')
    for k in known[:40]:
        x = (k['OWNER'], k['OBJECT_NAME'])
        if k['OBJECT_TYPE'] != 'SYNONYM' and x not in done: done.add(x); step(describe, db, *x, False)

def rel(db, o, t, cols):
    full = f'{ident(o)}.{ident(t)}'
    sel = ','.join(ident(c) for c in cols)
    has = lambda *a: all(c in cols for c in a)
    head('7. 최근 투입 기록')
    order = 'ISSUE_NO' if has('ISSUE_NO') else 'PUT_ON_DATE'
    rows = db.q('최근 투입', f'SELECT * FROM (SELECT {sel} FROM {full} ORDER BY {ident(order)} DESC) WHERE ROWNUM<=60', 60)
    for r in rows[:8]: rep('  ' + line(r))
    if not rows or not has('RECEIPT_NO', 'MACHINE_CODE'): return
    a = next((r for r in rows if str(r.get('STOCK_STATUS')) == '1'), rows[0])
    b = next((r for r in rows if r is not a and r['MACHINE_CODE'] == a['MACHINE_CODE']), None)
    if b is None:
        x = db.q('앞 코일', f'SELECT * FROM (SELECT {sel} FROM {full} WHERE MACHINE_CODE=:m AND {ident(order)}<:k ORDER BY {ident(order)} DESC) WHERE ROWNUM<=1', m=a['MACHINE_CODE'], k=a[order])
        b = x[0] if x else None
    lk = db.q('관련 표', f"""SELECT c.owner,c.table_name,c.column_name,t.num_rows,(SELECT COUNT(*) FROM all_ind_columns i WHERE i.table_owner=c.owner AND i.table_name=c.table_name AND i.column_name=c.column_name AND i.column_position=1) ix
      FROM all_tab_columns c JOIN all_tables t ON t.owner=c.owner AND t.table_name=c.table_name
      WHERE (c.column_name LIKE '%RECEIPT!_NO' ESCAPE '!' OR c.column_name LIKE '%ISSUE!_NO' ESCAPE '!') AND c.owner NOT IN {OWN} ORDER BY 1,2,3""", 120)
    head('8. 코일 1개가 남기는 흔적 (번호가 적힌 모든 표)')
    rep('  번호 칸이 있는 표'); table(lk, ('OWNER', 'TABLE_NAME', 'COLUMN_NAME', 'NUM_ROWS', 'IX'))
    c = None
    for k in lk:       # 입고만 되고 아직 투입 안 된 코일 1개
        if k['TABLE_NAME'] != t and k['COLUMN_NAME'] == 'RECEIPT_NO' and 'RECEIPT' in k['TABLE_NAME'] and (k['NUM_ROWS'] or 0) < 2e6:
            x = db.q('재고 코일', f"SELECT * FROM (SELECT r.RECEIPT_NO FROM {ident(k['OWNER'])}.{ident(k['TABLE_NAME'])} r WHERE NOT EXISTS (SELECT 1 FROM {full} i WHERE i.RECEIPT_NO=r.RECEIPT_NO) ORDER BY r.RECEIPT_NO DESC) WHERE ROWNUM<=1")
            if x: c = {'RECEIPT_NO': x[0]['RECEIPT_NO']}; break
    for tag, r in (('지금 걸린 코일', a), ('같은 설비의 앞 코일', b), ('아직 투입 안 한 코일', c)):
        rep(f"\n■ {tag}: " + (f"입고번호 {r['RECEIPT_NO']} 투입번호 {r.get('ISSUE_NO', '-')}" if r else '없음'))
        for k in lk if r else ():
            v = r.get('ISSUE_NO') if k['COLUMN_NAME'].endswith('ISSUE_NO') else r['RECEIPT_NO']
            if v is None or ((k['NUM_ROWS'] or 0) > 3e6 and not k['IX']): continue
            ct = db.q('칸', "SELECT column_name FROM all_tab_columns WHERE owner=:o AND table_name=:t AND data_type NOT LIKE '%LOB' AND data_type NOT LIKE '%RAW' AND data_type NOT IN ('LONG','BFILE','XMLTYPE') ORDER BY column_id", 300, o=k['OWNER'], t=k['TABLE_NAME'])
            if not ct: continue
            xs = db.q(k['TABLE_NAME'], f"SELECT {','.join(ident(x['COLUMN_NAME']) for x in ct)} FROM {ident(k['OWNER'])}.{ident(k['TABLE_NAME'])} WHERE {ident(k['COLUMN_NAME'])}=:v AND ROWNUM<=3", 3, v=str(v))
            for x in xs: rep(f"  {k['TABLE_NAME']}.{k['COLUMN_NAME']}: {line(x)}")
    return a

def code(db, o, t, shown):
    head(f'9. {t} 를 쓰는 프로시저와 최근 실행된 문장')
    dep = db.q('의존 객체', "SELECT DISTINCT owner,name,type FROM all_dependencies WHERE referenced_name=:t AND type IN ('PROCEDURE','FUNCTION','PACKAGE BODY','PACKAGE','TRIGGER','VIEW') ORDER BY 1,2,3", 200, t=t)
    table(dep, ('OWNER', 'NAME', 'TYPE'))
    size, puts = 0, []
    for d in dep:
        if d['TYPE'] in ('VIEW', 'PACKAGE') or size > 400000: continue
        ls = db.q(d['NAME'], 'SELECT text FROM all_source WHERE owner=:o AND name=:nm AND type=:t ORDER BY line', 6000, o=d['OWNER'], nm=d['NAME'], t=d['TYPE'])
        s = ''.join(x['TEXT'] or '' for x in ls)
        if re.search(r'\b(INSERT\s+INTO|UPDATE|MERGE\s+INTO)\s+(?:\w+\.)?"?' + re.escape(t) + r'\b', s, re.I): rep(f"\n-- {d['TYPE']} {d['OWNER']}.{d['NAME']}"); rep(s); size += len(s); shown.add((d['OWNER'], d['NAME'], d['TYPE']))
    rep('\n최근 실행된 저장·수정 문장 (V$SQL)')
    ids = db.q('실행 문장', "SELECT * FROM (SELECT sql_id,command_type,module,executions,TO_CHAR(last_active_time,'MM-DD HH24:MI') at,TO_CHAR(last_active_time,'YYYYMMDDHH24MISS') ts FROM v$sqlarea WHERE command_type IN (2,6,7,47,189) AND parsing_schema_name NOT IN " + OWN + " AND UPPER(sql_text) LIKE '%'||:t||'%' ORDER BY last_active_time DESC) WHERE ROWNUM<=40", 40, t=t)
    for x in ids:
        f = db.q('문장', 'SELECT sql_fulltext FROM v$sqlarea WHERE sql_id=:i AND ROWNUM=1', 1, i=x['SQL_ID'])
        rep(f"-- {x['MODULE'] or '-'} · {x['EXECUTIONS']}회 · {x['AT']}"); rep('   ' + re.sub(r'\s+', ' ', str(f[0]['SQL_FULLTEXT']) if f else '')[:3000])
        shown.add(x['SQL_ID'])
        if x['COMMAND_TYPE'] in (2, 189) and f and re.search(r'\bINTO\s+(?:\w+\.)?"?' + re.escape(t) + r'\b', str(f[0]['SQL_FULLTEXT']), re.I): puts.append(x['TS'])
    rep('\n투입 문장과 같은 때(앞뒤 5초) 실행된 저장·수정 문장 (V$SQL)')
    for ts in puts[:2]:
        for x in db.q('같은 때 문장', "SELECT * FROM (SELECT sql_id,module,executions,TO_CHAR(last_active_time,'MM-DD HH24:MI:SS') at,sql_text FROM v$sqlarea WHERE command_type IN (2,6,7,47,189) AND parsing_schema_name NOT IN " + OWN + " AND last_active_time BETWEEN TO_DATE(:a,'YYYYMMDDHH24MISS')-5/86400 AND TO_DATE(:a,'YYYYMMDDHH24MISS')+5/86400 ORDER BY last_active_time) WHERE ROWNUM<=40", 40, a=ts):
            if x['SQL_ID'] in shown or 'python' in str(x['MODULE']).lower(): continue
            shown.add(x['SQL_ID']); rep(f"-- {x['MODULE'] or '-'} · {x['EXECUTIONS']}회 · {x['AT']}"); rep('   ' + re.sub(r'\s+', ' ', str(x['SQL_TEXT']))[:1000])
    rep('\n번호를 만들거나 투입 표를 읽는 문장 (V$SQL)')
    for x in db.q('조회 문장', "SELECT * FROM (SELECT module,executions,sql_text FROM v$sqlarea WHERE command_type=3 AND parsing_schema_name NOT IN " + OWN + " AND (UPPER(sql_text) LIKE '%NEXTVAL%' OR (UPPER(sql_text) LIKE '%'||:t||'%' AND UPPER(sql_text) NOT LIKE '%ALL!_TAB%' ESCAPE '!')) ORDER BY CASE WHEN UPPER(sql_text) LIKE '%NEXTVAL%' OR UPPER(sql_text) LIKE '%MAX(%' THEN 0 ELSE 1 END, executions DESC) WHERE ROWNUM<=25", 25, t=t):
        if 'python' not in str(x['MODULE']).lower() and 'v$sqlarea' not in str(x['SQL_TEXT']).lower(): rep(f"-- {x['MODULE'] or '-'} · {x['EXECUTIONS']}회 : " + re.sub(r'\s+', ' ', str(x['SQL_TEXT']))[:900])
    rep('\n일련번호(시퀀스)')
    table(db.q('시퀀스', f'SELECT sequence_owner,sequence_name,last_number,increment_by,min_value,max_value,cycle_flag,cache_size FROM all_sequences WHERE sequence_owner NOT IN {OWN} ORDER BY 1,2', 300), ('SEQUENCE_OWNER', 'SEQUENCE_NAME', 'LAST_NUMBER', 'INCREMENT_BY', 'MIN_VALUE', 'MAX_VALUE', 'CYCLE_FLAG', 'CACHE_SIZE'))

RAWCOL = 'RAW_MTL|HEAT_NO|LOTNO|ACTION_WEIGHT|REMAIN_WEIGHT|CUR_LOT|ISSUE_NO'
def screen(db, known, main, mc, shown, done):
    """키오스크가 지금 로트를 읽는 표: 투입하면 이 표도 함께 바뀌어야 한다 → 구조와 이 표를 고치는 곳을 모은다"""
    head('10. 키오스크 상태 표 (지금 걸린 로트를 보여 주는 표)')
    n = 0
    for k in known:
        o, t, y = k['OWNER'], k['OBJECT_NAME'], k['OBJECT_TYPE']
        if y == 'SYNONYM':
            b = db.q('동의어', 'SELECT s.table_owner o,s.table_name t,b.object_type y FROM all_synonyms s JOIN all_objects b ON b.owner=s.table_owner AND b.object_name=s.table_name WHERE s.owner=:o AND s.synonym_name=:t', 1, o=o, t=t)
            if not b: continue
            o, t, y = b[0]['O'], b[0]['T'], b[0]['Y']
        if (o, t) == main or (o, t) in done: continue
        cs = [x['COLUMN_NAME'] for x in db.q('칸', 'SELECT column_name FROM all_tab_columns WHERE owner=:o AND table_name=:t', 400, o=o, t=t)]
        if 'MACHINE_CODE' not in cs or not any(re.match('CUR(R?(ENT|NET))?_', c) for c in cs): continue
        n += 1; done.add((o, t)); rep(f"\n■ {o}.{t} · {'뷰' if y == 'VIEW' else '표'}")
        cols = step(describe, db, o, t, y != 'VIEW') or []
        table(db.q('내 권한', "SELECT privilege p FROM all_tab_privs WHERE table_schema=:o AND table_name=:t AND grantee IN (USER,'PUBLIC')", o=o, t=t), ('P',))
        if y == 'VIEW':
            v = db.q('뷰 내용', 'SELECT text FROM all_views WHERE owner=:o AND view_name=:t', 1, o=o, t=t)
            rep('  · 뷰 내용'); rep(str(v[0]['TEXT']) if v else '  -')
            rep('  · 뷰가 읽는 표'); table(db.q('뷰가 읽는 표', "SELECT referenced_owner o,referenced_name n,referenced_type y FROM all_dependencies WHERE owner=:o AND name=:t AND type='VIEW'", o=o, t=t), ('O', 'N', 'Y'))
        if cols:
            w = ' WHERE MACHINE_CODE=:m AND ROWNUM<=2' if mc else ' WHERE ROWNUM<=2'
            rep(f"  · 지금 값{' (설비 ' + str(mc) + ')' if mc else ''}")
            for r in db.q('지금 값', f"SELECT {','.join(ident(c) for c in cols)} FROM {ident(o)}.{ident(t)}{w}", 2, **({'m': mc} if mc else {})): rep('  ' + line(r))
        put = re.compile(r'\b(INSERT\s+INTO|UPDATE|MERGE\s+INTO)\s+(?:\w+\.)?"?' + re.escape(t) + r'\b', re.I)
        rep('  · 이 표의 로트를 고치는 프로시저·트리거'); size = 0
        for d in db.q('고치는 곳', "SELECT DISTINCT owner,name,type FROM all_dependencies WHERE referenced_name=:t AND type IN ('PROCEDURE','FUNCTION','PACKAGE BODY','TRIGGER') ORDER BY 1,2,3", 200, t=t):
            key = (d['OWNER'], d['NAME'], d['TYPE'])
            if size > 300000: continue
            s = ''.join(x['TEXT'] or '' for x in db.q(d['NAME'], 'SELECT text FROM all_source WHERE owner=:o AND name=:nm AND type=:t ORDER BY line', 6000, o=key[0], nm=key[1], t=key[2]))
            if not (put.search(s) and re.search(RAWCOL, s, re.I)): rep(f"  (로트와 무관) {'.'.join(key[:2])}"); continue
            rep(f"\n-- {key[2]} {key[0]}.{key[1]}" + (' (9번에 적음)' if key in shown else ''))
            if key not in shown: shown.add(key); rep(s); size += len(s)
        rep('  · 이 표의 로트를 고친 최근 문장 (V$SQL)')
        for x in db.q('고친 문장', "SELECT * FROM (SELECT sql_id,module,executions,TO_CHAR(last_active_time,'MM-DD HH24:MI:SS') at,sql_text FROM v$sqlarea WHERE command_type IN (2,6,47,189) AND parsing_schema_name NOT IN " + OWN + " AND UPPER(sql_text) LIKE '%'||:t||'%' AND (UPPER(sql_text) LIKE '%RAW!_MTL%' ESCAPE '!' OR UPPER(sql_text) LIKE '%HEAT!_NO%' ESCAPE '!' OR UPPER(sql_text) LIKE '%LOT%' OR UPPER(sql_text) LIKE '%!_WEIGHT%' ESCAPE '!') ORDER BY last_active_time DESC) WHERE ROWNUM<=20", 20, t=t):
            f = db.q('문장', 'SELECT sql_fulltext FROM v$sqlarea WHERE sql_id=:i AND ROWNUM=1', 1, i=x['SQL_ID'])
            rep(f"-- {x['MODULE'] or '-'} · {x['EXECUTIONS']}회 · {x['AT']}" + (' (9번에 적음)' if x['SQL_ID'] in shown else ''))
            if x['SQL_ID'] not in shown: shown.add(x['SQL_ID']); rep('   ' + re.sub(r'\s+', ' ', str(f[0]['SQL_FULLTEXT'] if f else x['SQL_TEXT']))[:3000])
    if not n: rep('  소스에 적힌 표 중에서 찾지 못함')

# ── 5. 실행 ───────────────────────────────────────────────────────────
def related(main):
    """같은 폴더에서 함께 볼 파일 (비슷한 이름의 옛 사본은 빼고)"""
    d, src = os.path.dirname(main), read(main)
    mods = {m.split('.')[0] for m in re.findall(r'^\s*(?:from|import)\s+([\w.]+)', src, re.M)}
    for f in sorted(os.listdir(d)):
        p = os.path.join(d, f)
        ext = os.path.splitext(f)[1].lower()
        if p == main or not os.path.isfile(p) or os.path.getsize(p) > 1500000 or ext not in ('.py', '.pyw', '.bat', '.cmd', '.vbs', '.ps1'): continue
        if SELF and os.path.normcase(p) == os.path.normcase(os.path.abspath(SELF)) or IS_MON.search(f): continue
        s = read(p)
        if '#==PY==#' in s: continue
        if (ext in ('.py', '.pyw') and (f.rsplit('.', 1)[0] in mods or re.search('raw_inventory|raw_use|raw_receipt|raw_material_receipt|cx_Oracle|oracledb', s))) or (ext[1] in 'bcvp' and ext not in ('.py', '.pyw') and '.py' in s.lower()): yield p

def has_driver(exe=None):
    if exe is None:
        import importlib.util as iu
        return any(iu.find_spec(m) for m in ('oracledb', 'cx_Oracle'))
    try: return subprocess.run([exe, '-c', "import importlib.util as i,sys;sys.exit(0 if i.find_spec('oracledb') or i.find_spec('cx_Oracle') else 1)"], capture_output=True, timeout=20).returncode == 0
    except Exception: return False

def reexec(run, main, hits):
    """오라클 드라이버가 있는 파이썬(동기화 프로그램이 쓰는 것)으로 바꿔 실행"""
    if os.environ.get('MLC_RE') or has_driver() or not SELF: return False
    d = os.path.dirname(main) if main else HERE
    cs = [e for e, _ in run if e.lower().endswith(('python.exe', 'pythonw.exe'))]
    cs = [re.sub('pythonw.exe$', 'python.exe', e, flags=re.I) for e in cs] + [os.path.join(d, v, 'Scripts', 'python.exe') for v in ('venv', '.venv', 'env')]
    try:
        o = subprocess.run(['py', '-0p'], capture_output=True, timeout=15).stdout.decode('cp949', 'replace')
        cs += re.findall(r'([A-Za-z]:\\[^\r\n]*python\.exe)', o)
    except Exception: pass
    for e in dict.fromkeys(cs):
        if os.path.isfile(e) and os.path.normcase(e) != os.path.normcase(sys.executable) and has_driver(e):
            boot = "import os;s=open(os.environ['MLC_SELF'],encoding='utf-8').read();exec(compile(s.split('#==PY==#'+chr(10),1)[1],'mlc','exec'),{'__name__':'__main__'})"
            subprocess.call([e, '-X', 'utf8', '-c', boot], env=dict(os.environ, MLC_RE='1', MLC_FOUND=json.dumps([main, hits]))); return True
    return False

PS_BOOT = "$m='#==P'+'S==#';$e='#==/P'+'S==#';$s=[IO.File]::ReadAllText($env:MLC_SELF,[Text.Encoding]::UTF8);$a=$s.IndexOf($m)+$m.Length;Invoke-Expression $s.Substring($a,$s.IndexOf($e)-$a)"
def lan_find():
    """이 PC 에 프로그램이 없을 때: 같은 네트워크에서 동기화 프로그램의 주소(5100번)가 열린 PC 를 찾는다.
    PC 이름과 주소는 화면에만 보여 주고 결과 파일에는 적지 않는다"""
    if not (WIN and SELF): return
    try:
        o = subprocess.run(['powershell', '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-Command', PS_BOOT],
                           capture_output=True, timeout=90, env=dict(os.environ, MLC_PY='1')).stdout.decode('utf-8', 'replace')
    except Exception as e:
        rep(f'  같은 네트워크에서 찾기: 실행 안 됨 ({type(e).__name__})'); say('  찾지 못했습니다. 그 프로그램이 켜져 있는 PC 에서 다시 실행해 주세요.'); return
    n = None
    for l in o.replace('\ufeff', '').splitlines():
        if l.startswith('@@N='): n = l[4:].strip()
        elif l.startswith('@@H='): rep('  그 PC 의 대답: ' + l[4:][:300])
        elif l.strip(): say(l)
    rep(f'  같은 네트워크에서 찾기: {n + "대 찾음" if n is not None else "결과 없음"} (PC 이름과 주소는 화면에만 표시)')

def save(txt):
    home = os.path.expanduser('~')
    desk = [os.path.join(b, x) for b in (os.environ.get('OneDrive') or home, home) for x in ('Desktop', '바탕 화면')]
    for d in (desk + [HERE, home] if re.search(r'[\\/]te?mp[\\/]', HERE + os.sep, re.I) and WIN else [HERE] + desk + [home]):
        if not os.path.isdir(d): continue
        p = os.path.join(d, OUTNAME)
        try:
            with open(p, 'w', encoding='utf-8-sig', newline='\r\n') as f: f.write(txt)
            return p
        except OSError: pass
    return None

def main():
    run = procs()
    if os.environ.get('MLC_FOUND'): mon, hits = json.loads(os.environ['MLC_FOUND'])      # 파이썬을 바꿔 다시 실행된 경우
    else:
        say(); say(f'  MES 연동 확인 도구 v{VER}  (읽기만 합니다. 프로그램과 MES 자료는 바꾸지 않습니다)'); say()
        say('  1/4 동기화 프로그램(mes_monitor.py)을 찾는 중 ... 최대 1분')
        mon, hits = pick(run)
    if not mon:
        say('      찾지 못했습니다. mes_monitor.py 파일을 이 창으로 끌어다 놓고 Enter 를 누르세요. (없으면 그냥 Enter)')
        try: x = input('      > ').strip().strip('"').strip("'")
        except EOFError: x = ''
        if x and os.path.isfile(x): mon, hits = os.path.abspath(x), [x]
    if mon and reexec(run, mon, hits): return 0
    rep(f'MES 연동 확인 결과 · 도구 v{VER} · {datetime.datetime.now():%Y-%m-%d %H:%M}')
    head('1. PC 환경')
    rep(f'{platform.platform()} · 파이썬 {platform.python_version()} {platform.architecture()[0]} · 오라클 드라이버 {"있음" if has_driver() else "없음"}')
    rep('실행 중인 파이썬:'); [rep(f'  {c or e}') for e, c in run if 'MLC_SELF' not in c] or rep('  확인 안 됨')
    rep('찾은 동기화 프로그램:')
    for p in hits: rep(f"  {'* ' if p == mon else '  '}{p} · {os.path.getsize(p):,}바이트 · {datetime.datetime.fromtimestamp(os.path.getmtime(p)):%Y-%m-%d %H:%M}")
    if not mon:
        rep('  없음'); say()
        if any(e.lower().endswith('.exe') and IS_MON.search(e[:-4] + '.py') for e, _ in run):
            p = save(scrub('\n'.join(REP)))
            say('  mes_monitor 가 실행 파일(.exe)로만 있고 원본(.py)이 없습니다. 아래 결과 파일을 Claude 대화창에 올려 주세요.'); say(f'    {p}')
        else:
            say('  이 PC 에는 mes_monitor.py 가 없습니다. 같은 네트워크에서 그 프로그램이 켜져 있는 PC 를 찾는 중 ... (10~20초)')
            lan_find(); save(scrub('\n'.join(REP)))
        return 1
    say(f'      찾음: {mon}')
    say('  2/4 프로그램 내용을 읽는 중 ... (비밀번호와 접속 정보는 지웁니다)')
    src, base, files = read(mon), os.path.dirname(mon), []
    head('2. 폴더 목록')
    for f in sorted(os.listdir(base))[:200]:
        p = os.path.join(base, f)
        if os.path.isfile(p): rep(f'  {f} · {os.path.getsize(p):,}바이트 · {datetime.datetime.fromtimestamp(os.path.getmtime(p)):%Y-%m-%d}')
    logins, init, why, homes = [], None, '', []
    files = [mon] + list(related(mon))[:12]
    for _, c in run:
        for x in cmd_scripts(c):
            x = x if os.path.isabs(x) else os.path.join(base, x)
            if os.path.isfile(x) and os.path.normcase(x) not in map(os.path.normcase, files) and not IS_MON.search(x) and re.search('raw_inventory|raw_use|raw_receipt|cx_Oracle|oracledb', read(x)): files.append(x)
    for p in files:
        if p.lower().endswith(('.py', '.pyw')):
            homes += [d for d in clients(read(p), base) if d not in homes]
            try: a, i = find_login(read(p), base); logins += [x for x in a if x not in logins]; init = init if init is not None else i
            except Exception as e: why = f'{type(e).__name__}'
    head('3. 프로그램 내용')
    for p in files:
        rep(f'\n----- 시작: {os.path.basename(p)} -----'); rep(mask_calls(read(p)) if p.lower().endswith(('.py', '.pyw')) else BARE.sub(r'\1***', read(p))); rep(f'----- 끝: {os.path.basename(p)} -----')
    say('  3/4 MES 표 구조를 읽는 중 ... 최대 2분')
    head('4. MES 접속')
    got = {}
    def dbstage():
        conn = None
        try:
            conn, _, note = open_db(logins, init, homes); rep(note + (f' · 소스 해석 {why}' if why else ''))
            got['conn'] = bool(conn)
            if conn: db_report(Db(conn), '\n'.join(read(p) for p in files), got)
        except Exception as e: rep(f'  중단: {type(e).__name__} {err(e)}')
        finally:
            if conn:
                try: conn.rollback(); conn.close()
                except Exception: pass
    th = threading.Thread(target=dbstage, daemon=True); th.start(); th.join(max(20, left()))
    late = th.is_alive()                       # 조회가 끊기지 않아도 여기까지 모은 것으로 끝낸다
    if late: rep('\n  (시간 초과: MES 조회가 끝나지 않아 여기까지만 담음)')
    top, conn = got.get('top'), got.get('conn')
    say('  4/4 결과 파일을 만드는 중 ...')
    txt = scrub('\n'.join(list(REP))).replace(os.path.expanduser('~'), '~')
    leak = [s for s in SECRET if len(s) >= 6 and s.lower() in txt.lower()]
    for s in leak: txt = re.sub(re.escape(s), '***', txt, flags=re.I)
    p = save(txt)
    say(); say('  ' + '-' * 60)
    say(f"  프로그램 : {os.path.basename(mon)} ({len(src.splitlines()):,}줄)")
    say(f"  MES 접속 : {'성공' if conn else '안 됨 (프로그램 내용만 담았습니다)'}")
    say(f"  투입 표  : {top['TABLE_NAME'] if top else '자동으로 찾지 못함'}")
    say('  ' + '-' * 60); say()
    if not p: say('  결과 파일을 저장하지 못했습니다. 이 도구를 바탕 화면으로 옮겨 다시 실행해 주세요.'); return 1
    say(f'  끝났습니다. 아래 파일을 Claude 대화창에 올려 주세요.'); say(f'    {p}')
    if WIN and not os.environ.get('MLC_QUIET'):
        try: subprocess.Popen(f'explorer /select,"{p}"')
        except Exception: pass
    if late: sys.stdout.flush(); os._exit(0)
    return 0

if __name__ == '__main__':
    try: main()
    except KeyboardInterrupt: say('  중단했습니다.')
    except Exception as e: say(f'  오류로 멈췄습니다: {type(e).__name__} {scrub(str(e))[:200]}')
