# 가짜 PIMMES : 투입 구조(sql/mes_material_input_spec.md 6장)를 흉내 낸다. 고장을 마음대로 넣을 수 있다
import time
from core import Down, Unknown, Refuse
class FakePimmes:
    def __init__(self, skew=37.0):
        self.rc = {}; self.inp = []; self.wo = {}; self.down = False; self.skew = skew; self.fail = []; self.seq = 0; self.calls = []; self.nochange = False; self.slow = None; self.mark = True   # mark : 투입 기록에 '프로그램이 넣음' 표시를 남길 수 있는 표인가
    def now(self): return time.time() + self.skew
    def _chk(self, what):
        self.calls.append(what)
        if self.down: raise Down('ORA-03113: end-of-file on communication channel 192.0.2.10:1521')
    def receipt(self, no, heat, kg=444, io='1', divide='N'): self.rc[no] = dict(heat_no=heat, kg=kg, io=io, divide=divide)
    def add(self, mc, no, ago=0, off=None, wo='WO1', mine=False):   # 누군가 키오스크에서 투입한 것 (mine: 프로그램이 넣은 것)
        for i in self.inp:
            if i['mc'] == mc and i['off'] is None: i['off'] = self.now() - ago
        self.seq += 1; self.inp.append(dict(key='2612300%04d' % self.seq, mc=mc, receipt_no=no, on=self.now() - ago, off=off, wo=wo, mine=mine)); return self.inp[-1]
    def on(self, mc):
        x = [i for i in self.inp if i['mc'] == mc and i['off'] is None]; return x[-1]['receipt_no'] if x else None
    # ---- 프로그램이 부르는 것
    def alive(self): return not self.down
    def clock(self): self._chk('clock'); return self.now()
    def current(self, mc):
        self._chk('current'); x = [i for i in self.inp if i['mc'] == mc and i['off'] is None]; return dict(x[-1]) if x else None
    def last_input(self, mc):
        self._chk('last'); x = [i for i in self.inp if i['mc'] == mc]; return dict(max(x, key=lambda i: i['on'])) if x else None
    def coil(self, no, heat=None):
        self._chk('coil'); c = self.rc.get(no)
        if not c: return None
        used = [i for i in self.inp if i['receipt_no'] == no]
        why = ('MES 에서 이미 다른 설비에 걸려 있음' if any(i['off'] is None for i in used) else 'MES 에서 이미 다 쓴 코일' if used
               else 'MES 에서 분할된 코일' if c['divide'] != 'N' else 'MES 재고에 없는 코일' if c['io'] != '1' else None)
        return dict(heat_no=c['heat_no'], kg=c['kg'], ok=why is None, why=why)
    def work_order(self, mc): self._chk('wo'); return self.wo.get(mc)
    def put(self, mc, no, heat):
        self._chk('put')
        f = self.fail.pop(0) if self.fail else None
        if f == 'lost-before': raise Unknown('DPY-4011: the database or network closed the connection')
        if f not in (None, 'lost-after'): raise f
        if self.slow: self.slow()
        c = self.coil(no); self.calls.pop()
        if not c or not c['ok']: raise Refuse((c or {}).get('why') or 'MES 에 이 입고번호가 없음')
        if not self.wo.get(mc): raise Refuse('작업지시가 없음')
        if self.nochange: self.seq += 1; return '2612300%04d' % self.seq   # 등록은 됐다는데 설비 상태가 안 바뀌는 경우
        k = self.add(mc, no, wo=self.wo[mc], mine=self.mark)['key']
        if f == 'lost-after': raise Unknown('DPY-4011: the database or network closed the connection')
        return k
