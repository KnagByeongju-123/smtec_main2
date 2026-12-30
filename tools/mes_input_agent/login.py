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
