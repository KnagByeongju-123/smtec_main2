// ============================================================
//  auto_check.js — 자동화장치 점검 (일일·주간·월간)  · P_machine_check.html 의 🤖 자동화 탭
//   기록: p_auto_check (sql/p_auto_check.sql) — 날짜·호기·주기별 1건, 같은 날 다시 저장하면 수정
//   정상 기준사진: 설정 탭에서 장치별 등록 (common_code 'p_ref_photo_auto')
//   P_machine_check.html 본문 스크립트의 공통 함수(getSbUrl, _refPhotos, sendTgByCondition 등)를 사용
// ============================================================
const AUTO_HO = '49', AUTO_NAME = '49호기 트랜스퍼';
const AUTO_CYCLES = { d: '일일', w: '주간', m: '월간' };
const AUTO_MARK = { O: '○', T: '△', X: '✕' }, AUTO_WORD = { O: '정상', T: '점검요', X: '고장' };
// key: 저장용 이름(바꾸면 지난 기록과 연결이 끊어짐) / last:true = 월말 별도 실시 항목
const AUTO_UNITS = [
  { key: 'uncoiler', cycle: 'd', name: '언코일러', items: [['d1', '전원 ON (유지)']] },
  { key: 'leveller', cycle: 'd', name: '레벨러', items: [['d2', 'Air 청소 (투입/배출부)']] },
  { key: 'feeder', cycle: 'd', name: '피더기', items: [['d3', 'Air 청소 (투입/배출부)']] },
  { key: 'plate', cycle: 'd', name: '제품 이송판', items: [['d4', '전/후진 작동 상태'], ['d5', '볼트 상태']] },
  { key: 'feedbar', cycle: 'd', name: '피드바 연결 B/K', items: [['d6', '볼트의 상태']] },
  { key: 'fixbk', cycle: 'd', name: '이송 고정 B/K', items: [['d7', '요소별 볼트 상태'], ['d8', 'LM가이드 (조립&구리스)']] },
  { key: 'subplate', cycle: 'w', name: '소재 이송 보조판', items: [['w1', '좌, 우 작동 상태'], ['w2', '볼트 상태']] },
  { key: 'oilroller', cycle: 'w', name: '급유 롤러', items: [['w3', '롤러 마모 (양모)'], ['w4', 'LM가이드 (조립&구리스)'], ['w5', '기름받이 박스 (볼트상태)']] },
  { key: 'finger', cycle: 'w', name: '핑거', items: [['w6', '볼트 상태'], ['w7', '소재 핑거 마모 상태'], ['w8', '작동스프링 상태']] },
  { key: 'axis3', cycle: 'm', name: '3축 이송봉', items: [['m9', '휨 상태'], ['m10', '구리스 도포']] },
  { key: 'linear', cycle: 'm', name: '리니어 부쉬 & 봉', items: [['m11', '부쉬 체결 상태'], ['m12', '봉의 휨 상태'], ['m13', '구리스 도포']] },
  { key: 'clean', cycle: 'm', name: '기계청소', last: true, items: [['m14', '월말 금요일 오후 3시~5시']] }
];
const AUTO_REF_ITEMS = AUTO_UNITS.map(u => ({ key: 'auto49_' + u.key, label: '🤖 ' + u.name + ' (' + AUTO_CYCLES[u.cycle] + ')' }));

let _auCycle = 'd', _auDate = '', _auDateEdited = false, _auRows = [], _auVals = {}, _auMemo = '', _auDirty = false, _auErr = '', _auBusy = false, _auSeq = 0;

