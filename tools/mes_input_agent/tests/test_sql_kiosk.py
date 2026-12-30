# 키오스크 도우미용 서버 함수 확인 : python3 test_sql_kiosk.py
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
def poll(m='007',ready=True,st='on',anon=True):
    r=q(f"select kiosk_poll('{m}','1.0',{str(ready).lower()},'{st}')",anon); return json.loads(r) if r[:1]=='{' else {'err':r}
def mode(v): q("delete from kv_store" if v is None else f"insert into kv_store values('mes_input_link_v1','{json.dumps(v)}') on conflict(key) do update set value=excluded.value")
def reset():
    q("truncate mes_material_input restart identity; delete from material_attachment; delete from raw_receipt; delete from kiosk_helper; truncate kiosk_input_log restart identity")
def row(att=None,no='261223000933',lot='SB49516-3',st='pending',ago='1 minute',m='007',ast='attached',sc='null'):
    if att: q(f"insert into material_attachment values({att},'{ast}',{sc}) on conflict(id) do update set status=excluded.status,spec_check=excluded.spec_check")
    return int(q(f"insert into mes_material_input(attachment_id,machine_code,receipt_no,heat_no,net_weight,input_time,status) values({att or 'null'},'{m}',{'null' if no is None else repr(no)},'{lot}',444,now()-interval '{ago}','{st}') returning id"))
def stat(i): return q(f"select status||'|'||coalesce(error_msg,'')||'|'||coalesce(mes_result,'')||'|'||retry_count||'|'||(synced_at is not null) from mes_material_input where id={i}")
t('다시 돌려도 오류 없음',not e.startswith('ERR'))
reset(); mode(None); i=row(1); r=poll(); t('설정 없으면 꺼짐',r['mode']=='off' and 'row' not in r and stat(i).startswith('pending')); t('서버 시각을 준다',abs(r['now']-float(q('select extract(epoch from now())')))<5)
for v in ({'mode':'off'},{},{'mode':'ON'},{'mode':'on','machines':[]},{'mode':'on','machines':['017']}):
    mode(v); r=poll(); t(f'꺼짐 {v}',r['mode']=='off' and 'row' not in r and stat(i).startswith('pending'))
