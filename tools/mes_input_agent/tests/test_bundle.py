# 묶인 실행 파일(tools/MES자동투입.bat)의 파이썬 부분을 통째로 돌려 본다 : 시험용 서버(PostgreSQL) + 시험용 PIMMES(오라클)
#   MIA_PSQL · MIA_DB · MIA_ORA_DSN · MIA_ORA_USER · MIA_ORA_PW 가 있어야 돈다.  python3 test_bundle.py [시나리오…]
#   배치 머리(파이썬 찾기)는 윈도우에서만 돌므로 여기서는 그 안의 한 줄(BOOT)을 그대로 실행한다. 서버 주소만 시험용으로 바꾼다.
import json, os, re, shutil, signal, socket, subprocess, sys, tempfile, time
HERE = os.path.dirname(os.path.abspath(__file__)); AG = os.path.dirname(HERE); sys.path.insert(0, HERE); sys.path.insert(0, AG)
if not all(os.environ.get(k) for k in ('MIA_ORA_DSN', 'MIA_ORA_USER', 'MIA_ORA_PW')):
    print('건너뜀: 오라클 시험 DB 가 정해지지 않음'); sys.exit(0)
from _env import psql, SQL
import test_pimmes as P                       # 오라클 쪽 준비 도구
import main as M
DB = os.environ.get('MIA_DB', 'postgres'); PORT = int(os.environ.get('MIA_PORT', '5641')); DIR = tempfile.mkdtemp(prefix='mib_')
BAT = os.path.join(os.path.dirname(AG), 'MES자동투입.bat')
assert subprocess.run([sys.executable, os.path.join(AG, 'build.py'), '--check'], capture_output=True).returncode == 0, '묶인 파일이 소스와 다름: python3 build.py'
def q(sql):
    p = psql(DB, sql); assert p.returncode == 0, p.stderr[:300]; return p.stdout.strip()
