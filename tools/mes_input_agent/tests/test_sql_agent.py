# 사무실 PC 프로그램용 서버 함수 확인 : python3 test_sql_agent.py
import subprocess,sys,json,re,os
HERE=os.path.dirname(os.path.abspath(__file__)); sys.path.insert(0,HERE)
from _env import psql, SQL as F
DB=os.environ.get('MIA_DB','postgres')
def q(sql,anon=False):
    p=psql(DB,('set role anon;' if anon else '')+sql)
    if p.returncode: return 'ERR '+p.stderr.strip()[:200]
    return p.stdout.strip()
q(open(HERE+'/base.sql',encoding='utf-8').read()); e=q(open(F,encoding='utf-8').read()); assert not e.startswith('ERR'),e
e=q(open(F,encoding='utf-8').read()); ok=bad=0; fails=[]
def t(name,c):
    global ok,bad
    if c: ok+=1
    else: bad+=1; fails.append(name)
def poll(inst='A1',ready=True,st='on',anon=True,ver='1.0'):
    r=q(f"select mes_agent_poll({'null' if inst is None else repr(inst)},'{ver}',{str(ready).lower()},'{st}')",anon); return json.loads(r) if r[:1]=='{' else {'err':r}
def kpoll(m='007',ready=True,st='on'): return json.loads(q(f"select kiosk_poll('{m}','1.0',{str(ready).lower()},'{st}')",True))
def mode(v): q("delete from kv_store" if v is None else f"insert into kv_store values('mes_input_link_v1','{json.dumps(v)}') on conflict(key) do update set value=excluded.value")
def reset(): q("truncate mes_material_input restart identity; delete from material_attachment; delete from raw_receipt; delete from kiosk_helper; truncate kiosk_input_log restart identity")
def row(att=None,no='261223000933',lot='SB49516-3',st='pending',ago='1 minute',m='007',ast='attached',sc='null'):
    if att: q(f"insert into material_attachment values({att},'{ast}',{sc}) on conflict(id) do update set status=excluded.status,spec_check=excluded.spec_check")
    return int(q(f"insert into mes_material_input(attachment_id,machine_code,receipt_no,heat_no,net_weight,input_time,status) values({att or 'null'},'{m}',{'null' if no is None else repr(no)},'{lot}',444,now()-interval '{ago}','{st}') returning id"))
def stat(i): return q(f"select status||'|'||coalesce(error_msg,'') from mes_material_input where id={i}")
def ids(r): return [x['id'] for x in r.get('rows',[])]
def star(c='active(k)'): return q(f"select {c} from kiosk_helper k where machine_code='*'",True)
t('다시 돌려도 오류 없음',not e.startswith('ERR'))
# 꺼짐 · 살아 있음
reset(); mode(None); i=row(1); r=poll(); t('설정 없으면 꺼짐',r['mode']=='off' and 'rows' not in r and stat(i)=='pending|'); t('서버 시각',abs(r['now']-float(q('select extract(epoch from now())')))<5)
t('살아 있음 한 줄',q("select machine_code||'|'||ver||'|'||ready||'|'||state||'|'||inst from kiosk_helper")=='*|1.0|true|on|A1'); t('앱에서 켜짐으로 읽힌다',star()=='t')
for v in ({'mode':'off'},{},{'mode':'ON'},{'mode':'on','machines':[]},{'mode':'on','machines':['999']}):
    mode(v); r=poll(); t(f'넣을 것 없음 {v}',not r.get('rows') and stat(i)=='pending|')
