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