q(open(HERE + '/base.sql', encoding='utf-8').read()); q(open(SQL, encoding='utf-8').read())
srv = subprocess.Popen([sys.executable, HERE + '/rpc_server.py', str(PORT), DB, DIR], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
for _ in range(50):
    try: socket.create_connection(('127.0.0.1', PORT), timeout=0.2).close(); break
    except OSError: time.sleep(0.1)
host, rest = os.environ['MIA_ORA_DSN'].split(':'); port, svc = rest.split('/')
MON = '''"""동기화 프로그램 흉내 (접속 부분만 실제와 같은 모양)"""
import oracledb, os, glob
HOST = "%s"
PORT = %s
SERVICE_NAME = "%s"
DB_USER = "%s"
DB_PASSWORD = "%s"
SUPABASE_URL = "https://example.invalid"
SUPABASE_KEY = "eyJhbGciOiJIUzI1NiJ9.eyJyb2xlIjoic2VydmljZV9yb2xlIn0.secretsecretsecret"
def get_mes_connection():
    return oracledb.connect(user=DB_USER, password=DB_PASSWORD, dsn=f"{HOST}:{PORT}/{SERVICE_NAME}")
if __name__ == "__main__":
    thick_ok = False
    for pat in [r"C:\\oracle\\instantclient*", r"C:\\instantclient*"]:
        for p in glob.glob(pat):
            if os.path.isdir(p):
                try: oracledb.init_oracle_client(lib_dir=p); thick_ok = True; break
                except: pass
    conn = get_mes_connection()
'''
PATCH = [(M.URL, "os.environ['MIA_T_URL']", False), ('end = time.time() + gap', "end = time.time() + min(gap, float(os.environ['MIA_T_GAP']))", True)]     # 시험용 : 서버 주소 · 쉬는 시간만 바꾼다
SRC = open(BAT, encoding='utf-8').read()
assert all(SRC.count(a) == 1 for a, _, _ in PATCH), '묶인 파일에서 바꿀 자리를 찾지 못함'
BOOTX = M.BOOT.replace("exec(compile(m['main']", "m['main']=m['main']" + ''.join('.replace(%r,%s)' % (a, repr(b) if lit else b) for a, b, lit in PATCH) + ";exec(compile(m['main']")
PROCS = []      # 시험이 켠 프로그램들 (끝날 때 남은 것은 끈다)
def pc(name, pw=None, mon=True):
    """PC 한 대 : 바탕 폴더(내려받은 파일 + 동기화 프로그램)와 설정 폴더"""
    d = os.path.join(DIR, name); os.makedirs(d + '/desk', exist_ok=True); os.makedirs(d + '/local', exist_ok=True)
    shutil.copyfile(BAT, d + '/desk/MES자동투입.bat')
    if mon: open(d + '/desk/mes_monitor_20260724_1.py', 'w', encoding='utf-8').write(MON % (host, port, svc, os.environ['MIA_ORA_USER'], pw or os.environ['MIA_ORA_PW']))
    return d
def start(d, once=None):
    env = dict(os.environ, MIA_SELF=d + '/desk/MES자동투입.bat', LOCALAPPDATA=d + '/local', MIA_T_URL='http://127.0.0.1:%d' % PORT, MIA_T_GAP=os.environ.get('MIA_T_GAP', '1'), HOME=d, PYTHONPATH='')
    env.pop('MIA_ONCE', None)
    if once: env['MIA_ONCE'] = str(once)
    p = subprocess.Popen([sys.executable, '-X', 'utf8', '-c', BOOTX], env=env, cwd=d, stdin=subprocess.DEVNULL, stdout=open(d + '/out.txt', 'a'), stderr=subprocess.STDOUT); PROCS.append(p); return p
def run(d, once=3, t=60):
    p = start(d, once); p.wait(timeout=t); return p.returncode
def outp(d): return open(d + '/out.txt', encoding='utf-8').read()
def logf(d):
    fs = [os.path.join(d, 'local', 'MesAutoInput', 'log', f) for f in os.listdir(os.path.join(d, 'local', 'MesAutoInput', 'log'))] if os.path.isdir(os.path.join(d, 'local', 'MesAutoInput', 'log')) else []
    return ''.join(open(f, encoding='utf-8').read() for f in fs)
def mode(v): q("delete from kv_store" if v is None else f"insert into kv_store values('mes_input_link_v1','{json.dumps(v)}') on conflict(key) do update set value=excluded.value")
def reset(m={'mode': 'on'}):
    q("truncate mes_material_input restart identity; delete from material_attachment; delete from raw_receipt; delete from kiosk_helper; truncate kiosk_input_log restart identity"); mode(m)
    q("delete from machine_status; insert into machine_status(machine_code, is_virtual) values ('025', false), ('007', false), ('009', false)")
    P.reset(); P.coil('A1', 'HA1'); P.kiosk('025', 'A1', 'HA1', ago=3600); P.coil('261230000901', 'T26A0001-01-001B'); P.coil('261223000950', 'H-950')
def row(att, m='025', no='261230000901', lot='T26A0001-01-001B', ago='20 seconds'):
    q(f"insert into material_attachment values({att},'attached',null) on conflict(id) do update set status='attached'")
    return int(q(f"insert into mes_material_input(attachment_id,machine_code,receipt_no,heat_no,net_weight,input_time,status,created_at) values({att},'{m}','{no}','{lot}',1154,now()-interval '{ago}','pending',now()-interval '{ago}') returning id"))
def stat(i): return q(f"select status||'|'||coalesce(error_msg,'')||'|'||coalesce(mes_result,'')||'|'||retry_count from mes_material_input where id={i}")
def star(c='active(k)'): return q(f"select {c} from kiosk_helper k where machine_code='*'")
def logs(k=None): return q("select string_agg(kind||':'||machine_code||':'||coalesce(input_id::text,'')||':'||coalesce(data::text,''),' ## ' order by id) from kiosk_input_log"+(f" where kind='{k}'" if k else ''))
SECRETS = [os.environ['MIA_ORA_PW'], os.environ['MIA_ORA_USER'], host, svc, 'secretsecret']
def clean(t): return not any(re.search(r'(?<![A-Za-z0-9_])' + re.escape(s) + r'(?![A-Za-z0-9_])', t, re.I) for s in SECRETS if len(s) >= 3 and s not in ('127.0.0.1',)) and '127.0.0.1:%s' % port not in t
R = []; ok = lambda n, c, x='': R.append((n, bool(c), x))
T = {}
def sc(f): T[f.__name__] = f; return f

@sc
def off():
    reset(None); d = pc('off'); i = row(1); c = run(d); o = outp(d)
    ok('꺼져 있으면 넣지 않고 기다림', c == 0 and stat(i) == 'pending|||0' and P.inv('025')[-1][1] == 'A1', (c, stat(i), o[-400:]))
    ok('창에 상태를 보여 줌', '서버 연결: 됨' in o and 'MES 접속: 됨' in o and '자동 투입: 꺼짐' in o and 'MES 자동 투입 v' in o, o[-600:])
    ok('서버에 살아 있음 표시', star('state') in ('off', 'bye') and star('ver') == M.core.VER)
    h = logs('hello'); ok('확인 내용을 한 번 남김 (프로시저 인자 · 파이썬 · 드라이버)', h and h.count('hello:*') == 1 and 'P_ORG:NUMBER:IN' in h and '"drv"' in h and '"bad": null' in h, h)
    ok('서버 기록 · 창 · 기록 파일에 접속 정보가 없음', clean(h) and clean(o) and clean(logf(d)), (h, o[-300:]))
    ok('기록 파일이 생김', '시작 (v' in logf(d) and '끔' in logf(d), logf(d)[-300:]); ok('끌 때 꺼짐 표시', star('state') == 'bye' and star() == 'f')

@sc
def dry():
    reset({'mode': 'dry'}); d = pc('dry'); i = row(1); s = P.snap(); c = run(d); o = outp(d)
    ok('연습 : 넣지 않고 어떻게 할지만 남김', c == 0 and stat(i) == 'pending|||0' and P.snap() == s and '"would": "put"' in (logs('dry') or ''), (stat(i), logs('dry'), o[-300:]))
    ok('창에 연습이라고 보임', '자동 투입: 연습' in o and '연습 025' in o, o[-400:])

@sc
def on():
    reset(); d = pc('on'); i = row(1); c = run(d); o = outp(d); v = P.inv('025')
    ok('켜면 MES 에 투입되고 완료로 바뀜', c == 0 and re.fullmatch(r'synced\|\|\d{11}\|0', stat(i)) and [(r[1], r[2]) for r in v] == [('A1', '2'), ('261230000901', '1')], (stat(i), v, o[-500:]))
    ok('투입번호가 서버와 MES 에서 같음', stat(i).split('|')[2] == v[-1][5], (stat(i), v)); ok('창에 투입 완료가 보임', '투입 완료' in o and '자동 투입: 켜짐' in o, o[-400:])
    ok('기록', 'put:025:%d' % i in (logs('put') or ''), logs('put')); ok('창·기록에 접속 정보가 없음', clean(o) and clean(logf(d)) and clean(logs() or ''))
    j = row(2, no='261223000950', lot='H-950', ago='0 seconds'); c = run(d); v = P.inv('025')
    ok('바로 이어 찍은 코일도 들어감 (앞의 투입이 프로그램 것임을 앎)', stat(j).startswith('synced||') and [(r[1], r[2]) for r in v][-2:] == [('261230000901', '2'), ('261223000950', '1')], (stat(j), v))

@sc
def kiosk_first():
    reset(); d = pc('kf'); i = row(1); P.kiosk('025', '261230000901', 'T26A0001-01-001B'); n = P.issues(); run(d)
    ok('작업자가 키오스크에서 먼저 넣었으면 그대로 완료 (다시 넣지 않음)', stat(i) == 'synced||기존 투입|0' and P.issues() == n, stat(i))
    reset(); d = pc('kf2'); i = row(1, ago='10 minutes'); P.kiosk('025', '261223000950', 'H-950', ago=300); n = P.issues(); run(d)
    ok('찍은 뒤 키오스크에서 다른 코일을 넣었으면 넣지 않음', stat(i).startswith('manual|자동 투입 제외: 찍은 뒤에 MES 에서 다른 코일을 투입함') and P.issues() == n, stat(i))

@sc
def refuse_and_wait():
    reset(); d = pc('rw'); i = row(1, no='NOPE', lot='X'); j = row(2, m='007', no='261223000950', lot='OTHER'); k = row(3, m='009', no='261230000901'); run(d)
    ok('MES 에 없는 입고번호 → 직접 투입으로', stat(i).startswith('manual|자동 투입 제외: MES 에 이 입고번호가 없음'), stat(i))
    ok('로트가 다르면 오류로', stat(j).startswith('error|MES 의 로트가 찍은 코일과 다름'), stat(j))
    ok('작업지시가 없으면 기다림', stat(k) == 'pending|그 설비에 작업지시가 없어 기다리는 중||0', stat(k))
    P.x("update icom_machine set attribute01 = 'WO-9' where machine_code = '009'"); run(d); ok('작업지시가 잡히면 넣음', stat(k).startswith('synced||'), stat(k))
    reset(); d = pc('rw2'); i = row(1); P.x("insert into t_screen (machine_code, wo) values ('025', 'WO-OTHER')"); s = P.snap(); run(d)
    ok('키오스크 화면의 작업지시와 다르면 직접 투입으로 (아무것도 안 바뀜)', stat(i).startswith('manual|자동 투입 제외: MES 의 작업지시가 확인되지 않음') and P.snap() == s, stat(i))

@sc
def proc_fail():
    reset(); d = pc('pf'); i = row(1); P.mode(ng='5.오류:ORA-00060: deadlock detected'); s = P.snap(); run(d, once=1)
    ok('MES 가 일시 오류 → 대기로 돌리고 짧은 사유', stat(i) == 'pending|MES 등록 실패 (ORA-00060)||1' and P.snap() == s, stat(i))
    P.mode(); run(d, once=1); ok('다음 번에 들어감', stat(i).startswith('synced||'), stat(i))
    reset(); d = pc('pf2'); i = row(1); P.mode(ng='재고 수량 확인이 필요합니다.'); run(d, once=1); ok('MES 가 거절 → 직접 투입으로, 사유 전달', stat(i).startswith('manual|자동 투입 제외: MES 가 받지 않음 (재고 수량 확인이 필요합니다.)'), stat(i))
    reset(); d = pc('pf3'); i = row(1); P.mode(ng='권한 없음 %s.IMTL_X (user %s)' % (os.environ['MIA_ORA_USER'].upper(), os.environ['MIA_ORA_USER'])); run(d, once=1); st = stat(i)
    ok('MES 가 돌려준 글에 계정 이름이 있어도 대기 목록(앱에서 읽힘)에는 가려서 남음', st.startswith('manual|자동 투입 제외: MES 가 받지 않음 (권한 없음 (가림).IMTL_X') and clean(st) and clean(logs() or '') and clean(outp(d)), st)

@sc
def machines():
    reset({'mode': 'on', 'machines': ['007']}); d = pc('mc'); i = row(1); j = row(2, m='007', no='261223000950', lot='H-950'); run(d)
    ok('정해 준 설비만 넣음', stat(i) == 'pending|||0' and stat(j).startswith('synced||'), stat(i) + ' / ' + stat(j))

@sc
def takeover():
    reset(); d = pc('to'); a = start(d); time.sleep(4); ok('첫 창이 돌고 있음', a.poll() is None and star() == 't', outp(d)[-300:])
    b = start(d); t = time.time()
    while a.poll() is None and time.time() - t < 30: time.sleep(0.5)
    ok('새 판을 실행하면 옛 창이 스스로 꺼짐 (창을 바로 닫으라는 값 3)', a.poll() == 3 and '새 판에게 넘기고 끔' in logf(d), a.poll()); time.sleep(4)
    ok('새 창이 이어서 일함 (쉬지 않음)', b.poll() is None and star() == 't' and '다른 PC' not in outp(d).split('이미 실행 중인 창을 닫고 이어받습니다')[-1], outp(d)[-400:])
    i = row(1); time.sleep(4); ok('이어받은 창이 투입함', stat(i).startswith('synced||'), stat(i))
    b.send_signal(signal.SIGINT); b.wait(timeout=20); ok('Ctrl+C 로 끄면 꺼짐 표시', b.returncode == 0 and star('state') == 'bye', (b.returncode, star('state')))

@sc
def two_pcs():
    reset(); d1 = pc('pc1'); d2 = pc('pc2'); a = start(d1); time.sleep(4); b = start(d2); time.sleep(4); i = row(1); time.sleep(4)
    ok('두 PC 에서 켜도 한 곳만 일함 (한 번만 들어감)', stat(i).startswith('synced||') and P.issues() == 2 and '이미 돌고 있어 쉽니다' in outp(d2) and '이미 돌고 있어' not in outp(d1), (stat(i), P.issues(), outp(d2)[-300:]))
    for p in (a, b): p.send_signal(signal.SIGINT)
    for p in (a, b): p.wait(timeout=20)

@sc
def bad_login():
    reset(); d = pc('pw', pw='WrongPw9'); i = row(1); c = run(d, once=4); o = outp(d)
    ok('비밀번호가 틀리면 멈춰 있고 넣지 않음', c == 0 and stat(i) == 'pending|||0' and 'MES 접속: 거부됨' in o and star('state') == 'bye', o[-400:])
    h = logs('hello') or ''; ok('계정 거부를 서버에서 알 수 있음', h.count('hello:*') == 1 and '계정이 거부됨' in h and '"err": "ORA-01017"' in h, h)
    ok('다음에 켤 때 동기화 프로그램을 다시 찾도록 기억을 지움', not os.path.exists(d + '/local/MesAutoInput/found.txt'))
    ok('틀린 비밀번호가 어디에도 남지 않음', 'WrongPw9' not in o + logf(d) + (logs() or ''))

@sc
def db_off():
    reset(); d = pc('dbo'); m = d + '/desk/mes_monitor_20260724_1.py'; t = open(m, encoding='utf-8').read().replace('PORT = %s' % port, 'PORT = 1'); open(m, 'w', encoding='utf-8').write(t); i = row(1); c = run(d, once=2); o = outp(d)
    ok('MES 에 붙지 못하면 넣지 않고 계속 기다림 (오류 번호만 보임)', c == 0 and stat(i) == 'pending|||0' and re.search(r'MES 접속: 안 됨 \(계속 다시 해 봅니다\) · (?:DPY|ORA|DPI)-\d+', o) and clean(o), o[-400:])
    h = logs('hello') or ''; ok('서버 기록에도 오류 번호', '"err": "' in h and '"ready": false' in h and clean(h), h)

@sc
def connector():
    """접속 정보가 여럿일 때 : 거부된 계정은 다시 해 보지 않는다 (계정 잠김 방지)"""
    calls = []
    class D:
        @staticmethod
        def connect(user=None, password=None, dsn=None):
            calls.append(user)
            if user == 'bad': raise Exception('ORA-01017: invalid username/password; logon denied')
            if user == 'off': raise Exception('ORA-12541: TNS:no listener')
            return 'conn-' + user
    c = M.connector(D, [{'user': 'bad', 'password': 'x', 'dsn': 'd'}, {'user': 'good', 'password': 'y', 'dsn': 'd'}])
    r = [c(), c(), c()]; ok('거부된 계정은 한 번만 해 보고, 되는 계정을 계속 씀', r == ['conn-good'] * 3 and calls == ['bad', 'good', 'good', 'good'], calls)
    del calls[:]; c = M.connector(D, [{'user': 'bad', 'password': 'x', 'dsn': 'd'}]); e = []
    for _ in range(4):
        try: c()
        except Exception as x: e.append(str(x))
    ok('모두 거부되면 더는 접속해 보지 않음 (거부 오류로 알림)', calls == ['bad'] and len(e) == 4 and all('ORA-01017' in x for x in e), (calls, e))
    del calls[:]; c = M.connector(D, [{'user': 'bad', 'password': 'x', 'dsn': 'd'}, {'user': 'off', 'password': 'y', 'dsn': 'd'}]); e = []
    for _ in range(3):
        try: c()
        except Exception as x: e.append(str(x))
    ok('꺼져 있는 쪽은 계속 다시 해 보되 거부된 쪽은 한 번만', calls == ['bad', 'off', 'off', 'off'] and all('ORA-12541' in x for x in e), (calls, e))

@sc
def autostart():
    """PC 를 켤 때 자동 시작 (윈도우 전용 부분을 흉내 내어 본다)"""
    d = os.path.join(DIR, 'as'); os.makedirs(d + '/dl'); bat = d + '/dl/MES자동투입.bat'; shutil.copyfile(BAT, bat)
    old = (M.WIN, M.SELF, M.HOME, M.STARTUP, M.ask_yes, M.say); env = {k: os.environ.get(k) for k in ('LOCALAPPDATA', 'APPDATA', 'MIA_ONCE')}
    try:
        M.WIN, M.SELF, M.HOME, M.STARTUP, M.say = True, bat, d + '/local/MesAutoInput', d + '/roaming/Startup/mes_auto_input.bat', lambda *a: None
        os.environ['LOCALAPPDATA'] = d + '/local'; os.environ['APPDATA'] = d + '/roaming'; os.environ.pop('MIA_ONCE', None); L = []
        M.ask_yes = lambda wait=90: None; M.setup_autostart(L.append)
        ok('답이 없으면 등록하지 않고 다음에 다시 묻는다', not os.path.exists(M.STARTUP) and not os.path.exists(M.HOME + '/autostart.txt'))
        M.ask_yes = lambda wait=90: True; M.setup_autostart(L.append); st = open(M.STARTUP, 'rb').read()
        ok('예 → 사본을 두고 시작프로그램에 등록', open(M.installed(), 'rb').read() == open(bat, 'rb').read() and open(M.HOME + '/autostart.txt').read() == 'yes')
        ok('시작프로그램 파일 : 영문만 · 윈도우 줄바꿈 · 사본을 작은 창으로 켠다', st.isascii() and st.count(b'\r\n') == st.count(b'\n') == 4 and b'start "MES" /min cmd /c mes_auto_input.bat' in st
           and b'cd /d "%LOCALAPPDATA%\\MesAutoInput" 2>nul || exit /b' in st, st)
        n = [0]; M.ask_yes = lambda wait=90: n.__setitem__(0, n[0] + 1); M.setup_autostart(L.append); ok('한 번 등록하면 다시 묻지 않음', n[0] == 0)
        open(bat, 'ab').write(b'\r\n# new version\r\n'); M.setup_autostart(L.append)
        ok('새 판을 실행하면 사본도 새 판으로', open(M.installed(), 'rb').read() == open(bat, 'rb').read() and any('새 판' in x for x in L) and not os.path.exists(M.installed() + '.new'), L)
        M.SELF = M.installed(); M.setup_autostart(L.append); ok('사본 자신을 실행했을 때는 그대로', open(M.installed(), 'rb').read() == open(bat, 'rb').read())
        shutil.rmtree(M.HOME); os.remove(M.STARTUP); M.SELF = bat; M.ask_yes = lambda wait=90: False; M.setup_autostart(L.append)
        ok('아니오 → 등록하지 않고 다시 묻지 않음', not os.path.exists(M.STARTUP) and open(M.HOME + '/autostart.txt').read() == 'no' and not os.path.exists(M.installed()))
        M.autostart(True); M.autostart(False); ok('해제하면 둘 다 지움', not os.path.exists(M.STARTUP) and not os.path.exists(M.installed()))
    finally:
        M.WIN, M.SELF, M.HOME, M.STARTUP, M.ask_yes, M.say = old
        for k, v in env.items(): os.environ.pop(k, None) if v is None else os.environ.__setitem__(k, v)

@sc
def bat_header():
    """배치 머리 : 과장님 PC 에서 이미 돌아간 확인 도구(tools/MES연동확인.bat)와 같은 방식인가"""
    raw = open(BAT, 'rb').read(); head = raw.split(b'#==MOD core==#')[0]; lines = head.decode('ascii').split('\r\n')
    ok('BOM 없음 · 머리는 영문만 · 줄바꿈은 모두 윈도우식', not raw.startswith(b'\xef\xbb\xbf') and head.isascii() and raw.count(b'\n') == raw.count(b'\r\n'))
    ref = open(os.path.join(os.path.dirname(AG), 'MES연동확인.bat'), 'rb').read().decode('utf-8').split('\r\n')
    same = [l.replace('MLC_', 'MIA_') for l in ref[5:13]]; ok('파이썬을 찾는 8줄은 확인 도구와 글자까지 같음', lines[5:13] == same and lines[4] == 'set "MIA_SELF=%~f0"', lines[5:13])
    run_ = [l for l in lines if l.startswith('"%PY%" -X utf8 -c "')]; code = run_[0][len('"%PY%" -X utf8 -c "'):-1] if run_ else ''
    ok('실행 줄 : 따옴표 · 퍼센트 · 꺾쇠 · 느낌표가 안에 없고 소스의 BOOT 와 같음', len(run_) == 1 and run_[0].endswith('"') and code == M.BOOT and not set('"%^!') & set(code), run_)
    i = lines.index(run_[0]); ok('새 판에게 넘기고 끝났을 때(값 3)는 기다리지 않고 창을 닫는다', lines[i + 1] == 'if "%ERRORLEVEL%"=="3" exit /b 0' and 'pause' in lines[lines.index(':fin') + 2], lines[i + 1:i + 3])
    ok('파이썬 부분은 모듈 4개가 순서대로', re.findall(rb'(?m)^#==MOD (\w+)==#\r$', raw) == [b'core', b'login', b'pimmes', b'main'])
    ok('묶인 파일에 접속 정보가 없음 (공개 열쇠 1개뿐)', len(re.findall(rb'eyJ[\w-]{20,}\.[\w-]+\.[\w-]+', raw)) == 1 and b'"role":"anon"' in __import__('base64').urlsafe_b64decode(re.search(rb'eyJ[\w-]+\.([\w-]+)\.', raw).group(1) + b'==')
       and not re.search(rb'\b\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}\b', raw.replace(b'127.0.0.1', b'')) and not re.search(rb'(?i)password\s*=\s*[\'"][^\'"]+[\'"]', raw))

@sc
def no_program():
    reset(); d = pc('np', mon=False); c = run(d); o = outp(d)
    ok('동기화 프로그램이 없으면 까닭을 말하고 끝냄', c == 1 and '찾지 못했습니다' in o and star('state') == '', (c, o[-300:]))

if __name__ == '__main__':
    t0 = time.time(); P.build()
    try:
        for n in (sys.argv[1:] or list(T)):
            try: T[n]()
            except Exception: import traceback; ok(n + ' (시험이 멈춤)', False, traceback.format_exc()[-600:])
    finally:
        for p in PROCS:
            if p.poll() is None: p.kill()
        srv.terminate()
    for n, c, x in R: print(('  ○ ' if c else '  ✗ ') + n + ('' if c else '\n        ' + str(x)[:700]))
    bad = sum(1 for _, c, _ in R if not c); print('통과 %d / 실패 %d (%d초)' % (len(R) - bad, bad, time.time() - t0)); sys.exit(1 if bad else 0)