mode({'mode':'on','machines':['007']}); r=poll(); t('켜면 대기 1건을 준다',r['mode']=='on' and r['row']['id']==i and r['row']['receipt_no']=='261223000933' and r['row']['heat_no']=='SB49516-3' and r['row']['kg']==444 and r['row']['dup'] is False and r['row']['status']=='pending')
t('다른 설비는 꺼짐',poll('017')['mode']=='off'); mode({'mode':'on'}); t('설비를 안 적으면 모두 켜짐',poll('017')['mode']=='on' and 'row' not in poll('017')); t('준비 전에는 주지 않는다','row' not in poll(ready=False) and poll(ready=False)['mode']=='on' and stat(i).startswith('pending'))
t('없는 설비',poll('999')=={'mode':'off','now':poll('999')['now']} or poll('999')['mode']=='off'); t('가상 설비',poll('V01')['mode']=='off'); t('없는 설비는 살아있음 표시 안 함',q("select string_agg(machine_code,',' order by machine_code) from kiosk_helper")=='007,017')
q("insert into raw_receipt values('261223000933|1','SB49516-3')"); t('같은 입고번호만 있으면 겹침 아님',poll()['row']['dup'] is False); q("insert into raw_receipt values('260622000642|1','SB49516-3')"); t('같은 로트가 다른 입고에 있으면 겹침',poll()['row']['dup'] is True)
# 규칙
reset(); a=row(1); b=row(2,no='261223000934',lot='SB49516-4'); c=row(3,m='017'); r=poll(); t('마지막 것만',r['row']['id']==b); t('앞의 것은 직접으로',stat(a).startswith('manual|자동 투입 제외: 뒤에 다른 코일을 찍음')); t('다른 설비 것은 그대로',stat(c).startswith('pending'))
q(f"update mes_material_input set status='cancelled' where id={b}"); r=poll(); t('뒤의 것이 취소되면 앞의 것으로',r.get('row',{}).get('id')==a and stat(a).startswith('pending||'))
q("update material_attachment set status='consumed' where id=1"); r=poll(); t('해제된 장착은 넣지 않는다','row' not in r and stat(a).startswith('manual|자동 투입 제외: 장착이 해제됨'))
reset(); a=row(1); q("update material_attachment set status='consumed' where id=1"); b=row(2); poll(); q(f"update mes_material_input set status='cancelled' where id={b}"); t('해제된 것은 되살리지 않는다','row' not in poll() and stat(a).startswith('manual'))
reset(); a=row(1,sc="'{\"v\":\"mismatch\"}'"); t('규격 불일치는 넣지 않는다','row' not in poll() and '규격' in stat(a)); reset(); a=row(1,sc="'{\"v\":\"ok\"}'"); t('규격 일치는 넣는다',poll()['row']['id']==a)
reset(); a=row(1,ago='71 hours'); t('71시간은 넣는다',poll().get('row',{}).get('id')==a); reset(); a=row(1,ago='73 hours'); t('73시간은 넣지 않는다','row' not in poll() and '3일' in stat(a))
reset(); a=row(1,no=None,st='manual'); t('입고번호 없는 것','row' not in poll() and stat(a).startswith('manual')); reset(); a=row(1,no=None); t('입고번호 없는 대기','row' not in poll())
reset(); a=row(None); t('장착 기록 번호가 없으면 넣는다',poll()['row']['id']==a); reset(); a=row(1,st='processing'); t('처리 중이던 것도 준다',poll()['row']['status']=='processing')
for s in ('synced','error','manual'): reset(); a=row(1,st=s); t(s+'는 주지 않는다','row' not in poll() and stat(a).startswith(s))
reset(); a=row(1); b=row(2,st='synced'); poll(); t('뒤의 것이 끝났으면 앞의 것은 제외',stat(a).startswith('manual'))
# 연습
reset(); mode({'mode':'dry','machines':['007']}); a=row(1); b=row(2); r=poll(); t('연습: 한 건 주고 목록은 그대로',r['mode']=='dry' and r['row']['id']==b and stat(a).startswith('pending') and stat(b).startswith('pending')); q("update material_attachment set status='detached' where id=2"); r=poll(); t('연습: 제외 대상도 바꾸지 않음','row' not in r and stat(b).startswith('pending'))
# 결과
def res(i,s,m=None,mc='007'): return q(f"select kiosk_result('{mc}',{i},'{s}',{'null' if m is None else repr(m)})",True)
mode({'mode':'on'}); reset(); a=row(1); t('잡기',res(a,'processing')=='t' and stat(a).startswith('processing')); t('두 번 못 잡음',res(a,'processing')=='f'); t('되돌리기(사유 없음)',res(a,'pending')=='t' and stat(a)=='pending|||0|false'); t('되돌리기(사유)',res(a,'pending','목록에 없음')=='t' and stat(a)=='pending|목록에 없음||1|false')
res(a,'processing'); t('완료',res(a,'synced','키오스크 자동 투입')=='t' and stat(a)=='synced||키오스크 자동 투입|1|true'); t('끝난 것은 안 바뀜',res(a,'pending')=='f' and res(a,'error','x')=='f' and res(a,'manual','x')=='f' and res(a,'synced','y')=='f' and stat(a)=='synced||키오스크 자동 투입|1|true')
reset(); a=row(1); q(f"update mes_material_input set status='cancelled' where id={a}"); t('취소된 것은 못 잡음',res(a,'processing')=='f' and res(a,'synced','x')=='f' and stat(a).startswith('cancelled')); reset(); a=row(1); t('다른 설비가 못 바꿈',res(a,'processing',mc='017')=='f' and stat(a).startswith('pending')); t('이상한 상태값',res(a,'cancelled')=='f' and res(a,'zzz')=='f' and stat(a).startswith('pending'))
reset(); a=row(1,st='processing'); q(f"update mes_material_input set status='manual',error_msg='자동 투입 제외: 뒤에 다른 코일을 찍음' where id={a}"); t('누르는 사이 제외된 것도 완료로',res(a,'synced','넣음')=='t' and stat(a).startswith('synced||넣음')); reset(); a=row(1); t('직접·오류',res(a,'manual','이유')=='t' and stat(a).startswith('manual|이유')); a=row(2,st='processing'); t('오류 저장',res(a,'error','x'*400)=='t' and len(stat(a).split('|')[1])==300)
# 살아있음 · 기록 · 권한
reset(); poll(st='learn',ready=False); x=q("select last_seen from kiosk_helper"); poll(st='learn',ready=False); t('같은 상태면 자주 쓰지 않는다',q("select last_seen from kiosk_helper")==x); poll(st='on'); t('상태가 바뀌면 바로 쓴다',q("select ready||state from kiosk_helper")=='trueon' and q("select last_seen from kiosk_helper")!=x); q("update kiosk_helper set last_seen=now()-interval '46 seconds'"); poll(st='on'); t('46초 지나면 다시 쓴다',q("select now()-last_seen<interval '5 seconds' from kiosk_helper")=='t')
t('살아있음은 앱에서 읽힌다',q("select ready from kiosk_helper",True)=='t'); t('앱에서 못 고친다',q("update kiosk_helper set ready=false returning 1",True) in ('','ERR ERROR:  permission denied for table kiosk_helper') or q("select ready from kiosk_helper")=='t'); t('앱에서 못 넣는다',q("insert into kiosk_helper(machine_code) values('x')",True).startswith('ERR'))
rep=lambda m='007',d="'{\"a\":1}'",i="'[{\"n\":\"x\",\"b\":\"QQ==\"}]'":q(f"select kiosk_report('{m}','1.0','learn',null,{d},{i})",True)
rep(); t('기록 넣기',q("select kind||machine_code||(data->>'a')||jsonb_array_length(imgs) from kiosk_input_log")=='learn00711'); t('기록은 앱에서 못 읽는다',q("select count(*) from kiosk_input_log",True).startswith('ERR')); rep('999'); rep('V01'); t('없는 설비 기록은 버린다',q("select count(*) from kiosk_input_log")=='1'); q("insert into kiosk_input_log(machine_code,created_at) values('007',now()-interval '61 days'),('007',now()-interval '59 days')"); rep(); t('60일 지난 기록은 지운다',q("select count(*) from kiosk_input_log")=='3'); q("insert into kiosk_input_log(machine_code) select '007' from generate_series(1,200)"); rep(); t('하루 200건까지',q("select count(*) from kiosk_input_log")=='203'); q("truncate kiosk_input_log restart identity"); big=lambda n:f"jsonb_build_array(jsonb_build_object('n','x','b',repeat('x',{n})))"; rep(i=big(2100000)); t('한 번에 2MB 넘는 그림은 뺀다',q("select imgs is null and img_bytes=0 and data is not null from kiosk_input_log")=='t')
q("truncate kiosk_input_log restart identity"); rep(i=big(1900000)); rep(i=big(1900000)); rep(i=big(1900000)); rep(i=big(100000)); t('하루 4MB 까지만 그림을 남긴다',q("select string_agg((imgs is not null)::text,',' order by id) from kiosk_input_log")=='true,true,false,true'); rep('017',i=big(1900000)); t('다른 호기는 따로 센다',q("select imgs is not null from kiosk_input_log where machine_code='017'")=='t')
q("update kiosk_input_log set created_at=now()-interval '15 days' where id=1"); rep(i="'[]'"); t('14일 지난 그림은 지운다',q("select string_agg((imgs is not null)::text,',' order by id) from kiosk_input_log")=='false,true,false,true,true,false' and q("select data is not null from kiosk_input_log where id=1")=='t'); q("truncate kiosk_input_log restart identity"); rep(d="to_jsonb(repeat('x',400000))",i='null'); t('너무 큰 기록은 뺀다',q("select data is null and imgs is null from kiosk_input_log")=='t'); t('기록 표 직접 넣기 안 됨',q("insert into kiosk_input_log(machine_code) values('007')",True).startswith('ERR'))
# 전체 용량 제한 · 묻는 간격
q("truncate kiosk_input_log restart identity; alter table kiosk_input_log alter column imgs set storage external; insert into kiosk_input_log(machine_code,created_at,imgs,img_bytes) select '017',now()-interval '20 days',jsonb_build_array(repeat('x',1900000)),1900000 from generate_series(1,45)"); rep(); t('80MB 가 넘으면 더 넣지 않고 오래된 그림부터 지운다',q("select count(*)||','||count(imgs) from kiosk_input_log")=='45,0'); q("truncate kiosk_input_log restart identity"); rep(); t('비워지면 다시 들어간다',q("select count(*) from kiosk_input_log")=='1')
q("insert into kv_store values('mes_input_link_v1','{\"mode\":\"on\",\"every\":25}') on conflict(key) do update set value=excluded.value"); t('묻는 간격을 알려 준다',q("select kiosk_poll('007','1',true,'on')->>'every'")=='25'); q("delete from kv_store")
# 켜짐 표시
def on(): return q("select kiosk_helper.active from kiosk_helper",True)
reset(); poll(ready=True); t('살아 있고 익혔으면 켜짐',on()=='t'); poll(ready=False,st='learn'); t('익히기 전이면 꺼짐',on()=='f'); poll(ready=True,st='wrong'); t('다른 호기에 잘못 설치됐으면 꺼짐',on()=='f'); poll(ready=True,st=None); t('상태가 비어 있어도 켜짐',on()=='t'); poll(ready=True); q("update kiosk_helper set last_seen=now()-interval '181 seconds'"); t('3분 넘게 소식이 없으면 꺼짐',on()=='f'); q("update kiosk_helper set last_seen=now()-interval '170 seconds'"); t('3분 안이면 켜짐',on()=='t')
print(f"통과 {ok} / 실패 {bad} "+(' · '.join(fails[:6]) if fails else ''))
sys.exit(1 if bad else 0)