// ---------- 날짜 ----------
const _auP = n => String(n).padStart(2, '0');
function auToday() { return new Date(Date.now() + 9 * 3600e3).toISOString().slice(0, 10); }
function auNowTime() { return new Date(Date.now() + 9 * 3600e3).toISOString().slice(11, 16); }
function auAdd(date, n) { return new Date(Date.parse(date + 'T00:00:00Z') + n * 864e5).toISOString().slice(0, 10); }
function auMonthEnd(date) { return new Date(Date.UTC(+date.slice(0, 4), +date.slice(5, 7), 0)).toISOString().slice(0, 10); }
// 주기별 기간: 일=그날, 주=월~일, 월=1일~말일
function auRange(cycle, date) {
  if (cycle === 'd') return [date, date];
  if (cycle === 'm') return [date.slice(0, 8) + '01', auMonthEnd(date)];
  const mon = auAdd(date, -((new Date(date + 'T00:00:00Z').getUTCDay() + 6) % 7));
  return [mon, auAdd(mon, 6)];
}
function auLastFriday(date) { let d = auMonthEnd(date); while (new Date(d + 'T00:00:00Z').getUTCDay() !== 5) d = auAdd(d, -1); return d; }
const auMD = d => +d.slice(5, 7) + '/' + +d.slice(8, 10);

// ---------- 서버 ----------
function auHeaders(extra) { return Object.assign({ apikey: getSbKey(), Authorization: 'Bearer ' + getSbKey() }, extra || {}); }
async function auCheckRes(r) {
  if (r.ok) return;
  let e = {}; try { e = await r.json(); } catch (_) {}
  if (r.status === 404 || e.code === 'PGRST205' || e.code === '42P01') throw new Error('기록 테이블(p_auto_check)이 아직 없습니다. 관리자가 Supabase에서 sql/p_auto_check.sql 을 한 번 실행해야 합니다.');
  throw new Error(e.message || 'HTTP ' + r.status);
}
async function auFetch(from, to) {
  const r = await fetch(getSbUrl() + '/rest/v1/p_auto_check?select=*&ho=eq.' + AUTO_HO + '&check_date=gte.' + from + '&check_date=lte.' + to + '&order=check_date.asc', { headers: auHeaders() });
  await auCheckRes(r);
  return r.json();
}

// ---------- 상태 계산 ----------
const auUnits = c => AUTO_UNITS.filter(u => u.cycle === c);
// 기간 안에 이미 한 항목: { d1: {v, date, by} } (같은 항목은 가장 최근 것)
function auDone(cycle) {
  const [a, b] = auRange(cycle, _auDate), out = {};
  _auRows.filter(r => r.cycle === cycle && r.check_date >= a && r.check_date <= b)
    .forEach(r => Object.entries(r.items || {}).forEach(([k, v]) => { out[k] = { v, date: r.check_date, by: r.inspector }; }));
  return out;
}
// 남은 항목 수 (기계청소는 월말 금요일 전까지는 '남음'에 넣지 않음)
function auLeft(cycle) {
  const done = auDone(cycle);
  return auUnits(cycle).filter(u => !u.last || _auDate >= auLastFriday(_auDate)).reduce((n, u) => n + u.items.filter(i => !done[i[0]]).length, 0);
}

// ---------- 화면 ----------
const auEsc = s => String(s == null ? '' : s).replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));

function auFillForm() { // 같은 날짜에 저장한 기록이 있으면 불러와서 수정할 수 있게
  const row = _auRows.find(r => r.cycle === _auCycle && r.check_date === _auDate);
  _auVals = Object.assign({}, row && row.items); _auMemo = (row && row.memo) || ''; _auDirty = false;
}
async function auLoad() {
  const seq = ++_auSeq, w = auRange('w', _auDate), m = auRange('m', _auDate);
  _auBusy = true; _auErr = ''; _auRows = []; auFillForm(); auRender();
  try {
    const rows = await auFetch(w[0] < m[0] ? w[0] : m[0], w[1] > m[1] ? w[1] : m[1]);
    if (seq !== _auSeq) return;
    _auRows = rows;
  } catch (e) { if (seq !== _auSeq) return; _auErr = e.message; }
  _auBusy = false; auFillForm(); auRender();
}
function auLeaveOk() { return !_auDirty || confirm('저장하지 않은 점검 내용이 있습니다. 이동할까요?'); }
function auSetCycle(c) { if (c === _auCycle || !auLeaveOk()) return; _auCycle = c; auFillForm(); auRender(); }
function auSetDate(v) { if (!v || !auLeaveOk()) { auRender(); return; } _auDate = v; _auDateEdited = v !== auToday(); auLoad(); }
function auSet(id, v) { if (_auVals[id] === v) delete _auVals[id]; else _auVals[id] = v; _auDirty = true; if (navigator.vibrate) navigator.vibrate(v === 'O' ? 30 : [50, 30, 50]); auRender(); }
function auAllOk() {
  const done = auDone(_auCycle);
  auUnits(_auCycle).filter(u => !u.last).forEach(u => u.items.forEach(([id]) => { if (!_auVals[id] && !done[id]) _auVals[id] = 'O'; }));
  _auDirty = true; auRender();
}

