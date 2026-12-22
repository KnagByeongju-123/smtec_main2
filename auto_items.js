// ============================================================
//  auto_items.js — 자동화장치 점검 공용 정의 (점검항목·주기·날짜 계산)
//   사용: P_machine_check.html(점검) · check_dashboard.html(종합현황) · approval_report.html(월말결재)
//   점검항목을 바꿀 때는 이 파일만 고치면 세 화면에 함께 반영된다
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
// 화면으로 점검을 시작한 날 — 이전 날짜는 종이 점검표로 관리했으므로 '미점검'으로 보지 않는다
const AUTO_START = '2026-12-23';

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
// 점검요·고장 항목 목록: ['△ 핑거 - 볼트 상태 (점검요)', ...]
function auBadList(items) {
  const out = [];
  AUTO_UNITS.forEach(u => u.items.forEach(([id, l]) => { const v = (items || {})[id]; if (v && v !== 'O') out.push(AUTO_MARK[v] + ' ' + u.name + ' - ' + l + ' (' + AUTO_WORD[v] + ')'); }));
  return out;
}
const auEsc = s => String(s == null ? '' : s).replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
