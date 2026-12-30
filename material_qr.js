// ============================================================
//  material_qr.js — 코일 QR 장착 공통 모듈 (MatQR)
//  사용: mes_kiosk.html (키오스크에서 바로 스캔·장착), material_attach.html (소재 장착 화면)
//  필요: material_spec.js (MatSpec) 를 먼저 로드
//
//  흐름: 입고 → 수입검사 OK → [🏷 라벨] 출력(QR) → 코일 부착 → 프레스 키오스크에서 QR 스캔 → 장착
//  QR 내용: material_attach.html?cert=<inspection_certs.id>&c=<코일순번>
//
//  · listenScanner : USB/블루투스 바코드 스캐너(키보드 입력형) 입력을 화면 어디서나 받는다
//                    한글 입력 상태여도 물리 키(e.code)로 읽어 글자가 깨지지 않는다
//  · openCamera    : 태블릿/웹캠으로 스캔 (html5-qrcode)
//  · inspect       : IQC 판정·블랙리스트·중복·다른 호기·소진·작업 규격 확인
//  · attach/detach : material_attachment 기록
//  · queueMesInput : PIMMES 원소재 투입 대기(mes_material_input) 저장 → 그 호기 키오스크의 도우미가 [투입장착]을 대신 누름
//  · mesNote       : 장착 완료 화면 안내 — PIMMES 로트가 아직 이 코일이 아니면 [원소재 투입]을 누르라고 알림
//
//  req(method, path, body) : 각 화면의 Supabase REST 호출 함수 (실패 시 throw, JSON 반환)
// ============================================================
(function (g) {
  const T_CERTS = 'inspection_certs';
  const T_ATTACH = 'material_attachment';
  const T_EXCLUDED = 'excluded_heats';

  function esc(s) {
    return String(s == null ? '' : s).replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
  }

  // 현재 시각 (DB timestamptz 저장용). UTC ISO 문자열 그대로 보내면 DB 가 정확히 저장하고
  // 화면은 기기 시간대(한국)로 표시한다. ※ 2026-11-03 이전 코드는 시간대를 이중 보정해 ±9시간 오차가 있었음
  function nowKST() {
    return new Date().toISOString();
  }

  /* QR 문자열 → { certId, coil }  (우리 라벨이 아니면 null) */
  function parseCoilQr(text) {
    const s = String(text || '').trim();
    let m = s.match(/[?&]cert=(\d+)/i);
    if (m) {
      const c = s.match(/[?&]c=(\d+)/i);
      return { certId: parseInt(m[1], 10), coil: c ? parseInt(c[1], 10) : null };
    }
    m = s.match(/^SMTEC-COIL[:|](\d+)(?:[:|](\d+))?$/i);
    if (m) return { certId: parseInt(m[1], 10), coil: m[2] ? parseInt(m[2], 10) : null };
    return null;
  }

  /* ── 바코드 스캐너 (키보드 입력형) ──────────────────────────
     스캐너는 글자를 아주 빠르게 연속 입력하고 Enter 로 끝낸다.
     한글 입력 상태면 e.key 가 한글로 바뀌므로 물리 키(e.code)로 글자를 복원한다. */
  const SHIFTED = { Digit1: '!', Digit2: '@', Digit3: '#', Digit4: '$', Digit5: '%', Digit6: '^', Digit7: '&', Digit8: '*', Digit9: '(', Digit0: ')',
    Minus: '_', Equal: '+', BracketLeft: '{', BracketRight: '}', Backslash: '|', Semicolon: ':', Quote: '"', Comma: '<', Period: '>', Slash: '?', Backquote: '~' };
  const PLAIN = { Minus: '-', Equal: '=', BracketLeft: '[', BracketRight: ']', Backslash: '\\', Semicolon: ';', Quote: "'", Comma: ',', Period: '.', Slash: '/', Backquote: '`', Space: ' ',
    NumpadDecimal: '.', NumpadSubtract: '-', NumpadAdd: '+', NumpadDivide: '/', NumpadMultiply: '*' };
  function codeToChar(e) {
    // 영문 입력 상태: 키 값(e.key)을 그대로 사용
    if (e.key && e.key.length === 1 && e.key.charCodeAt(0) < 128) return e.key;
    // 한글 입력 상태 등: e.key 가 한글/'Process' 로 바뀌므로 물리 키(e.code)로 복원
    const c = e.code || '';
    let m = c.match(/^Key([A-Z])$/);
    if (m) {
      const upper = e.shiftKey !== (e.getModifierState && e.getModifierState('CapsLock'));
      return upper ? m[1] : m[1].toLowerCase();
    }
    m = c.match(/^(?:Digit|Numpad)(\d)$/);
    if (m) return (e.shiftKey && c.startsWith('Digit')) ? SHIFTED[c] : m[1];
    if (e.shiftKey && SHIFTED[c]) return SHIFTED[c];
    if (PLAIN[c] != null) return PLAIN[c];
    return '';
  }
  function isEditable(el) {
    if (!el) return false;
    if (el.isContentEditable) return true;
    const t = el.tagName;
    if (t === 'TEXTAREA') return !el.readOnly;
    if (t === 'INPUT') return !el.readOnly && !/^(button|checkbox|radio|submit|reset)$/i.test(el.type || '');
    return false;
  }
  /* onScan(text) — 스캐너 1회 입력이 끝날 때 호출. 반환값: 해제 함수 */
  function listenScanner(onScan, opts) {
    const o = Object.assign({ gapMs: 150, minLen: 6 }, opts || {});
    let buf = '', last = 0;
    function h(e) {
      if (e.ctrlKey || e.altKey || e.metaKey) return;
      if (isEditable(e.target)) return;                 // 무게 입력칸 등 일반 입력은 건드리지 않음
      const now = Date.now();
      if (now - last > o.gapMs) buf = '';
      last = now;
      if (e.code === 'Enter' || e.code === 'NumpadEnter' || e.key === 'Enter' || e.code === 'Tab') {
        if (buf.length >= o.minLen) {
          e.preventDefault(); e.stopPropagation();
          const text = buf; buf = '';
          onScan(text);
        }
        buf = '';
        return;
      }
      const ch = codeToChar(e);
      if (!ch) return;
      buf += ch;
      e.preventDefault();                               // 선택상자 값이 바뀌는 등 화면 오동작 방지
      e.stopPropagation();
    }
    window.addEventListener('keydown', h, true);
    return () => window.removeEventListener('keydown', h, true);
  }

  /* ── 카메라 스캔 (html5-qrcode) ── */
  const QR_LIB = ['https://cdn.jsdelivr.net/npm/html5-qrcode@2.3.8/html5-qrcode.min.js',
                  'https://unpkg.com/html5-qrcode@2.3.8/html5-qrcode.min.js'];
  function loadQrLib() {
    if (g.Html5Qrcode) return Promise.resolve();
    return QR_LIB.reduce((chain, url) => chain.catch(() => new Promise((ok, ng) => {
      const el = document.createElement('script');
      el.src = url; el.onload = () => g.Html5Qrcode ? ok() : ng(); el.onerror = ng;
      document.head.appendChild(el);
    })), Promise.reject());
  }
  let camState = null;
  function injectCamCss() {
    if (document.getElementById('mqr-css')) return;
    const st = document.createElement('style');
    st.id = 'mqr-css';
    st.textContent = `
.mqr-ov{position:fixed;inset:0;background:rgba(0,0,0,.92);z-index:10000;display:flex;flex-direction:column;align-items:center;justify-content:center;gap:14px;padding:16px}
.mqr-box{width:min(92vw,62vh,520px);border-radius:12px;overflow:hidden;background:#000}
.mqr-hint{color:#fff;font-size:clamp(14px,2.6vh,24px);font-weight:700;text-align:center;font-family:inherit}
.mqr-acts{display:flex;gap:10px;flex-wrap:wrap;justify-content:center}
.mqr-acts button{padding:12px 26px;font-size:clamp(14px,2.4vh,22px);font-weight:800;font-family:inherit;border-radius:10px;border:1px solid #555;background:#222;color:#fff;cursor:pointer}`;
    document.head.appendChild(st);
  }
  /* onText(text): QR 인식 시 / extra: [{t, fn}] 추가 버튼 */
  async function openCamera(onText, extra) {
    if (camState) return;
    injectCamCss();
    const ov = document.createElement('div');
    ov.className = 'mqr-ov';
    ov.innerHTML = '<div class="mqr-box" id="mqrBox"></div><div class="mqr-hint" id="mqrHint">스캐너 준비 중...</div><div class="mqr-acts" id="mqrActs"></div>';
    document.body.appendChild(ov);
    const hint = ov.querySelector('#mqrHint');
    const acts = ov.querySelector('#mqrActs');
    camState = { ov, cam: null };
    (extra || []).concat([{ t: '✕ 닫기' }]).forEach(a => {
      const b = document.createElement('button');
      b.type = 'button'; b.textContent = a.t;
      b.onclick = () => { closeCamera(); if (a.fn) a.fn(); };
      acts.appendChild(b);
    });
    try { await loadQrLib(); }
    catch (e) { hint.textContent = '❌ 스캐너를 불러오지 못했습니다 (인터넷 확인)'; return; }
    if (!camState) return;
    hint.textContent = '카메라를 켜는 중...';
    const cam = new g.Html5Qrcode('mqrBox', { verbose: false });
    camState.cam = cam;
    const cfg = { fps: 10, qrbox: { width: 240, height: 240 } };
    const hit = (text) => {
      if (!parseCoilQr(text)) { hint.textContent = '⚠️ IQC 합격 라벨 QR이 아닙니다'; return; }
      closeCamera();
      onText(text);
    };
    try {
      await cam.start({ facingMode: 'environment' }, cfg, hit, () => {});
    } catch (e1) {
      try {   // 후면 카메라가 없는 키오스크(전면/USB 웹캠)
        const list = await g.Html5Qrcode.getCameras();
        if (!list || !list.length) throw e1;
        await cam.start(list[0].id, cfg, hit, () => {});
      } catch (e2) {
        hint.textContent = '❌ 카메라를 사용할 수 없습니다';
        return;
      }
    }
    if (camState) hint.textContent = 'IQC 합격 라벨의 QR을 사각형 안에 맞춰 주세요';
  }
  function closeCamera() {
    const s = camState; camState = null;
    if (!s) return;
    const c = s.cam;
    if (c) Promise.resolve().then(() => c.stop()).then(() => c.clear()).catch(() => { try { c.clear(); } catch (e) {} });
    s.ov.remove();
  }

  /* ── 호기 이름 (material_attachment.machine_code 와 같은 형식: '36호기 심팩300톤') ── */
  function composeMachineName(ho, maker, ton) {
    const parts = [];
    if (ho) parts.push(ho + '호기');
    let tail = String(maker || '').trim();
    if (ton) tail += ton + '톤';
    if (tail) parts.push(tail);
    return parts.join(' ');
  }
  let machineMaster = null;
  /* machine_status 행(machine_name '36_300') → 호기 마스터 이름 */
  async function machineNameOf(req, msRow) {
    if (!machineMaster) machineMaster = await req('GET', 'machine_master_tj?select=ho_code,maker,tonnage,active');
    const ho = MatSpec.hoOf(String(msRow && msRow.machine_name || '').split('_')[0]);
    const m = (machineMaster || []).find(x => x.active !== false && MatSpec.hoOf(x.ho_code) === ho);
    return m ? composeMachineName(m.ho_code, m.maker, m.tonnage) : null;
  }

  /* 코일 → PIMMES 입고 기록 (raw_material_receipt)
     태경스틸 등은 같은 로트 번호를 입고 때마다 다시 씀 (예: SP38425-3 0.6×90 이 10/06·10/22·11/02 세 번)
     → 로트·두께·폭 + **입고일**이 같은 입고 1건. 입고일로 못 찾으면 같은 로트 입고가 1건뿐일 때만 사용 */
  async function findReceipt(req, lot, thickness, width, receiptDate) {
    if (!lot) return null;
    const rows = await req('GET', `raw_material_receipt?select=item_code,mes_item_code,mes_receipt_no,net_weight,receipt_date&status=eq.synced&heat_no=eq.${encodeURIComponent(lot)}&thickness=eq.${thickness}&width_mm=eq.${width}&order=id.desc&limit=50`).catch(() => []);
    const ok = (rows || []).filter(r => r.mes_receipt_no);
    const d = String(receiptDate || '').slice(0, 10);
    const sameDay = d ? ok.filter(r => String(r.receipt_date || '').slice(0, 10) === d) : [];
    if (sameDay.length) return sameDay[0];
    return ok.length === 1 ? ok[0] : null;
  }

  /* 코일 QR 만으로 장착 호기 찾기 (호기 QR 없이)
     ① exact : PIMMES 소재로트(machine_status.lot_no) = 코일 HEAT 이고 작업 규격도 맞는 호기
               (키오스크에 먼저 투입한 경우 — 정확히 1대)
               ※ HEAT 번호가 폭별로 겹칠 수 있음 (예: SB65954-2 102W / 92W) → 규격 불일치 호기는 제외
               ※ 같은 로트 번호가 다른 날 다시 입고됨 (예: SP38425-3 474kg / 490kg)
                 → PIMMES 장착 중량(coil_weight)과 이 코일 입고 중량이 다르면 제외
     ② spec  : 현재 작업 규격(재질·두께·폭)이 코일과 맞는 호기
     ③ all   : 전체 호기 (직접 선택용) */
  async function suggestMachines(req, certId, coil) {
    const [certs, msRows, master, mm] = await Promise.all([
      req('GET', `${T_CERTS}?select=id,material_type,thickness,width_mm,heat_no,lots_detail,coil_count,final_judge,receipt_date,recv_date&id=eq.${certId}`),
      req('GET', 'machine_status?select=machine_code,machine_name,current_mold,current_item_code,item_name,lot_no,coil_weight,is_virtual'),
      req('GET', 'material_master_tj?select=material_name,material_type,thickness,width,mapped_models,mold_number&limit=5000'),
      machineMaster ? Promise.resolve(machineMaster) : req('GET', 'machine_master_tj?select=ho_code,maker,tonnage,active')
    ]);
    machineMaster = mm;
    const c = certs && certs[0];
    if (!c) return { block: { title: '장착 불가', msg: `등록되지 않은 코일입니다 (#${certId}).\n품질팀에 확인하세요.` } };
    const coilCount = parseInt(c.coil_count, 10) || 1;
    const lots = String(c.lots_detail || '').split(',').map(x => x.trim()).filter(Boolean);
    const coilHeat = coil && lots.length >= coil ? lots[coil - 1] : (coilCount <= 1 ? (lots[0] || c.heat_no) : null);
    const heats = new Set((coilHeat ? [coilHeat] : lots.concat(c.heat_no ? [c.heat_no] : [])).map(h => String(h).trim().toUpperCase()));
    const mat = { material_type: c.material_type, thickness: parseFloat(c.thickness) || 0, width: parseFloat(c.width_mm) || 0 };
    const items = (msRows || []).filter(r => !r.is_virtual).map(r => {
      const ho = MatSpec.hoOf(String(r.machine_name || '').split('_')[0]);
      const m = (mm || []).find(x => x.active !== false && MatSpec.hoOf(x.ho_code) === ho);
      const job = MatSpec.findJobSpecs(r, master || []);
      return { mc: r.machine_code, ho, name: m ? composeMachineName(m.ho_code, m.maker, m.tonnage) : null,
               item: r.current_item_code || '', lot: String(r.lot_no || '').trim(), kg: parseFloat(r.coil_weight) || null,
               chk: MatSpec.checkSpec(mat, job).status };
    }).filter(x => x.name).sort((a, b) => a.ho - b.ho);
    // 이 코일의 입고 중량 (입고일까지 맞춘 입고 기록) — PIMMES 장착 중량과 비교해 같은 로트명의 다른 입고 코일을 걸러냄
    const rcp = coilHeat ? await findReceipt(req, coilHeat, mat.thickness, mat.width, c.receipt_date || c.recv_date) : null;
    const coilKg = rcp ? parseFloat(rcp.net_weight) || null : null;
    const sameWeight = x => !coilKg || !x.kg || Math.abs(x.kg - coilKg) <= 1;
    const exact = items.filter(x => x.lot && heats.has(x.lot.toUpperCase()) && x.chk !== 'mismatch' && sameWeight(x));
    const spec = items.filter(x => x.chk === 'ok' && !exact.includes(x));
    return { heat: coilHeat || c.heat_no, mat, exact, spec, all: items };
  }

  /* 호기의 현재 작업 규격 (machine_status 현재 금형·품번 → 소재 마스터) */
  async function loadJob(req, machineName) {
    const ho = MatSpec.hoOf(machineName);
    if (ho == null) return null;
    const [msRows, master] = await Promise.all([
      req('GET', 'machine_status?select=machine_code,machine_name,current_mold,current_item_code,item_name,is_virtual'),
      req('GET', 'material_master_tj?select=material_name,material_type,thickness,width,mapped_models,mold_number&limit=5000')
    ]);
    const ms = (msRows || []).find(r => !r.is_virtual && MatSpec.hoOf(String(r.machine_name || '').split('_')[0]) === ho);
    if (!ms) return null;
    const job = MatSpec.findJobSpecs(ms, master || []);
    job.item_name = ms.item_name || '';
    return job;
  }

  /* 코일 QR 확인 → { block:{title,msg} }  또는  { mat, warns[], onThis[], job, chk } */
  async function inspect(req, certId, coil, machineName) {
    if (!machineName) return { block: { title: '호기 미확인', msg: '장착할 호기를 확인할 수 없습니다.' } };
    const certs = await req('GET', `${T_CERTS}?select=id,supplier,material_type,thickness,width_mm,lot_no,lots_detail,heat_no,coil_count,weight,receipt_date,recv_date,final_judge&id=eq.${certId}`);
    const c = certs && certs[0];
    if (!c) return { block: { title: '장착 불가', msg: `등록되지 않은 코일입니다 (#${certId}).\n품질팀에 확인하세요.` } };
    if (!c.heat_no) return { block: { title: '장착 불가', msg: 'HEAT 번호가 없는 입고 데이터입니다. 품질팀에 확인하세요.' } };
    const judge = String(c.final_judge || '').trim().toUpperCase();
    if (judge !== 'OK') return { block: { title: '장착 불가 — IQC 미합격', msg: `HEAT ${c.heat_no}\nIQC 판정: ${c.final_judge || '미검사'}\n\n수입검사 합격(OK) 코일만 장착할 수 있습니다.` } };

    // 코일 HEAT = 코일 태그의 Heat NO. (lots_detail 의 코일순번 번째, 예: SB65954-6)
    const coilCount = parseInt(c.coil_count, 10) || 1;
    const lots = String(c.lots_detail || '').split(',').map(x => x.trim()).filter(Boolean);
    const coilHeat = coil && lots.length >= coil ? lots[coil - 1] : (coilCount <= 1 ? (lots[0] || null) : null);
    const heat = coilHeat || c.heat_no;

    const receiptDate = c.receipt_date || c.recv_date || '';
    const enc = encodeURIComponent;
    const heats = [...new Set([c.heat_no, coilHeat].filter(Boolean))].map(h => '"' + h.replace(/"/g, '') + '"').join(',');
    const [ex, hist, onThis, rcp] = await Promise.all([
      req('GET', `${T_EXCLUDED}?select=heat_no,reason&is_active=eq.true&heat_no=in.(${enc(heats)})`),
      req('GET', `${T_ATTACH}?select=id,cert_id,machine_code,status,heat_no&cert_id=eq.${c.id}`),
      req('GET', `${T_ATTACH}?select=*&status=eq.attached&machine_code=eq.${enc(machineName)}&order=attach_time.desc`),
      findReceipt(req, coilHeat || (coilCount <= 1 ? c.heat_no : null), parseFloat(c.thickness) || 0, parseFloat(c.width_mm) || 0, receiptDate)   // 이 코일의 입고 기록 (중량). 못 찾아도 장착은 된다
    ]);   // 조회 실패를 '이상 없음'으로 보지 않도록 여기서 오류로 멈춘다 (찍는 즉시 장착되므로)
    if (ex && ex.length) return { block: { title: '장착 불가 — 사용금지 HEAT', msg: `HEAT ${ex[0].heat_no || heat}\n사유: ${ex[0].reason || '-'}\n\n블랙리스트에 등록된 소재입니다. 품질팀에 연락하세요.` } };

    const coilTxt = coil ? ` (코일 ${coil}/${coilCount})` : '';
    // 중복 장착: 같은 '코일'(코일 HEAT)이 이 호기에 이미 장착된 경우만 차단
    //   같은 입고 묶음(cert)의 다른 코일 (예: SB65954-1 장착중 → SB65954-2) 은 교체로 진행
    const sameCoil = a => a.cert_id === c.id && (coilCount <= 1 || (coilHeat && a.heat_no === coilHeat));
    if ((onThis || []).some(sameCoil)) return { block: { title: '이미 장착됨', msg: `HEAT ${heat}${coilTxt}\n이미 ${machineName}에 장착되어 있습니다.` } };
    const otherMc = [...new Set((hist || []).filter(h => h.status === 'attached' && h.machine_code !== machineName).map(h => h.machine_code))];
    const usedUp = (hist || []).filter(h => h.status === 'consumed').length;
    const warns = [];
    let hold = false;   // true = 즉시 장착하지 않고 확인창을 거친다 (이미 쓴 코일 · 다른 호기에 걸린 코일)
    if (coilCount <= 1) {
      if (otherMc.length) return { block: { title: '장착 불가 — 다른 호기에 장착중', msg: `HEAT ${heat}\n현재 ${otherMc.join(', ')}에 장착되어 있습니다.\n\n먼저 그 호기에서 탈착 처리하세요.` } };
      if (usedUp) { hold = true; warns.push('이미 다 쓴 것(소진)으로 처리된 코일입니다. 남은 코일을 다시 거는 것이 맞는지 확인하세요.'); }
    } else {
      const same = (hist || []).filter(sameCoil);
      const sameOther = [...new Set(same.filter(h => h.status === 'attached' && h.machine_code !== machineName).map(h => h.machine_code))];
      if (sameOther.length) { hold = true; warns.push(`이 코일은 ${sameOther.join(', ')}에 장착중으로 되어 있습니다. 라벨을 확인하세요.`); }
      else if (same.some(h => h.status === 'consumed')) { hold = true; warns.push('이미 다 쓴 것(소진)으로 처리된 코일입니다. 남은 코일을 다시 거는 것이 맞는지 확인하세요.'); }
      else if (otherMc.length) warns.push(`같은 입고LOT 코일이 ${otherMc.join(', ')}에 장착중입니다. 라벨의 코일 번호가 다른지 확인하세요.`);
      if (usedUp >= coilCount) warns.push(`이 입고LOT은 코일 ${coilCount}개 중 ${usedUp}건이 이미 소진 처리되었습니다.`);
    }

    const mat = {
      cert_id: c.id, heat_no: heat, cert_heat: c.heat_no, coil_lot: coilHeat, lot_no: c.lot_no || c.lots_detail || '', supplier: c.supplier || '',
      material_type: c.material_type || '', thickness: parseFloat(c.thickness) || 0, width: parseFloat(c.width_mm) || 0,
      receipt_kg: parseFloat(c.weight) || 0, receipt_date: receiptDate,   // 입고 전체 중량
      // 찍은 코일 1개 중량. 코일이 여러 개인데 입고 기록을 못 찾으면 비워 둔다 (전체÷개수는 실제와 수백 kg 까지 달라 쓰지 않는다)
      coil_kg: parseFloat(rcp && rcp.net_weight) || (coilCount <= 1 && parseFloat(c.weight)) || null,
      cert_no: c.lot_no ? String(c.lot_no).substring(0, 16) : ('CERT-' + c.id),
      coil_seq: coil, coil_count: coilCount,
      lots   // 코일별 로트 (라벨 코일 순번 순서)
    };
    let job = null, chk = { status: 'unknown', diffs: [], spec: null };
    try { job = await loadJob(req, machineName); chk = MatSpec.checkSpec(mat, job); } catch (e) { console.warn('작업 규격 조회 실패:', e); }
    return { mat, warns, onThis: onThis || [], job, chk, hold };
  }

  /* 장착 기록 → 생성된 행 */
  async function attach(req, mat, machineName, user) {
    const u = user || {};
    const rows = await req('POST', T_ATTACH, {
      machine_code: machineName, cert_id: mat.cert_id, cert_no: mat.cert_no, heat_no: mat.heat_no, lot_no: mat.lot_no,
      supplier: mat.supplier, material_type: mat.material_type, thickness: mat.thickness, width: mat.width,
      attach_time: nowKST(), attach_user_id: u.id || null, attach_user_name: u.name || null, attach_user_dept: u.dept || null,
      attach_qty_kg: mat.coil_kg, status: 'attached'
    });
    return Array.isArray(rows) ? rows[0] : rows;
  }

  /* 탈착 기록 — type: 'normal'(정상 탈착) | 'consumed'(소진) */
  async function detach(req, row, type, user, remainKg) {
    const u = user || {};
    await req('PATCH', `${T_ATTACH}?id=eq.${row.id}&status=eq.attached`, {
      detach_time: nowKST(), detach_user_id: u.id || null, detach_user_name: u.name || null, detach_user_dept: u.dept || null,
      detach_type: type, detach_remain_kg: remainKg == null ? null : remainKg,
      status: type === 'consumed' ? 'consumed' : 'detached'
    });
    await afterDetach(req, row, type, u);
    await cancelMesInput(req, row, type);
  }

  // 불량 소재 / 잘못된 입고 → 그 HEAT 사용금지(블랙리스트) 등록 (장착 화면 탈착 모달과 같은 처리)
  async function afterDetach(req, row, type, u) {
    if ((type === 'defect' || type === 'wrong_receipt') && row.heat_no) {
      try {
        await req('POST', T_EXCLUDED, {
          heat_no: row.heat_no, reason: type, excluded_at: nowKST(),
          excluded_by_id: u.id || null, excluded_by_name: u.name || null, excluded_by_dept: u.dept || null, is_active: true
        });
      } catch (e) { console.warn('[블랙리스트 등록 실패]', e); }
    }
    if (type === 'defect') await logMaterialDefect(req, row, u);
  }

  /* QR 즉시 장착: 기존 코일은 '다 씀(소진)'으로 자동 처리 → 완료 화면에서 남음/불량으로 바꿀 수 있음 */
  async function changeDetach(req, row, type, user) {
    const u = user || {};
    const done = await req('PATCH', `${T_ATTACH}?id=eq.${row.id}&status=neq.attached`, {
      detach_type: type, status: type === 'consumed' ? 'consumed' : 'detached',
      detach_user_id: u.id || null, detach_user_name: u.name || null, detach_user_dept: u.dept || null
    });
    if (Array.isArray(done) && !done.length) throw new Error('기존 코일이 이미 다시 장착되어 바꿀 수 없습니다.');
    await afterDetach(req, row, type, u);
  }

  /* QR 즉시 장착 [장착 취소]: 새 코일은 '잘못된 장착'으로 탈착, 자동 소진 처리한 기존 코일은 다시 장착중으로 */
  async function undoQuickAttach(req, newRow, oldRows, user) {
    if (newRow && newRow.id) {
      // 완료 화면을 열어 둔 사이 다른 코일로 바뀌었으면 되돌리지 않는다 (한 호기에 두 코일이 걸리는 것 방지)
      const now = await req('GET', `${T_ATTACH}?select=id,status&id=eq.${newRow.id}`);
      if (!now || !now[0] || now[0].status !== 'attached') throw new Error('이미 다른 코일로 교체되었거나 탈착된 상태라 취소할 수 없습니다.');
    }
    if (newRow && newRow.id) await detach(req, newRow, 'wrong_attach', user, null);
    for (const a of oldRows || []) {
      await req('PATCH', `${T_ATTACH}?id=eq.${a.id}`, {
        status: 'attached', detach_time: null, detach_type: null, detach_remain_kg: null,
        detach_user_id: null, detach_user_name: null, detach_user_dept: null
      });
    }
    return newRow && newRow.id ? inMes(req, newRow.id) : false;
  }

  /* 현장 QR 교체의 [기존 코일 불량] → MES 모니터링 [소재불량 등록]과 같은 점검기록(mes_check_log, category 'mat')
     — 이력 관리·소재불량 보고서·ntfy 와 같은 곳에서 보이도록. 사진·상세는 [소재불량 등록]에서 보완 */
  async function logMaterialDefect(req, row, u) {
    try {
      const ho = MatSpec.hoOf(row.machine_code);
      const ms = ((await req('GET', 'machine_status?select=machine_code,machine_name,customer,current_item_code,item_name,current_mold,worker,is_virtual')) || [])
        .find(r => !r.is_virtual && MatSpec.hoOf(String(r.machine_name || '').split('_')[0]) === ho);
      if (!ms) return;
      const now = nowKST();
      const payload = {
        machine_code: ms.machine_code, machine_name: ms.machine_name || '', customer: ms.customer || '',
        item_code: ms.current_item_code || '', item_name: ms.item_name || '', mold: ms.current_mold || '',
        lot_no: row.heat_no || '', worker: (u && u.name) || ms.worker || '',
        category: 'mat', category_name: '소재불량 등록',
        rows: [{ itemName: '기타', itemType: 'text', value: `현장 QR 코일 교체 시 불량 처리 (HEAT ${row.heat_no}) — 사용금지 등록됨. 사진·불량 내용은 [소재불량 등록]에서 보완`, remark: '' }],
        photo_count: 0, photos: [], source: 'qr_replace', attachment_id: row.id, created_at: now
      };
      await req('POST', 'mes_check_log', { machine_code: ms.machine_code, machine_name: ms.machine_name || '', customer: ms.customer || '',
        item_code: ms.current_item_code || '', item_name: ms.item_name || '', category: 'mat', payload, created_at: now });
    } catch (e) { console.warn('[소재불량 점검기록 생성 실패]', e); }
  }

  /* 탈착 시 PIMMES 투입 대기 취소
     · '잘못된 장착'으로 탈착  · 또는 장착 후 5분 안에 탈착 (실수 장착 → 다시 장착 등)
     → 아직 처리 안 된(pending/manual) 투입 대기를 'cancelled' 로. 정상 사용 후 탈착·소진은 그대로 둠 */
  const CANCEL_WITHIN_MS = 5 * 60e3;
  /* 자동 투입으로 이미 MES 에 들어간 장착인지. MES 는 여기서 되돌릴 수 없어 작업자가 바로잡아야 한다 */
  async function inMes(req, attachId) {
    try { return ((await req('GET', `mes_material_input?select=id&attachment_id=eq.${attachId}&status=in.(processing,synced)`)) || []).length > 0; }
    catch (e) { return false; }
  }
  const mesUndoText = old => `MES에는 이미 투입되었습니다.\nPIMMES [원소재 투입]에서 ${old ? old + ' 코일을 다시' : '지금 걸린 코일을'} [투입장착] 해 주세요.`;
  // 반환: 이미 MES 에 들어가 취소하지 못했으면 true
  async function cancelMesInput(req, row, type) {
    if (!row || !row.id) return;
    const t = row.attach_time ? new Date(row.attach_time).getTime() : NaN;
    const quick = !isNaN(t) && Date.now() - t < CANCEL_WITHIN_MS;
    if (type !== 'wrong_attach' && !quick) return;
    try {
      await req('PATCH', `mes_material_input?attachment_id=eq.${row.id}&status=in.(pending,manual)`, {
        status: 'cancelled',
        error_msg: type === 'wrong_attach' ? '취소: 잘못된 장착으로 탈착' : '취소: 장착 후 5분 안에 탈착 (실수 장착)'
      });
    } catch (e) { console.warn('[투입 대기 취소 실패]', e); }
    return inMes(req, row.id);
  }

  /* ── PIMMES 원소재 투입 대기 ─────────────────────────────
     코일 로트 = inspection_certs.lots_detail 의 (코일순번)번째 (예: SB65954-1)
     PIMMES 입고번호 = 소재 입고(raw_material_receipt) 에서 같은 로트·두께·폭으로 찾은 mes_receipt_no
     → mes_material_input 에 저장 (입고번호를 못 찾으면 status='manual': PIMMES 에서 직접 투입) */
  function coilLotOf(mat) {
    if (mat.coil_lot) return mat.coil_lot;
    const lots = mat.lots || [];
    if (mat.coil_seq && lots.length >= mat.coil_seq) return lots[mat.coil_seq - 1];
    if ((mat.coil_count || 1) <= 1) return lots[0] || mat.cert_heat || mat.heat_no || null;
    return null;   // 여러 코일 LOT 인데 코일 순번을 모름 (목록에서 터치 선택 등)
  }
  /* 자동 투입 (sql/mes_material_input_spec.md) : 투입 프로그램이 대기 목록을 읽어 PIMMES 에 대신 넣는다
     설정(kv_store) { mode:'on', machines:['007', …] } 이 켜져 있고(machines 를 빼면 모든 설비) 투입 프로그램이
     지금 살아 있을 때만(kiosk_helper.active) 자동으로 본다. 하나라도 아니거나 못 읽으면 → [원소재 투입]을 누르라고 안내
     kiosk_helper 의 machine_code : '*' = 모든 호기를 맡는 사무실 PC 프로그램, '007' = 그 호기 키오스크의 도우미 */
  const LINK_KEY = 'mes_input_link_v1';
  async function readAuto(req) {   // → 설비코드를 주면 지금 자동으로 들어가는지 답하는 함수
    try {
      const [kv, live] = await Promise.all([req('GET', `kv_store?select=value&key=eq.${LINK_KEY}`), req('GET', 'kiosk_helper?select=machine_code,active')]);
      const v = kv[0].value;
      return code => v.mode === 'on' && (!Array.isArray(v.machines) || v.machines.includes(code)) && live.some(h => (h.machine_code === code || h.machine_code === '*') && h.active === true);
    } catch (e) { return () => false; }
  }
  async function queueMesInput(req, opt) {
    const { mat, machineName, attachRow, user, source } = opt;
    let mes = null, kg = null;   // 방금 읽은 PIMMES 로트 상태 · 이 코일의 입고 중량 (mesNote 가 사용)
    try {
      const [ms, auto] = await Promise.all([readMes(req, machineName), readAuto(req)]);
      if (!ms) return { status: 'skip', msg: 'PIMMES 설비를 찾지 못함', mes: { k: 'none' } };
      const lot = coilLotOf(mat);
      let rcp = null;
      if (lot) rcp = await findReceipt(req, lot, mat.thickness, mat.width, mat.receipt_date);
      kg = rcp ? parseFloat(rcp.net_weight) || null : null;
      mes = mesLotState(ms, mat, kg);
      const reason = !lot ? '코일 순번을 알 수 없음 (라벨 QR 이 아닌 목록 선택)'
        : !rcp ? `PIMMES 입고번호를 특정하지 못함 (로트 ${lot}, 입고 ${String(mat.receipt_date || '-').slice(0, 10)})` : null;
      const row = {
        attachment_id: attachRow && attachRow.id || null, cert_id: mat.cert_id, coil_seq: mat.coil_seq || null, source: source || null,
        machine_code: ms.machine_code, machine_name: ms.machine_name, attach_machine: machineName,
        work_order_no: ms.current_wo || null, item_code: ms.current_item_code || null,
        raw_item_code: rcp ? (rcp.mes_item_code || rcp.item_code) : null, heat_no: lot || mat.heat_no,
        receipt_no: rcp ? rcp.mes_receipt_no : null, net_weight: rcp ? rcp.net_weight : null,
        input_time: (attachRow && attachRow.attach_time) || nowKST(), worker: (user && user.name) || null,
        status: reason ? 'manual' : 'pending', error_msg: reason
      };
      const saved = await req('POST', 'mes_material_input', row);
      return { status: row.status, msg: reason, row: Array.isArray(saved) ? saved[0] : saved, mes, kg, auto: !reason && auto(ms.machine_code) };
    } catch (e) {
      console.warn('[PIMMES 투입 대기 저장 실패]', e);
      return { status: 'fail', msg: e.message, mes, kg };
    }
  }
  const MES_LABEL = { cancelled: 'PIMMES 투입 취소', pending: 'PIMMES 반영 대기', processing: 'PIMMES 반영 중', synced: 'PIMMES 반영 완료', error: 'PIMMES 반영 오류', manual: 'PIMMES 직접 투입 필요', skip: 'PIMMES 연동 안 됨', fail: 'PIMMES 대기 저장 실패' };
  function mesText(r) { return r ? (MES_LABEL[r.status] || r.status) + (r.msg ? ` — ${r.msg}` : '') : ''; }

  /* ── MES(PIMMES) 투입 안내 ────────────────────────────────
     QR 장착은 우리 시스템에만 저장되고 PIMMES 는 바뀌지 않는다. 그래서 장착 완료 화면에서 PIMMES 소재로트가
     아직 이 코일이 아니면 [원소재 투입]을 누르라고 알리고, 바뀌면 지운다. PIMMES 데이터(machine_status)는 읽기만 한다.
       same    이 코일이 걸려 있음 → 안내 없음
       diff    다른 로트, 또는 걸린 로트 없음
       check   로트 번호는 같지만 다른 코일일 수 있음 → MES 에 걸린 코일의 중량·잔량을 보여 주고 작업자가 판단
               · 중량이 다름: 태경스틸은 입고마다 같은 번호를 다시 쓴다 (38호기 SB65954-4 508kg 다음에 616kg)
                 단, 쓰다 남은 코일을 다시 걸면 PIMMES 가 남은 중량으로 새로 잡으므로 다른 코일이라고 단정하지 않는다
               · 잔량이 절반 미만: 송원테크는 한 입고의 코일 번호와 중량이 모두 같다 (CPJD455A 470kg)
               · 코일 순번을 모름: 라벨 QR 이 아니라 목록에서 고른 경우
       unknown 설비 데이터가 10분 넘게 안 들어옴(점심·야간) 또는 조회 실패
       none    PIMMES 에 없는 설비 → 안내 없음
     자동 투입을 켠 설비에서는 대기 목록의 처리 상태를 보고 '투입하는 중 → 투입 완료'로 보여 준다. 자동으로 안 되면 위 안내로 돌아간다 */
  const MES_STALE_MS = 10 * 60e3;                  // machine_status 는 약 3분마다 들어온다
  const MES_POLL_MS = 20e3, MES_POLL_MAX = 90;     // 완료 화면을 열어 둔 동안 20초마다, 최대 30분
  const AUTO_POLL_MS = 3e3, AUTO_LATE_MS = 60e3;   // 자동 투입은 보통 몇 초 안에 끝난다 → 1분 동안은 3초마다, 그 뒤에는 늦어진다고 알린다
  let mesSeq = 0;

  async function readMes(req, machineName, code) {
    const ho = MatSpec.hoOf(machineName);
    const rows = await req('GET', 'machine_status?select=machine_code,machine_name,current_wo,current_item_code,lot_no,lot_source,coil_weight,remain_weight,updated_at,is_virtual'
      + (code ? `&machine_code=eq.${encodeURIComponent(code)}` : ''));
    return (rows || []).find(r => !r.is_virtual && MatSpec.hoOf(String(r.machine_name || '').split('_')[0]) === ho) || null;
  }

  /* coilKg : 이 코일의 입고 중량 (모르면 null) */
  function mesLotState(ms, mat, coilKg) {
    if (!ms) return { k: 'none' };
    const up = x => String(x == null ? '' : x).trim().toUpperCase();
    const num = x => { const n = parseFloat(x); return isNaN(n) ? null : n; };
    const own = !ms.lot_source || ms.lot_source === 'own';   // 후공정이 앞 공정에서 물려받은 로트는 투입한 코일이 아니다
    const s = { k: 'diff', lot: own && up(ms.lot_no) !== '*' ? String(ms.lot_no || '').trim() : '', at: ms.updated_at || null,
      code: ms.machine_code, kg: num(ms.coil_weight), remain: num(ms.remain_weight), coilKg: coilKg || null };
    const coil = coilLotOf(mat);
    const mine = coil ? [coil] : (mat.lots || []).concat(mat.heat_no || []);
    if (s.lot && mine.some(x => up(x) === up(s.lot))) {
      const otherKg = s.kg && s.coilKg && Math.abs(s.kg - s.coilKg) > 1;
      const mostlyUsed = s.kg && s.remain != null && s.remain < s.kg / 2;
      if (coil && !otherKg && !mostlyUsed) { s.k = 'same'; return s; }
      s.k = 'check';
    }
    if (!s.at || Date.now() - new Date(s.at).getTime() > MES_STALE_MS) s.k = 'unknown';
    return s;
  }

  function mesTime(at) {   // 오늘이면 09:47, 아니면 12/28 16:56 (한국 시간)
    const kst = t => new Date(t + 9 * 3600e3).toISOString();
    const a = kst(new Date(at).getTime());
    return (a.slice(0, 10) === kst(Date.now()).slice(0, 10) ? '' : a.slice(5, 10).replace('-', '/') + ' ') + a.slice(11, 16);
  }
  function mesNoteText(s) {
    const kg = x => Math.round(x) + 'kg';
    const nw = x => `<span style="white-space:nowrap">${x}</span>`;   // 로트번호·버튼 이름이 줄 가운데서 잘리지 않게
    const press = 'PIMMES에서 ' + nw('<b>[원소재 투입]</b>을 눌러 주세요');
    if (s.k === 'unknown') return `⚠️ 지금은 MES 로트를 ${nw('확인할 수 없습니다')}<br>PIMMES에서 ${nw('<b>[원소재 투입]</b>을 눌렀는지')} ${nw('확인해 주세요')}${s.at ? `<small>마지막 수신 ${mesTime(s.at)}</small>` : ''}`;
    const foot = `<small>${mesTime(s.at)} 기준 · 눌렀으면 3분쯤 뒤 바뀝니다</small>`;
    if (s.k === 'check') {
      const lot = `<b>${esc(s.lot)}</b>`;
      const now = s.kg ? nw(lot) + ' ' + nw(`${kg(s.kg)} 코일${s.remain != null ? `(${kg(s.remain)} 남음)` : ''}입니다`) : nw(lot + '입니다');
      return `⚠️ MES는 ${now}<br>방금 건 코일${s.coilKg ? `(${kg(s.coilKg)})` : ''}과 같으면 그대로 두고, 다르면 ${press}${foot}`;
    }
    return `⚠️ ${s.lot ? `MES는 아직 ${nw(`<b>${esc(s.lot)}</b>입니다`)}` : 'MES에는 아직 걸린 소재가 없습니다'}<br>${press}${foot}`;
  }

  /* queued : queueMesInput 결과 · cls : 안내 상자 CSS 클래스
     → { need(): 안내가 필요한지, html(): 완료 화면에 넣을 HTML, start(isOpen): 화면이 열려 있는 동안 다시 확인 } */
  async function mesNote(req, mat, machineName, queued, cls) {
    const q = queued || {}, id = 'mesNote' + (++mesSeq), t0 = Date.now(), late = () => Date.now() - t0 > AUTO_LATE_MS;
    let s = q.mes || null, shown = false, left = MES_POLL_MAX, run = 0;
    let auto = q.auto && q.row && q.row.id && s.k !== 'same' ? 'wait' : '', why = '', hint = '';   // 자동 투입: wait → done, 안 되면 ''
    const load = async () => {
      if (auto) {
        try {
          const r = ((await req('GET', `mes_material_input?select=status,error_msg&id=eq.${q.row.id}`)) || [])[0] || {};
          if (r.status === 'synced') auto = 'done';
          hint = r.status === 'pending' && r.error_msg || '';   // 한 번 해 봤지만 아직 못 넣은 까닭 (잠시 뒤 다시 한다)
          if (r.status !== 'manual' && r.status !== 'error') return;
          auto = ''; why = r.error_msg || '사유 없음';
        } catch (e) { return; }
      }
      try { s = mesLotState(await readMes(req, machineName, s && s.code), mat, q.kg); }
      catch (e) { if (!s) s = { k: 'unknown' }; }   // 한 번 조회에 실패했다고 앞서 확인한 내용을 지우지 않는다
    };
    if (!s) {   // 투입 대기 저장이 실패해 상태를 못 받은 경우 — 완료 화면이 늦어지지 않게 3초까지만 기다린다
      await Promise.race([load(), new Promise(r => setTimeout(r, 3000))]);
      if (!s) s = { k: 'unknown' };
    }
    const need = () => auto ? auto === 'wait' : s.k !== 'same' && s.k !== 'none';
    const inner = () => {
      if (auto === 'done') return `<div class="${cls} ok">✅ MES 투입 완료</div>`;
      if (auto) {
        shown = true;
        return `<div class="${cls} wait">⏳ ${hint ? `아직 MES에 넣지 못했습니다<small>${esc(hint)}<br>잠시 뒤 자동으로 다시 합니다. 창을 닫아도 됩니다</small>`
          : late() ? 'MES 응답을 기다리는 중입니다<small>창을 닫아도 됩니다. MES가 살아나면 자동으로 들어갑니다</small>'
          : 'MES에 자동으로 투입하는 중입니다<small>[원소재 투입]을 누르지 않아도 됩니다</small>'}</div>`;
      }
      if (need()) { shown = true; return `<div class="${cls}">${mesNoteText(s)}${why ? `<small>자동 투입 안 됨: ${esc(why)}</small>` : ''}</div>`; }
      return shown && s.k === 'same' ? `<div class="${cls} ok">✅ MES 로트도 ${esc(s.lot)}입니다</div>` : '';
    };
    const start = isOpen => {
      const my = ++run;   // 화면을 다시 열면 앞서 돌던 확인은 멈춘다
      const tick = async () => {
        if (my !== run || !isOpen() || !document.getElementById(id)) return;   // 화면이 닫히거나 다른 창으로 바뀌면 그만 확인
        if (document.hidden) { setTimeout(tick, 2000); return; }                 // 휴대폰 화면이 꺼진 동안은 쉬고, 다시 켜면 바로 확인
        if (left-- <= 0) return;
        await load();
        const el = my === run && document.getElementById(id);
        if (!el) return;
        el.innerHTML = inner();
        if (need()) setTimeout(tick, gap());
      };
      const gap = () => auto && !late() ? AUTO_POLL_MS : MES_POLL_MS;
      if (need()) setTimeout(tick, gap());
    };
    return { need, html: () => `<div id="${id}">${inner()}</div>`, start };
  }

  /* 확인창에 넣을 작업 규격 안내 HTML (cls: 화면별 CSS 클래스 접두) */
  function jobHtml(res) {
    const { job, chk } = res;
    const name = job ? esc([job.item, job.item_name].filter(Boolean).join(' ')) : '';
    if (chk.status === 'mismatch') {
      return `<div class="mq-mis">🚫 규격 불일치 — 오투입 주의<br>${chk.diffs.map(esc).join('<br>')}</div>
        <div class="mq-job">현재 작업 ${name || '-'}<br>필요 규격 <b>${esc(MatSpec.specText(chk.spec))}</b> (${esc(job.by)})</div>`;
    }
    if (chk.status === 'ok') {
      return `<div class="mq-job ok">✅ 작업 규격 일치 · ${name || '-'}<br>필요 규격 <b>${esc(MatSpec.specText(chk.spec))}</b> (${esc(job.by)})</div>`;
    }
    return `<div class="mq-warn">작업 규격을 확인할 수 없습니다${job ? ` (품번 ${esc(job.item || '-')} · 금형 ${esc(job.mold || '-')} — 소재마스터 미등록)` : ''}.<br>작업지시서의 소재 규격을 직접 확인하세요.</div>`;
  }

  /* 서버가 장착을 저장할 때 작업 규격과 한 번 더 대조한 결과(material_attachment.spec_check, sql/material_spec_fp.sql)
     sc 가 없으면(서버 기능이 없던 때의 기록) 화면에서 대조한 결과(chk)로 본다 */
  const specChecked = (sc, chk) => { const v = sc && sc.v ? sc.v : chk && chk.status; return v === 'ok' || v === 'mismatch'; };
  function specRecHtml(sc, cls, tail) {
    if (!sc || sc.v !== 'mismatch') return '';
    return `<div class="${cls}">🚫 규격이 다른 코일로 기록했습니다<br>${(sc.diffs || []).map(esc).join('<br>')}<br>필요 규격 ${esc(sc.need || '-')}${sc.noti ? '<br>품질팀에 알림을 보냈습니다.' : ''}${tail ? '<br>' + esc(tail) : ''}</div>`;
  }

  function feedback(ok) {
    try { if (navigator.vibrate) navigator.vibrate(ok ? 60 : [120, 60, 120]); } catch (e) {}
    try {
      const ac = new (g.AudioContext || g.webkitAudioContext)();
      const o = ac.createOscillator(), gn = ac.createGain();
      o.frequency.value = ok ? 1200 : 300; gn.gain.value = 0.15;
      o.connect(gn); gn.connect(ac.destination); o.start();
      setTimeout(() => { o.stop(); ac.close(); }, ok ? 120 : 400);
    } catch (e) {}
  }

  g.MatQR = { esc, nowKST, parseCoilQr, codeToChar, listenScanner, openCamera, closeCamera,
    composeMachineName, machineNameOf, loadJob, inspect, attach, detach, jobHtml, specChecked, specRecHtml, feedback,
    coilLotOf, queueMesInput, cancelMesInput, changeDetach, undoQuickAttach, mesText, MES_LABEL, suggestMachines, findReceipt, mesNote, mesLotState, mesUndoText };
})(window);