t('설치 번호가 없으면 아무것도 안 함',set(poll(inst=None))=={'mode','now'} and poll(inst=None)['mode']=='off' and set(poll(inst=''))=={'mode','now'})
reset(); poll(inst=''); poll(inst=None); t('설치 번호 없이는 살아 있음도 안 남김',q("select count(*) from kiosk_helper")=='0')
# 켜짐
reset(); mode({'mode':'on','machines':['007']}); a=row(1); b=row(2,m='017',no='261223000940',lot='X-1'); r=poll()
t('적힌 설비만',ids(r)==[a] and r['mode']=='on'); x=r['rows'][0]; t('행 내용',x['mc']=='007' and x['receipt_no']=='261223000933' and x['heat_no']=='SB49516-3' and x['kg']==444 and x['status']=='pending' and x['retry']==0 and abs(x['at']-r['now']+60)<5)
t('다른 설비는 그대로',stat(b)=='pending|'); mode({'mode':'on'}); r=poll(); t('설비를 안 적으면 모든 설비',ids(r)==[a,b]); t('준비 전에는 주지 않는다','rows' not in poll(ready=False) and star()=='f')
q("insert into mes_material_input(machine_code,receipt_no,heat_no,input_time) values('V01','1','v',now()),('999','2','n',now())"); t('가상·없는 설비는 주지 않는다',ids(poll(ready=True))==[a,b])
# 고르는 규칙 (도우미와 같은 규칙)
reset(); mode({'mode':'on'}); a=row(1); b=row(2,no='261223000934',lot='SB49516-4'); c=row(3,m='017'); r=poll(); t('설비마다 마지막 것만',ids(r)==[b,c]); t('앞의 것은 직접으로',stat(a)=='manual|자동 투입 제외: 뒤에 다른 코일을 찍음')
q(f"update mes_material_input set status='cancelled' where id={b}"); t('뒤의 것이 취소되면 앞의 것으로',ids(poll())==[a,c] and stat(a)=='pending|')
q("update material_attachment set status='consumed' where id=1"); t('해제된 장착',ids(poll())==[c] and stat(a)=='manual|자동 투입 제외: 장착이 해제됨')
reset(); a=row(1,sc="'{\"v\":\"mismatch\"}'"); t('규격 불일치',ids(poll())==[] and '규격' in stat(a)); reset(); a=row(1,ago='73 hours'); t('3일 지남',ids(poll())==[] and '3일' in stat(a)); reset(); a=row(1,ago='71 hours'); t('71시간은 넣는다',ids(poll())==[a])
reset(); a=row(1,no=None); t('입고번호 없음',ids(poll())==[] and stat(a)=='pending|'); reset(); a=row(1,st='processing'); t('처리 중이던 것도 준다',poll()['rows'][0]['status']=='processing')
for s in ('synced','error','manual','cancelled'): reset(); a=row(1,st=s); t(s+'는 주지 않는다',ids(poll())==[] and stat(a).startswith(s))
# 연습
reset(); mode({'mode':'dry'}); a=row(1); b=row(2); c=row(3,ago='80 hours',m='017'); r=poll(st='dry'); t('연습: 목록을 바꾸지 않는다',r['mode']=='dry' and ids(r)==[b] and stat(a)=='pending|' and stat(c)=='pending|'); t('연습 중에는 앱에서 자동 아님(설정으로 판단)',star('state')=='dry')
# 결과 저장은 kiosk_result 를 같이 쓴다
res=lambda i,s,m=None,mc='007': q(f"select kiosk_result('{mc}',{i},'{s}',{'null' if m is None else repr(m)})",True)
reset(); mode({'mode':'on'}); a=row(1); poll(); t('잡기',res(a,'processing')=='t' and poll()['rows'][0]['status']=='processing'); t('완료',res(a,'synced','26123010001')=='t' and q(f"select mes_result||'|'||(synced_at is not null) from mes_material_input where id={a}")=='26123010001|true' and ids(poll())==[])
reset(); a=row(1); res(a,'processing'); t('다시 하기',res(a,'pending','PIMMES 응답 없음')=='t' and poll()['rows'][0]['retry']==1); t('다른 설비 이름으로는 못 바꾼다',res(a,'synced','x',mc='017')=='f')
reset(); mode({'mode':'on'}); a=row(1); x=poll()['rows'][0]; t('서버가 받은 시각(made)',abs(x['made']-poll()['now'])<5 and abs(x['at']-x['made']+60)<5)
t('기다리는 까닭만 남기기',res(a,'wait','작업지시를 기다리는 중')=='t' and q(f"select status||'|'||error_msg||'|'||retry_count from mes_material_input where id={a}")=='pending|작업지시를 기다리는 중|0' and poll()['rows'][0]['retry']==0)
u=q(f"select updated_at from mes_material_input where id={a}"); t('같은 까닭은 다시 쓰지 않는다',res(a,'wait','작업지시를 기다리는 중')=='t' and q(f"select updated_at from mes_material_input where id={a}")==u); t('까닭 지우기',res(a,'wait')=='t' and stat(a)=='pending|')
res(a,'processing'); t('처리 중에는 까닭을 바꾸지 않는다',res(a,'wait','x')=='f' and stat(a)=='processing|'); res(a,'synced','1'); t('끝난 것에는 까닭을 남기지 않는다',res(a,'wait','x')=='f' and stat(a)=='synced|')
reset(); mode({'mode':'on'}); a=row(1); res(a,'processing'); res(a,'synced','26123010001'); b=row(2,no='261223000934',lot='L2'); res(b,'synced','기존 투입'); c=row(3,m='017',no='261223000940',lot='X'); res(c,'synced','99999',mc='017'); d=row(4,no='261223000935',lot='L3'); x=[y for y in poll()['rows'] if y['id']==d][0]
t('앞서 프로그램이 넣은 투입번호(own): 같은 설비, 기존 투입 제외',x['own']==['26123010001'],); e=row(5,no='261223000936',lot='L4'); res(d,'synced','26123010002'); x=[y for y in poll()['rows'] if y['id']==e][0]; t('own 은 최근 것부터',x['own']==['26123010002','26123010001'])
reset(); a=row(1); t('앞의 것이 없으면 빈 목록',poll()['rows'][0]['own']==[])
# 두 곳에서 함께 돌지 않게
reset(); mode({'mode':'on'}); a=row(1); poll('A1'); r=poll('B2'); t('다른 설치 번호는 쉬게 한다',r.get('other') is True and 'rows' not in r and r['mode']=='off'); t('먼저 온 쪽이 그대로',star('inst')=='A1' and ids(poll('A1'))==[a])
q("update kiosk_helper set last_seen=now()-interval '99 seconds' where machine_code='*'"); t('99초까지는 기다린다',poll('B2').get('other') is True)
q("update kiosk_helper set last_seen=now()-interval '101 seconds' where machine_code='*'"); r=poll('B2'); t('100초 넘게 소식이 없으면 이어받는다',ids(r)==[a] and star('inst')=='B2'); t('이어받은 뒤에는 앞의 것이 쉰다',poll('A1').get('other') is True)
r=poll('B2',st='bye'); t('끌 때 알리면 바로 꺼짐',star()=='f' and star('state')=='bye' and 'rows' not in r); t('끈 뒤에는 다른 곳에서 바로 시작',ids(poll('A1'))==[a] and star()=='t')
t('남의 것을 끌 수 없다',poll('ZZ',st='bye').get('other') is True and star()=='t')
# 살아 있음 표시
reset(); poll(); x=star('last_seen'); poll(); t('20초 안에는 다시 쓰지 않는다',star('last_seen')==x); q("update kiosk_helper set last_seen=now()-interval '21 seconds'"); x=star('last_seen'); poll(); t('20초가 지나면 새로 쓴다',star('last_seen')!=x)
q("update kiosk_helper set last_seen=now()-interval '89 seconds'"); t('89초까지 켜짐',star()=='t'); q("update kiosk_helper set last_seen=now()-interval '91 seconds'"); t('91초면 꺼짐',star()=='f')
poll(ready=False,st='db'); t('MES 에 못 붙으면 꺼짐',star()=='f' and star('state')=='db'); poll(); t('다시 붙으면 켜짐',star()=='t')
t('앱에서 못 고친다',q("update kiosk_helper set ready=true returning 1",True).startswith('ERR') and q("delete from kiosk_helper returning 1",True).startswith('ERR') and q("insert into kiosk_helper(machine_code,ready) values('*',true)",True).startswith('ERR'))
t('고르기 함수는 앱에서 못 부른다',q("select (mes_input_pick('007','on')).id",True).startswith('ERR')); t('poll 은 앱 권한으로 부른다',poll(anon=True)['mode'] in ('on','off'))
# 키오스크 도우미와 함께 있을 때
reset(); mode({'mode':'on'}); a=row(1); b=row(2,m='017',no='261223000940',lot='X-1'); kpoll('007'); r=poll(); t('도우미가 살아 있는 호기는 도우미가',ids(r)==[b] and kpoll('007')['row']['id']==a)
q("update kiosk_helper set last_seen=now()-interval '4 minutes' where machine_code='007'"); t('도우미가 꺼지면 사무실 PC 가',ids(poll())==[a,b]); kpoll('007',ready=False,st='learn'); t('익히기 전인 도우미도 마찬가지',ids(poll())==[a,b])
t('도우미의 살아 있음은 3분 그대로',q("select active(k) from kiosk_helper k where machine_code='007'")=='f' and (q("update kiosk_helper set ready=true,state='on',last_seen=now()-interval '170 seconds' where machine_code='007'"),q("select active(k) from kiosk_helper k where machine_code='007'"))[1]=='t')
# 기록
rep=lambda m='*',k='start',d="'{\"a\":1}'":q(f"select kiosk_report('{m}','1.0','{k}',null,{d},null)",True)
q("truncate kiosk_input_log restart identity"); rep(); rep('007','dry'); rep('999'); t('기록: 사무실 PC(*)와 설비는 남고 없는 설비는 안 남음',q("select string_agg(machine_code||kind,',' order by id) from kiosk_input_log")=='*start,007dry'); t('기록은 앱에서 못 읽는다',q("select count(*) from kiosk_input_log",True) in ('0',) or q("select count(*) from kiosk_input_log",True).startswith('ERR'))
# 묻는 간격
mode({'mode':'on','every':7}); t('묻는 간격',poll()['every']==7); mode({'mode':'on'}); t('간격이 없으면 비어 있음',poll()['every'] is None)
print(f"통과 {ok} / 실패 {bad} "+(' · '.join(fails[:8]) if fails else ''))
sys.exit(1 if bad else 0)