function auRender() {
  const box = document.getElementById('autoPanel'); if (!box) return;
  const done = auDone(_auCycle), photos = getRefPhotos(), rg = auRange(_auCycle, _auDate), who = getCurrentUserName();
  const tabs = Object.keys(AUTO_CYCLES).map(c => {
    const left = auLeft(c), st = _auErr ? '확인 불가' : _auBusy ? '…' : left ? left + '개 남음' : '✅ 완료';
    return '<button type="button" class="au-cy' + (c === _auCycle ? ' on' : '') + '" onclick="auSetCycle(\'' + c + '\')"><b>' + AUTO_CYCLES[c] + '</b><span class="' + (!_auErr && !_auBusy && !left ? 'ok' : 'left') + '">' + st + '</span></button>';
  }).join('');
  const units = auUnits(_auCycle).map(u => {
    const rk = 'auto49_' + u.key;
    return '<div class="au-unit"><div class="au-uh"><b>' + auEsc(u.name) + '</b>' + (u.last ? '<span class="au-hint">이번 달 ' + auMD(auLastFriday(_auDate)) + '(금)</span>' : '') +
      '<button type="button" class="photo-btn ' + (photos[rk] ? 'has-photo' : 'no-photo') + '" onclick="takeItemPhoto(\'' + rk + '\')">📸 정상사진</button></div>' +
      u.items.map(([id, label]) => {
        const v = _auVals[id], d = done[id], prev = !v && d && d.date !== _auDate;
        return '<div class="au-row ' + (v ? 'v' + v : '') + '"><div class="au-lb">' + auEsc(label) + (prev ? '<small>' + auMD(d.date) + ' ' + auEsc(d.by) + ' ' + AUTO_MARK[d.v] + ' ' + AUTO_WORD[d.v] + '</small>' : '') + '</div><div class="au-bt">' +
          Object.keys(AUTO_MARK).map(k => '<button type="button" class="b' + k + (v === k ? ' on' : '') + '" aria-pressed="' + (v === k) + '" aria-label="' + auEsc(u.name + ' ' + label) + ' ' + AUTO_WORD[k] + '" onclick="auSet(\'' + id + '\',\'' + k + '\')">' + AUTO_MARK[k] + '<i>' + AUTO_WORD[k] + '</i></button>').join('') + '</div></div>';
      }).join('') + '</div>';
  }).join('');
  const period = _auCycle === 'd' ? auMD(_auDate) : auMD(rg[0]) + ' ~ ' + auMD(rg[1]);
  box.innerHTML =
    '<div class="card"><div class="card-title">' + AUTO_NAME + ' 자동화장치</div>' +
    '<div class="fg-row"><div class="fg"><label class="field-label" for="auDate">점검일자</label><input type="date" id="auDate" value="' + _auDate + '" max="' + auToday() + '" onchange="auSetDate(this.value)"></div>' +
    '<div class="fg"><label class="field-label">점검자</label><div class="au-who' + (who ? '' : ' no') + '">👤 ' + auEsc(who || '로그인 필요') + '</div></div></div>' +
    '<div class="au-cys">' + tabs + '</div></div>' +
    (_auErr ? '<div class="au-err">⚠️ ' + auEsc(_auErr) + '<br><button type="button" onclick="if(auLeaveOk())auLoad()">🔄 다시 불러오기</button></div>' : '') +
    '<div class="card"><div class="card-title">' + AUTO_CYCLES[_auCycle] + ' 점검 <span class="au-hint">' + period + '</span></div>' +
    '<button type="button" class="au-all" onclick="auAllOk()">○ 모두 정상</button><div class="au-hint" style="margin:6px 0 10px">이상 있는 항목만 △ · ✕ 로 바꾸세요</div>' + units +
    '<div class="fg"><label class="field-label" for="auMemo">비고 (△ · ✕ 가 있으면 필수)</label><textarea id="auMemo" style="min-height:60px" placeholder="이상 내용·조치 사항" oninput="_auMemo=this.value;_auDirty=true">' + auEsc(_auMemo) + '</textarea></div></div>' +
    '<button type="button" class="submit-btn" id="auSave" onclick="auSave()"' + (_auBusy || _auErr ? ' disabled style="opacity:.45"' : '') + '>✅ ' + AUTO_CYCLES[_auCycle] + ' 점검 저장</button>' +
    '<details class="card au-his"><summary>📅 ' + +_auDate.slice(5, 7) + '월 점검표 보기</summary>' + auMonthTable() + '</details>';
  const his = box.querySelector('.au-his'); his.open = !!auRender.open;
  his.ontoggle = () => { // 펼치면 점검일자 칸이 보이게 가로로 이동
    auRender.open = his.open; if (!his.open) return;
    const tw = his.querySelector('.au-tw'), th = tw.querySelectorAll('th')[+_auDate.slice(8)];
    tw.scrollLeft = th.offsetLeft - tw.clientWidth + th.offsetWidth * 2;
  };
}
// 종이 점검표와 같은 1~31일 표
function auMonthTable() {
  const mon = _auDate.slice(0, 7), last = +auMonthEnd(_auDate).slice(8), map = {};
  _auRows.filter(r => r.check_date.slice(0, 7) === mon).forEach(r => Object.entries(r.items || {}).forEach(([k, v]) => { map[k + '|' + +r.check_date.slice(8)] = v; }));
  let h = '<div class="au-tw"><table><tr><th>점검항목</th>'; for (let d = 1; d <= last; d++) h += '<th>' + d + '</th>'; h += '</tr>';
  Object.keys(AUTO_CYCLES).forEach(c => {
    h += '<tr><td class="g">' + AUTO_CYCLES[c] + '</td><td class="g" colspan="' + last + '"></td></tr>';
    auUnits(c).forEach(u => u.items.forEach(([id, label]) => {
      h += '<tr><td>' + auEsc(u.name) + '<small>' + auEsc(label) + '</small></td>';
      for (let d = 1; d <= last; d++) { const v = map[id + '|' + d]; h += '<td class="c' + (v ? ' v' + v : '') + '">' + (AUTO_MARK[v] || '') + '</td>'; }
      h += '</tr>';
    }));
  });
  const notes = _auRows.filter(r => r.check_date.slice(0, 7) === mon && r.memo).map(r => '<div>' + auMD(r.check_date) + ' ' + AUTO_CYCLES[r.cycle] + ' · ' + auEsc(r.inspector) + ' : ' + auEsc(r.memo) + '</div>').join('');
  return h + '</table></div>' + (notes ? '<div class="au-notes">' + notes + '</div>' : '');
}

