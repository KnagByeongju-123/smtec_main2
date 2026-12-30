# 투입 프로그램 흐름 시험 : 실제 서버 함수(시험용 DB) + 가짜 PIMMES.  python3 test_flow.py [시나리오…]
import subprocess, sys, json, time, os, threading, socket, tempfile
HERE = os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0, HERE); sys.path.insert(0, os.path.dirname(HERE)); sys.path.insert(0, os.environ.get('MIA_CORE', os.path.dirname(HERE)))
from _env import psql, SQL
import core; from core import Agent, Sb, Down, Unknown, Refuse; from fake import FakePimmes
DB = os.environ.get('MIA_DB', 'postgres'); PORT = int(os.environ.get('MIA_PORT', '5611')); DIR = tempfile.mkdtemp(prefix='mia_')
def q(sql):
    p = psql(DB, sql)
    assert p.returncode == 0, p.stderr[:300]
    return p.stdout.strip()
q(open(HERE + '/base.sql', encoding='utf-8').read()); q(open(SQL, encoding='utf-8').read())
srv = subprocess.Popen([sys.executable, HERE + '/rpc_server.py', str(PORT), DB, DIR], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
for _ in range(50):
    try: socket.create_connection(('127.0.0.1', PORT), timeout=0.2).close(); break
    except OSError: time.sleep(0.1)
def net(m=''): open(DIR+'/net.txt','w').write(m)
def mode(v): q("delete from kv_store" if v is None else f"insert into kv_store values('mes_input_link_v1','{json.dumps(v)}') on conflict(key) do update set value=excluded.value")
def reset(): net(''); q("truncate mes_material_input restart identity; delete from material_attachment; delete from raw_receipt; delete from kiosk_helper; truncate kiosk_input_log restart identity"); mode({'mode':'on'})
def row(att, no='261223000933', lot='SB49516-3', st='pending', ago='1 minute', m='007', made=None):
    q(f"insert into material_attachment values({att},'attached',null) on conflict(id) do update set status='attached'")
    return int(q(f"insert into mes_material_input(attachment_id,machine_code,receipt_no,heat_no,net_weight,input_time,status,created_at) values({att},'{m}','{no}','{lot}',444,now()-interval '{ago}','{st}',now()-interval '{made or ago}') returning id"))
def stat(i): return q(f"select status||'|'||coalesce(error_msg,'')||'|'||coalesce(mes_result,'')||'|'||retry_count from mes_material_input where id={i}")
def star(c='active(k)'): return q(f"select {c} from kiosk_helper k where machine_code='*'")
def logs(k=None): return q("select string_agg(kind||':'||machine_code||':'||coalesce(input_id::text,'')||':'||coalesce(data::text,''),' ## ' order by id) from kiosk_input_log"+(f" where kind='{k}'" if k else ''))
def mk(inst='PC1', pm=None):
    pm = pm or FakePimmes(); pm.wo.update({'007':'WO26B03P3425','017':'WO26B03P3500'}); pm.receipt('261223000933','SB49516-3'); pm.receipt('261223000934','SB49516-4'); pm.receipt('261223000940','X-1')
    L = []; a = Agent(Sb(f'http://127.0.0.1:{PORT}', 'eyJtest'), pm, inst, L.append); a.L = L; return a, pm
R = []; ok = lambda n, c, x='': R.append((n, bool(c), x))
T = {}
def sc(f): T[f.__name__] = f; return f

@sc
def basic():
    reset(); a, pm = mk(); pm.add('007', '261220000111', ago=3600); i = row(1); g = a.step()
    ok('한 번에 투입 완료', stat(i).startswith('synced||2612300') and pm.on('007') == '261223000933', stat(i)); ok('이전 코일은 끝남', [x['off'] is not None for x in pm.inp] == [True, False]); ok('쉬는 간격 5초', g == 5, g)
    ok('살아 있음 표시', star() == 't' and star('state') in ('off', 'on')); a.step(); ok('두 번째에는 넣을 것 없음', len(pm.inp) == 2 and star('state') == 'on'); ok('기록', 'put:007:%d' % i in (logs('put') or ''), logs())
@sc
def empty_machine():
    reset(); a, pm = mk(); i = row(1); a.step(); ok('빈 설비에도 투입', stat(i).startswith('synced') and pm.on('007') == '261223000933', stat(i))
@sc
def already():
    reset(); a, pm = mk(); pm.add('007', '261223000933', ago=20); i = row(1); a.step(); ok('작업자가 먼저 투입했으면 그대로 완료', stat(i) == 'synced||기존 투입|0' and len(pm.inp) == 1 and 'put' not in pm.calls, stat(i))
@sc
def later_kiosk():
    reset(); a, pm = mk(); i = row(1, ago='10 minutes'); pm.add('007', '261223000934', ago=300); a.step(); ok('찍은 뒤 키오스크에서 다른 코일을 투입했으면 넣지 않음', stat(i).startswith('manual|자동 투입 제외: 찍은 뒤에 MES') and pm.on('007') == '261223000934' and 'put' not in pm.calls, stat(i))
@sc
def earlier_kiosk():
    reset(); a, pm = mk(); pm.add('007', '261223000934', ago=900); i = row(1, ago='10 minutes'); a.step(); ok('찍기 전의 키오스크 투입은 상관없음', stat(i).startswith('synced') and pm.on('007') == '261223000933', stat(i))
@sc
def near_time():
    for ago, put in ((66, False), (75, True)):   # 찍은 것은 60초 전
        reset(); a, pm = mk(); pm.add('007', '261223000934', ago=ago); i = row(1); a.step(); ok(f'찍기 {ago-60}초 전의 MES 투입 → {"넣는다" if put else "가리지 않고 직접으로"}', stat(i).startswith('synced' if put else 'manual'), stat(i))
@sc
def clock_skew():
    for sk in (-600, 600):   # PIMMES 시계가 10분 느리거나 빠름
        reset(); a, pm = mk(pm=FakePimmes(skew=sk)); pm.add('007', '261223000934', ago=900); i = row(1, ago='10 minutes'); a.step(); ok(f'PIMMES 시계가 {sk}초 달라도 앞의 투입은 앞으로 본다', stat(i).startswith('synced'), stat(i))
        reset(); a, pm = mk(pm=FakePimmes(skew=sk)); i = row(1, ago='10 minutes'); pm.add('007', '261223000934', ago=300); a.step(); ok(f'PIMMES 시계가 {sk}초 달라도 뒤의 투입은 뒤로 본다', stat(i).startswith('manual'), stat(i))
@sc
def phone_clock():
    reset(); a, pm = mk(); pm.add('007', '261223000934', ago=300); i = row(1, ago='3 hours', made='10 seconds'); a.step(); ok('휴대폰 시계가 3시간 늦어도 서버가 받은 시각으로 판단', stat(i).startswith('synced'), stat(i))
    reset(); a, pm = mk(); i = row(1, ago='1 second', made='10 minutes'); pm.add('007', '261223000934', ago=300); a.step(); ok('휴대폰 시계가 빨라도 마찬가지', stat(i).startswith('manual'), stat(i))
@sc
def coil_state():
    for n, f, st in (('없는 입고번호', lambda pm: pm.rc.pop('261223000933'), 'manual|자동 투입 제외: MES 에 이 입고번호가 없음'), ('다 쓴 코일', lambda pm: (pm.add('017', '261223000933', ago=9000), pm.add('017', '261223000940', ago=8000)), 'manual|자동 투입 제외: MES 에서 이미 다 쓴 코일'),
                     ('다른 설비에 걸린 코일', lambda pm: pm.add('017', '261223000933', ago=9000), 'manual|자동 투입 제외: MES 에서 이미 다른 설비에 걸려 있음'), ('분할된 코일', lambda pm: pm.rc['261223000933'].update(divide='Y'), 'manual|자동 투입 제외: MES 에서 분할된 코일'),
                     ('재고에 없는 코일', lambda pm: pm.rc['261223000933'].update(io='2'), 'manual|자동 투입 제외: MES 재고에 없는 코일'), ('로트가 다름', lambda pm: pm.rc['261223000933'].update(heat_no='ZZ-9'), 'error|MES 의 로트가 찍은 코일과 다름')):
        reset(); a, pm = mk(); f(pm); n0 = len(pm.inp); i = row(1); a.step(); ok(f'{n} → 넣지 않음', stat(i).startswith(st) and len(pm.inp) == n0 and 'put' not in pm.calls, stat(i))
    reset(); a, pm = mk(); pm.rc['261223000933']['heat_no'] = ' sb49516-3 '; i = row(1); a.step(); ok('로트 글자의 대소문자·빈칸 차이는 같은 것으로', stat(i).startswith('synced'), stat(i))
@sc
def no_wo():
    reset(); a, pm = mk(); pm.wo.pop('007'); i = row(1); a.step(); ok('작업지시가 없으면 기다림(까닭 표시, 횟수 그대로)', stat(i) == 'pending|그 설비에 작업지시가 없어 기다리는 중||0' and 'put' not in pm.calls, stat(i)); a.step(); a.step(); ok('계속 기다림', stat(i).endswith('|0'))
    pm.wo['007'] = 'WO9'; a.step(); ok('작업지시가 잡히면 넣는다', stat(i).startswith('synced||2612300') and pm.inp[-1]['wo'] == 'WO9', stat(i))
@sc
def down():
    reset(); a, pm = mk(); i = row(1); pm.down = True; a.step(); ok('PIMMES 가 멈추면 그대로 대기', stat(i) == 'pending|||0' and star() == 'f' and star('state') == 'db', stat(i) + star('state')); a.step(); ok('멈춘 동안 아무것도 안 바뀜', stat(i) == 'pending|||0')
    pm.down = False; a.step(); ok('살아나면 넣는다', stat(i).startswith('synced') and star() == 't', stat(i))
@sc
def down_mid():
    reset(); a, pm = mk(); i = row(1); j = row(2, m='017', no='261223000940', lot='X-1'); n = [0]
    def cur(mc, f=pm.current):
        n[0] += 1
        if n[0] == 2: pm.down = True
        return f(mc)
    pm.current = cur; a.step(); ok('도는 중에 PIMMES 가 멈추면 남은 것은 다음 번에', stat(i).startswith('synced||기존 투입') is False and stat(j) == 'pending|||0', stat(i) + ' / ' + stat(j)); pm.down = False; a.step(); a.step(); ok('살아나면 모두 완료', stat(i).startswith('synced') and stat(j).startswith('synced'), stat(i) + ' / ' + stat(j)); ok('두 번 넣지 않음', len(pm.inp) == 2, len(pm.inp))
@sc
def fail_retry():
    reset(); a, pm = mk(); i = row(1); pm.fail = [Exception('ORA-00001: unique constraint (PIM.PK_X) violated at 198.51.100.7'), Exception('ORA-01400: cannot insert NULL into ("PIM"."T"."C")'), ValueError('x')]
    a.step(); ok('등록 실패 1번째 → 대기 + 짧은 사유', stat(i) == 'pending|MES 등록 실패 (ORA-00001)||1', stat(i)); a.step(); ok('2번째', stat(i) == 'pending|MES 등록 실패 (ORA-01400)||2', stat(i)); a.step(); ok('3번째 → 오류로 두고 멈춤', stat(i) == 'error|MES 등록 실패 (ValueError)||2', stat(i))
    a.step(); ok('오류가 된 뒤에는 다시 하지 않음', pm.calls.count('put') == 3 and len(pm.inp) == 0, pm.calls.count('put')); ok('대기 목록에 주소·표 이름이 남지 않음', '198.51' not in stat(i) and 'PIM' not in stat(i)); L = logs('fail') or ''; ok('자세한 기록에는 오류 내용이 남되 주소는 가려짐', 'unique constraint' in L and '198.51.100.7' not in L and '(주소)' in L, L[:300])
@sc
def fail_then_ok():
    reset(); a, pm = mk(); i = row(1); pm.fail = [Exception('ORA-00060: deadlock detected')]; a.step(); a.step(); ok('한 번 실패한 뒤 다음 번에 들어감', stat(i).startswith('synced||2612300') and stat(i).endswith('|1') and len(pm.inp) == 1, stat(i))
@sc
def lost_after():
    reset(); a, pm = mk(); i = row(1); pm.fail = ['lost-after']; a.step(); ok('등록 도중 끊김(실제로는 들어감) → 처리 중으로 둠', stat(i) == 'processing|||0' and len(pm.inp) == 1, stat(i)); a.step(); ok('다음 번에 PIMMES 를 읽어 완료 처리(투입번호도 남김), 두 번 넣지 않음', stat(i) == 'synced||%s|0' % pm.inp[0]['key'] and len(pm.inp) == 1, stat(i))
@sc
def lost_before():
    reset(); a, pm = mk(); i = row(1); pm.fail = ['lost-before']; a.step(); ok('등록 도중 끊김(안 들어감) → 처리 중으로 둠', stat(i) == 'processing|||0' and len(pm.inp) == 0, stat(i)); a.step(); ok('다음 번에 넣는다', stat(i).startswith('synced||2612300') and len(pm.inp) == 1, stat(i))
@sc
def crashed():
    reset(); a, pm = mk(); i = row(1, st='processing'); a.step(); ok('처리 중에 꺼졌던 것(안 들어감) → 넣는다', stat(i).startswith('synced||2612300') and len(pm.inp) == 1, stat(i))
    reset(); a, pm = mk(); i = row(1, st='processing'); pm.add('007', '261223000933', ago=5); a.step(); ok('처리 중에 꺼졌던 것(작업자가 넣음) → 완료만', stat(i) == 'synced||기존 투입|0' and len(pm.inp) == 1, stat(i))
@sc
def cancelled():
    reset(); a, pm = mk(); i = row(1); f = pm.work_order
    def wo(mc): q(f"update mes_material_input set status='cancelled' where id={i}"); return f(mc)
    pm.work_order = wo; a.step(); ok('판단하는 사이 취소되면 넣지 않음', stat(i).startswith('cancelled') and len(pm.inp) == 0 and 'put' not in pm.calls, stat(i))
@sc
def refuse_in_put():
    reset(); a, pm = mk(); i = row(1); f = pm.work_order
    def wo(mc): r = f(mc); pm.add('017', '261223000933'); return r      # 확인한 직후 누가 다른 설비에 걸었다
    pm.work_order = wo; a.step(); ok('등록 직전에 다시 확인해서 안 되면 직접으로', stat(i).startswith('manual|자동 투입 제외: MES 에서 이미 다른 설비에 걸려 있음') and pm.on('007') is None, stat(i))
@sc
def next_coil_mid():
    reset(); a, pm = mk(); i = row(1); j = [0]
    def slow(): j[0] = row(2, no='261223000934', lot='SB49516-4', ago='0 seconds'); q("select mes_agent_poll('PC1','0.9',true,'on')")   # 넣는 사이 다음 코일을 찍음 → 서버가 앞의 것을 manual 로
    pm.slow = slow; a.step(); pm.slow = None; ok('넣는 사이 다음 코일을 찍어도 앞의 것은 완료로 남음', stat(i).startswith('synced||2612300'), stat(i)); a.step(); ok('다음 번에 뒤의 코일이 들어감', stat(j[0]).startswith('synced') and pm.on('007') == '261223000934' and len(pm.inp) == 2, stat(j[0]))
@sc
def own_after_scan():
    for mark in (True, False):   # 투입 기록에 표시를 남길 수 있는 경우 / 없어서 서버가 알려 주는 투입번호로 가리는 경우
        reset(); a, pm = mk(); pm.mark = mark; i = row(1); a.step(); j = row(2, no='261223000934', lot='SB49516-4', ago='0 seconds', made='3 seconds'); a.step()
        ok(f'프로그램이 앞 코일을 넣은 직후에 찍은 코일도 들어간다 (표시 {"있음" if mark else "없음"})', stat(j).startswith('synced||2612300') and pm.on('007') == '261223000934', stat(j))
    reset(); a, pm = mk(); pm.mark = False; i = row(1); a.step(); q(f"update mes_material_input set mes_result='기존 투입' where id={i}"); j = row(2, no='261223000934', lot='SB49516-4', ago='0 seconds', made='3 seconds'); a.step()
    ok('누가 넣었는지 알 수 없는 투입이 찍은 시각과 겹치면 직접으로', stat(j).startswith('manual|자동 투입 제외: 찍은 뒤에 MES'), stat(j))
    reset(); a, pm = mk(); i = row(1); a.step(); pm.add('007', '261223000940', ago=0); j = row(2, no='261223000934', lot='SB49516-4', ago='0 seconds', made='30 seconds'); a.step()
    ok('프로그램이 넣은 뒤 키오스크에서 또 다른 코일을 걸었으면 그쪽이 맞다', stat(j).startswith('manual') and pm.on('007') == '261223000940', stat(j))
@sc
def verify_mismatch():
    reset(); a, pm = mk(); i = row(1); pm.nochange = True; a.step(); ok('등록했는데 설비의 코일이 안 바뀌면 오류로 두고', stat(i).startswith('error|등록했지만 설비에 걸린 코일이 바뀌지 않음'), stat(i)); a.step(); ok('다시 넣지 않는다', pm.calls.count('put') == 1)
@sc
def dry():
    reset(); mode({'mode':'dry'}); a, pm = mk(); i = row(1); j = row(2, m='017', no='999', lot='?'); a.step(); a.step(); a.step()
    ok('연습: 대기 목록과 PIMMES 를 바꾸지 않음', stat(i) == 'pending|||0' and stat(j) == 'pending|||0' and len(pm.inp) == 0 and 'put' not in pm.calls, stat(i)); L = logs('dry') or ''; ok('연습: 어떻게 할지 한 번씩만 기록', L.count('dry:') == 2 and '"would": "put"' in L and '"would": "manual"' in L, L[:400]); ok('연습 중에는 완료 화면이 자동으로 안내하지 않게 상태가 dry', star('state') == 'dry')
@sc
def off():
    for v in (None, {'mode':'off'}, {'mode':'on','machines':['017']}):
        reset(); mode(v); a, pm = mk(); i = row(1); g = a.step(); a.step(); ok(f'꺼짐/다른 설비 {v} → 아무것도 안 함', stat(i) == 'pending|||0' and len(pm.inp) == 0 and 'current' not in pm.calls and g == (5 if v and v.get('mode') == 'on' else 20), f'{stat(i)} {g} {pm.calls}')
@sc
def machines():
    reset(); mode({'mode':'on','machines':['017']}); a, pm = mk(); i = row(1); j = row(2, m='017', no='261223000940', lot='X-1'); a.step(); ok('켠 설비만 넣는다', stat(i) == 'pending|||0' and stat(j).startswith('synced') and pm.on('007') is None, stat(i) + stat(j))
@sc
def many():
    reset(); a, pm = mk(); i = row(1); j = row(2, m='017', no='261223000940', lot='X-1'); pm.fail = [Exception('ORA-00001')]; a.step(); ok('한 설비가 실패해도 다른 설비는 들어감', stat(i).startswith('pending|MES 등록 실패') and stat(j).startswith('synced'), stat(i) + ' / ' + stat(j))
    reset(); a, pm = mk(); i = row(1); j = row(2, m='017', no='261223000940', lot='X-1'); f = pm.coil
    def coil(no):
        if no == '261223000933': raise RuntimeError('뜻밖의 오류')
        return f(no)
    pm.coil = coil; a.step(); ok('한 설비에서 뜻밖의 오류가 나도 다른 설비는 들어감', stat(i) == 'pending|||0' and stat(j).startswith('synced'), stat(i) + ' / ' + stat(j))
@sc
def two():
    reset(); a, pm = mk('PC1'); b, _ = mk('PC2', pm); i = row(1); g = b.step() if a.step() else None; ok('두 번째 PC 는 쉰다', b.mode == 'other' and g == 20 and len(pm.inp) == 1, b.mode); j = row(2, no='261223000934', lot='SB49516-4', ago='0 seconds'); b.step(); ok('쉬는 쪽은 넣지 않는다', stat(j) == 'pending|||0'); a.step(); ok('먼저 온 쪽이 넣는다', stat(j).startswith('synced') and len(pm.inp) == 2)
    a.bye(); ok('끄면 곧바로 꺼짐 표시', star() == 'f' and star('state') == 'bye'); k = row(3, no='261223000940', lot='X-1', ago='0 seconds'); b.step(); b.step(); ok('끈 뒤에는 다른 쪽이 이어받아 넣는다', stat(k).startswith('synced') and star('inst') == 'PC2' and pm.on('007') == '261223000940', stat(k))
@sc
def server_down():
    reset(); a, pm = mk(); i = row(1); net('down'); g = a.step(); ok('서버가 응답하지 않으면 아무것도 안 함', len(pm.inp) == 0 and g == 20 and 'current' not in pm.calls, g); net('500'); a.step(); ok('서버 오류도 마찬가지', len(pm.inp) == 0); net(''); a.step(); ok('살아나면 넣는다', stat(i).startswith('synced'))
@sc
def result_lost():
    reset(); a, pm = mk(); i = row(1); f = a.sb.rpc; n = [0]
    def rpc(fn, args):
        if fn == 'kiosk_result' and args['p_status'] == 'synced' and not n[0]: n[0] = 1; raise OSError('timed out')
        return f(fn, args)
    a.sb.rpc = rpc; a.step(); ok('넣고 나서 결과를 못 남김 → 처리 중으로 남음', stat(i) == 'processing|||0' and len(pm.inp) == 1, stat(i)); a.step(); ok('다음 번에 완료 처리, 두 번 넣지 않음', stat(i) == 'synced||%s|0' % pm.inp[0]['key'] and len(pm.inp) == 1, stat(i))
@sc
def claim_lost():
    reset(); a, pm = mk(); i = row(1); f = a.sb.rpc; n = [0]
    def rpc(fn, args):
        r = f(fn, args)
        if fn == 'kiosk_result' and args['p_status'] == 'processing' and not n[0]: n[0] = 1; raise OSError('timed out')
        return r
    a.sb.rpc = rpc; a.step(); ok('잡았다는 답을 못 받으면 넣지 않는다', len(pm.inp) == 0 and stat(i) == 'processing|||0', stat(i)); a.step(); ok('다음 번에 넣는다', stat(i).startswith('synced') and len(pm.inp) == 1, stat(i))
@sc
def every():
    reset(); mode({'mode':'on','every':12}); a, pm = mk(); ok('서버가 정한 간격', a.step() == 12)
    for v, want in ((1, 3), (500, 60), ('7', 5), (True, 5), (None, 5), (7.6, 7)): mode({'mode':'on','every':v}); g = a.step(); ok(f'간격 {v!r} → {want}초', g == want, g)
@sc
def runloop():
    reset(); a, pm = mk(); i = row(1); ev = threading.Event(); gaps = []
    def sl(g): gaps.append(g); len(gaps) >= 2 and ev.set()
    core.run(a, ev, sl); ok('되풀이하다 끄면 꺼짐 표시를 남김', stat(i).startswith('synced') and gaps == [5, 5] and star('state') == 'bye' and star() == 'f', f'{gaps} {star("state")}')
    reset(); a, pm = mk(); a.step = lambda: (_ for _ in ()).throw(RuntimeError('x')); ev = threading.Event(); gaps = []; core.run(a, ev, lambda g: (gaps.append(g), ev.set())); ok('뜻밖의 오류에도 죽지 않고 쉬었다 다시', gaps == [20], gaps)
@sc
def scrubbing():
    s = core.scrub('DPY-6005: cannot connect to database (CONNECTION_ID=x). host 192.0.2.12:1521 user=pim password=Secret1 pim/Secret1@192.0.2.12/XE key eyJhbGciOiJIUzI1NiJ9.abc.def')
    ok('기록에서 주소·계정·비밀번호·열쇠를 지움', all(x not in s for x in ('192.0.2', 'Secret1', 'eyJhbGci')) and 'DPY-6005' in s, s); ok('짧은 사유는 오류 번호만', core.short(Exception('ORA-12541: TNS:no listener at 203.0.113.5')) == 'MES 등록 실패 (ORA-12541)' and core.short(KeyError('a b')) == 'MES 등록 실패 (KeyError)')

only = sys.argv[1:]; t0 = time.time()
try:
    for n, f in T.items():
        if only and n not in only: continue
        k = len(R)
        try: f()
        except Exception as e: import traceback; ok(n + ' (시험이 멈춤)', False, traceback.format_exc()[-500:])
finally: srv.terminate()
for n, c, x in R: print(('  ○ ' if c else '  ✗ ') + n + ('' if c else '\n        ' + str(x)[:400]))
bad = sum(1 for _, c, _ in R if not c); print(f'통과 {len(R)-bad} / 실패 {bad} ({time.time()-t0:.0f}초)'); sys.exit(1 if bad else 0)