// ---------- 저장 ----------
async function auSave() {
  if (_auBusy) return;
  const cyc = _auCycle, date = _auDate, who = getCurrentUserName(), done = auDone(cyc);
  if (!who) { alert('점검자가 설정되지 않았습니다.\n메인페이지에서 PIN 로그인 후 다시 시도하세요.'); return; }
  if (!Object.keys(_auVals).length) { alert('점검 항목을 선택하세요.'); return; }
  const miss = [];
  auUnits(cyc).filter(u => !u.last).forEach(u => u.items.forEach(([id, l]) => { if (!_auVals[id] && !done[id]) miss.push(u.name + ' - ' + l); }));
  if (miss.length) { alert('아직 선택하지 않은 항목이 있습니다.\n\n' + miss.join('\n')); return; }
  const vals = Object.assign({}, _auVals), memo = _auMemo.trim();
  const bad = []; auUnits(cyc).forEach(u => u.items.forEach(([id, l]) => { if (vals[id] && vals[id] !== 'O') bad.push(AUTO_MARK[vals[id]] + ' ' + u.name + ' - ' + l + ' (' + AUTO_WORD[vals[id]] + ')'); }));
  if (bad.length && !memo) { alert('점검요(△)·고장(✕) 항목이 있습니다.\n비고에 내용을 적어 주세요.'); document.getElementById('auMemo').focus(); return; }
  const row = { check_date: date, check_time: auNowTime(), ho: AUTO_HO, cycle: cyc, inspector: who, items: vals, ng_count: bad.length, result: bad.length ? 'NG' : 'OK', memo: memo || null };
  const btn = document.getElementById('auSave'); _auBusy = true; btn.disabled = true; btn.textContent = '저장 중…';
  try {
    // 내가 화면을 연 뒤에 다른 사람이 같은 점검을 저장했으면 덮어쓰지 않는다
    const same = r => r.cycle === cyc && r.check_date === date, now = (await auFetch(date, date)).find(same), seen = _auRows.find(same);
    if (now && JSON.stringify(now) !== JSON.stringify(seen)) {
      _auBusy = false; alert('그 사이 ' + now.inspector + ' 님이 같은 점검을 저장했습니다.\n저장된 내용을 불러오니 확인 후 필요한 항목만 고쳐서 저장하세요.');
      auLoad(); return;
    }
    const r = await fetch(getSbUrl() + '/rest/v1/p_auto_check?on_conflict=check_date,ho,cycle', { method: 'POST', headers: auHeaders({ 'Content-Type': 'application/json', Prefer: 'resolution=merge-duplicates,return=minimal' }), body: JSON.stringify(row) });
    await auCheckRes(r);
  } catch (e) { _auBusy = false; auRender(); alert('저장 실패: ' + e.message + '\n입력한 내용은 화면에 그대로 있습니다.'); return; }
  _auBusy = false; _auDirty = false;
  alert(AUTO_CYCLES[cyc] + ' 점검을 저장했습니다.' + (bad.length ? '\n이상 ' + bad.length + '건' : ''));
  auLoad();
  if (bad.length) { // 이상이 있을 때만 설정 탭에 등록된 수신자에게 알림
    const msg = '🤖 자동화장치 점검 이상 ' + bad.length + '건\n설비: ' + AUTO_NAME + ' (' + AUTO_CYCLES[cyc] + ')\n점검자: ' + who + '\n일시: ' + date + ' ' + row.check_time + '\n' + bad.join('\n') + '\n비고: ' + memo;
    const inputs = {}; bad.forEach(b => { inputs[b] = 'NG'; });
    sendTgByCondition('NG', msg); sendDcByCondition('NG', msg);
    sendNtfyByCondition('NG', { machine: AUTO_NAME + ' 자동화', inspector: who, date, time: row.check_time, inputs, memo });
  }
}

// ---------- 탭 진입 ----------
function auOpen() { // 탭을 누를 때: 작성 중이 아니면 새로 불러온다
  if (_auDirty) { auRender(); return; }
  if (!_auDateEdited) _auDate = auToday();
  auLoad();
}
// 화면을 켜 둔 채 날짜가 바뀌면 오늘로 갱신 (작성 중이면 그대로 둠)
setInterval(() => { if (_auDate && !_auDirty && !_auBusy && !_auDateEdited && _auDate !== auToday()) { _auDate = auToday(); auLoad(); } }, 60000);
// 점검 탭에서 49호기를 고르면 자동화 점검 바로가기 표시
document.addEventListener('change', e => { if (e.target && e.target.id === 'machine') document.getElementById('autoLink').style.display = new RegExp('^' + AUTO_HO + '\\s*호기').test(e.target.value) ? '' : 'none'; });
// 주소에 ?tab=auto 가 있으면 자동화 탭으로 바로 열기 (현장 QR용)
window.addEventListener('DOMContentLoaded', () => { if (new URLSearchParams(location.search).get('tab') === 'auto') swTab(2); });
