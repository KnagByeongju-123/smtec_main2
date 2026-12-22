/* SPC 반기 보고서 (고객사 제출용 엑셀) v1.0 — spc.html 에서 사용
   - 고객사 · 연도 · 상반기/하반기 · 특별특성만/전체 · 한국어/English 선택 → .xlsx 바로 내려받기
   - 호기 표기 필수: 모든 부분군에 호기를 적고, 호기가 없는 검사는 계산에서 빼고 「호기 미기재」 시트에 따로 적는다
   - 시트: 표지 · 요약(미달 원인·개선 대책 초안) · 관리도(호기별 색) · 호기별 · 월별추이 · 측정데이터 · 호기 미기재
   - 계산식은 spc.html 과 같음 (Cp/Cpk = Between/Within σ, Pp/Ppk = 전체 σ)
   사용 전역: rpc, calc, isSC, need, custOf, kst, addD, me, toast, esc */
(function () {
  const NAVY = '1F3864';
  const MON = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  /* 고객사별 제출 기간 (월) — SBC 는 1~4월 · 5~11월 두 번, 나머지는 상·하반기 */
  const PERIODS = { 'SKF SBC': [[1, 4], [5, 11]] }, PERIOD_DEF = [[1, 6], [7, 12]];
  const perOf = (c) => PERIODS[c] || PERIOD_DEF;
  const pad = (n) => String(n).padStart(2, '0');
  const lastDay = (y, m) => new Date(Date.UTC(y, m, 0)).getUTCDate();
  const HO_COL = ['#4f46e5', '#059669', '#d97706', '#db2777', '#0891b2', '#7c3aed', '#65a30d', '#dc2626', '#475569', '#ea580c'];
  const T = {
    ko: {
      file: (c, o) => `${c.replace(/\s+/g, '_')}_SPC_${o.tag}_KO.xlsx`,
      half: (o) => o.m1 ? `${o.year}년 ${o.m1}~${o.m2}월` : `${o.from} ~ ${o.to}`,
      title: (c, sc) => `${c} ${sc ? '특별특성(SC) ' : ''}공정능력(SPC) 보고서`,
      sub: 'X̄-R 관리도 · Cp/Cpk/Pp/Ppk · 호기별 · 월별 추이',
      sh: { cover: '표지', sum: '요약', chart: '관리도', ho: '호기별', mon: '월별추이', data: '측정데이터', noho: '호기 미기재' },
      info: ['고객사', '대상', '분석 기간', '자료', '기준', '작성일', '작성'],
      scope: (n, sc) => `${sc ? '특별특성 ' : ''}${n}개 항목`,
      dataTxt: '출하검사 측정값 (호기 표기된 검사만)',
      req: (sc) => sc ? '특별특성 Cpk ≥ 1.67 (IATF 16949 / SQ)' : '일반 Cpk ≥ 1.33 · 특별특성 Cpk ≥ 1.67',
      dept: '품질관리팀',
      kpi: ['분석 항목', '기준 충족', '기준 미달', '최저 Cpk', '분석 군수', '호기 미기재 제외'],
      sign: ['작성', '검토', '승인'], toc: '목차',
      tocs: { sum: '항목별 Cp·Cpk·Pp·Ppk, 판정, 미달 원인·개선 대책', chart: '항목별 X̄-R 관리도 (점 색 = 호기) · Cpk 비교', ho: '항목·호기별 군수·평균·Cpk·Ppk', mon: '월별 평균·최소·최대, 규격 여유', data: '검사별 측정값 원본 (호기·LOT·x1~x5·X̄·R)', noho: '호기가 없어 계산에서 뺀 검사 — 호기 입력 후 다시 만들 것' },
      sumCols: ['No', '품번', '품명', '측정항목', '특성', 'LSL', 'USL', '규격중심', '군수(k)', 'n', '호기', '평균', '중심편차', 'σ군내', 'σ군간포함', 'σ전체', 'Cp', 'Cpk', 'Pp', 'Ppk', '기준', '규격이탈', '판정', '미달 원인 (자동 초안 · 수정 가능)', '개선 대책 (안)'],
      met: '충족', nmet: '미달', short: '군 부족',
      hoCols: ['품번', '측정항목', '특성', '호기', '군수', '평균', '최소 X̄', '최대 X̄', '중심편차', 'σ전체', 'Cpk', 'Ppk', '기준', '판정 (Cpk·Ppk 낮은 값)'],
      monCols: ['품번', '측정항목', '월', '호기', '군수', '평균', '최소 X̄', '최대 X̄', 'R̄', 'LSL 여유', 'USL 여유'],
      dataCols: ['품번', '측정항목', '특성', '검사일', '호기', 'LOT', '검사자', 'x1', 'x2', 'x3', 'x4', 'x5', 'X̄', 'R', 'LSL', 'USL', '판정'],
      nohoCols: ['품번', '측정항목', '검사일', 'LOT', '검사자', 'X̄', '비고'],
      nohoNote: '호기 미기재 — 계산 제외',
      ho: (h) => h + '호기',
      chartNote: '※ X̄ 관리도: CL = X̄̄, UCL/LCL = X̄̄ ± 2.66·MR̄ (I-MR 방식). 주황 실선 = 규격(LSL/USL). 점 색 = 호기.',
      sumNote: '※ Cp·Cpk = 군내+군간(Between/Within) σ, Pp·Ppk = 전체 개별값 σ. 중심편차 = 평균 − 규격중심 (+ 상측 / − 하측). 군수 5 미만은 판정하지 않음. 미달 원인·대책은 데이터로 만든 초안이므로 검토 후 수정. 호기별 판정은 Cpk·Ppk 중 낮은 값.',
      cpkTitle: '항목별 Cpk', reqL: '기준',
      ok: '기준 충족 — 현 수준 유지', okP: (v) => `Cpk 충족, Ppk ${v} — 군간(LOT·호기) 평균 변동 모니터링`,
      c: {
        spread: (cp, sw, sbw) => `산포 과다: Cp ${cp} (σ군내 ${sw} / σ군간포함 ${sbw})`,
        spreadB: (cp, cpw) => `Cp ${cp}로 미달이나 군내 능력은 충분 (군내만 Cp ${cpw}) — 산포는 LOT·세팅 간 평균 이동에서 발생`,
        between: (r) => `군간 변동이 군내의 ${r}배 — LOT·세팅 간 평균 이동`,
        off: (gm, mid, d, up, m) => `평균 ${gm}이 규격중심 ${mid}보다 ${d} ${up ? '높음' : '낮음'} (${up ? 'USL' : 'LSL'} 여유 ${m})`,
        allSide: (up, s) => `모든 호기가 규격중심보다 ${up ? '높게' : '낮게'} 생산됨 (${s}) — 특정 호기가 아닌 공통 세팅·금형 치수 문제`,
        hos: (s, d) => `호기간 평균 차이 ${d}: ${s}`,
        worst: (h, v) => `${h} 장기 능력(Cpk·Ppk 중 낮은 값) ${v}로 가장 낮음`,
        allPress: (s) => `모든 호기가 장기 능력(Cpk·Ppk 중 낮은 값) 미달 (${s}) — 각 호기 안에서 기간 중 평균이 이동`,
        oos: (n) => `규격 이탈 ${n}점 발생`,
        fewK: (k) => `분석 군수 ${k}군 — 표본 부족, Cpk 신뢰도 낮음 (25군 이상 권장)`,
        aOff: (t) => `목표 중심값 ${t}로 세팅·보정, 초품 측정 시 중심 이탈 확인`,
        aAllSide: (t) => `전 호기 공통 세팅 목표를 ${t}로 보정 (펀치·다이 치수 확인)`,
        aHos: (h) => `${h} 세팅·금형(펀치·다이) 점검·보정, 호기별 세팅 기준 일원화`,
        aAllPress: '전 호기 시간에 따른 평균 이동 관리: 금형 마모 점검·주기적 보정, X̄ 관리도 이탈 시 조치 기준 운영',
        aSpread: '군내 산포 저감: 금형 마모·소재 두께 편차 점검, 측정 반복성(GR&R) 확인',
        aBetween: 'LOT·세팅 변경 시 초·중·종품 측정 강화, 경고선(공차의 75%) 설정',
        aOos: '이탈 LOT 원인 조사 및 재발방지 (8D)',
        aFewK: '데이터 추가 확보 후 재평가',
        none: (n) => `호기가 표기된 검사 없음${n ? ` (호기 미기재 ${n}건 — 계산 제외)` : ''}`, aNone: '검사 기록에 호기 입력 후 보고서 다시 만들기'
      }
    },
    en: {
      file: (c, o) => `${c.replace(/\s+/g, '_')}_SPC_${o.tag}_EN.xlsx`,
      half: (o) => o.m1 ? `${MON[o.m1 - 1]}–${MON[o.m2 - 1]} ${o.year}` : `${o.from} to ${o.to}`,
      title: (c, sc) => `${c} ${sc ? 'Special Characteristics (SC) ' : ''}Process Capability (SPC) Report`,
      sub: 'X̄-R control charts · Cp/Cpk/Pp/Ppk · by press · monthly trend',
      sh: { cover: 'Cover', sum: 'Summary', chart: 'Control Charts', ho: 'By Press', mon: 'Monthly Trend', data: 'Measurement Data', noho: 'No Press Recorded' },
      info: ['Customer', 'Scope', 'Period', 'Data', 'Requirement', 'Date', 'Prepared by'],
      scope: (n, sc) => `${n} ${sc ? 'special ' : ''}characteristics`,
      dataTxt: 'Shipping inspection measurements (inspections with press no. only)',
      req: (sc) => sc ? 'Cpk ≥ 1.67 for special characteristics (IATF 16949 / SQ)' : 'Cpk ≥ 1.33 (general) · Cpk ≥ 1.67 (special characteristics)',
      dept: 'Quality Control Team',
      kpi: ['Characteristics', 'Requirement met', 'Not met', 'Lowest Cpk', 'Subgroups', 'Excluded (no press)'],
      sign: ['Prepared', 'Reviewed', 'Approved'], toc: 'Contents',
      tocs: { sum: 'Cp/Cpk/Pp/Ppk per characteristic, result, root cause and countermeasures', chart: 'X̄-R chart per characteristic (point colour = press) · Cpk comparison', ho: 'Subgroups, mean, Cpk and Ppk by press', mon: 'Monthly mean/min/max and margin to spec', data: 'Raw readings per inspection (press, lot, x1–x5, X̄, R)', noho: 'Inspections excluded because no press was recorded' },
      sumCols: ['No', 'Part No.', 'Part name', 'Characteristic', 'Class', 'LSL', 'USL', 'Nominal', 'Subgroups (k)', 'n', 'Press', 'Mean', 'Offset', 'σ within', 'σ B/W', 'σ overall', 'Cp', 'Cpk', 'Pp', 'Ppk', 'Req.', 'Out of spec', 'Result', 'Cause analysis (data-based draft)', 'Countermeasure (draft)'],
      met: 'Met', nmet: 'Not met', short: 'Too few subgroups',
      hoCols: ['Part No.', 'Characteristic', 'Class', 'Press', 'Subgroups', 'Mean', 'Min X̄', 'Max X̄', 'Offset', 'σ overall', 'Cpk', 'Ppk', 'Req.', 'Result (lower of Cpk/Ppk)'],
      monCols: ['Part No.', 'Characteristic', 'Month', 'Press', 'Subgroups', 'Mean', 'Min X̄', 'Max X̄', 'R̄', 'Margin to LSL', 'Margin to USL'],
      dataCols: ['Part No.', 'Characteristic', 'Class', 'Date', 'Press', 'Lot', 'Inspector', 'x1', 'x2', 'x3', 'x4', 'x5', 'X̄', 'R', 'LSL', 'USL', 'Result'],
      nohoCols: ['Part No.', 'Characteristic', 'Date', 'Lot', 'Inspector', 'X̄', 'Note'],
      nohoNote: 'No press recorded — excluded',
      ho: (h) => 'Press ' + h,
      chartNote: '※ X̄ chart: CL = grand mean, UCL/LCL = CL ± 2.66·MR̄ (I-MR). Orange solid = spec limits (LSL/USL). Point colour = press.',
      sumNote: '※ Cp/Cpk use between/within σ; Pp/Ppk use overall σ of individual readings. Offset = mean − nominal (+ high / − low). Fewer than 5 subgroups are not judged. Cause analysis and countermeasures are drafts generated from the data — review before submitting. By-press results use the lower of Cpk and Ppk.',
      cpkTitle: 'Cpk by characteristic', reqL: 'Req.',
      ok: 'Requirement met — maintain', okP: (v) => `Cpk met, Ppk ${v} — monitor shifts between lots/presses`,
      c: {
        spread: (cp, sw, sbw) => `Excessive spread: Cp ${cp} (σ within ${sw}, σ between/within ${sbw})`,
        spreadB: (cp, cpw) => `Cp ${cp} is below requirement, but within-subgroup capability is high (Cp within ${cpw}) — the spread comes from mean shifts between lots/set-ups, not from within-lot variation`,
        between: (r) => `Between-subgroup variation is ${r}× within-subgroup variation — mean shifts between lots/set-ups`,
        off: (gm, mid, d, up, m) => `Mean ${gm} is ${d} ${up ? 'above' : 'below'} nominal ${mid} (margin to ${up ? 'USL' : 'LSL'}: ${m})`,
        allSide: (up, s) => `All presses run ${up ? 'above' : 'below'} nominal (${s}) — a common setting/tooling offset, not a single-press issue`,
        hos: (s, d) => `Press-to-press mean difference ${d}: ${s}`,
        worst: (h, v) => `${h} has the lowest long-term capability (lower of Cpk/Ppk: ${v})`,
        allPress: (s) => `Every press is below requirement on long-term capability (lower of Cpk/Ppk: ${s}) — the mean drifts within each press over the period`,
        oos: (n) => `${n} reading(s) out of specification`,
        fewK: (k) => `Only ${k} subgroups — low confidence in Cpk (25 or more recommended)`,
        aOff: (t) => `Re-center the setting to nominal ${t}; verify centering at first-piece inspection`,
        aAllSide: (t) => `Correct the common setting target to ${t} on all presses (check punch/die dimensions)`,
        aHos: (h) => `Inspect and adjust ${h} set-up and tooling (punch/die); standardize the setting across presses`,
        aAllPress: 'Control mean drift over time on every press: tool-wear checks with periodic re-adjustment, and a reaction plan for X̄-chart signals',
        aSpread: 'Reduce within-subgroup spread: check tool wear, material thickness variation and gauge repeatability (GR&R)',
        aBetween: 'Strengthen first/middle/last-piece checks at lot and set-up changes; add warning limits at 75% of tolerance',
        aOos: 'Investigate out-of-spec lots and prevent recurrence (8D)',
        aFewK: 'Collect more data and re-evaluate',
        none: (n) => `No inspections with a press number${n ? ` (${n} without press — excluded)` : ''}`, aNone: 'Record the press number and regenerate the report'
      }
    }
  };
  const ITEM_EN = [[/^내경/, 'ID'], [/^외경/, 'OD'], [/^소재 두께/, 'Material thickness'], [/^높이/, 'Height'], [/^진원도/, 'Roundness'], [/^평면도/, 'Flatness'], [/^동심도/, 'Concentricity'], [/^직각도/, 'Squareness'], [/^두께/, 'Thickness'], [/^폭/, 'Width'], [/^거리/, 'Distance'], [/^길이/, 'Length']];
  const itemName = (s, lang) => { s = String(s || '').replace(/\s+/g, ' ').trim(); if (lang !== 'en') return s; for (const [re, en] of ITEM_EN) if (re.test(s)) return s.replace(re, en); return s; };
  const r2 = (v, d) => v == null || !isFinite(v) ? null : +(+v).toFixed(d);
  const fmt = (v, d) => v == null || !isFinite(v) ? '—' : (+v).toFixed(d);
  const decOf = (x) => { const m = (String(x.usl) + ' ' + String(x.lsl)).match(/\.(\d+)/g); return Math.min(4, Math.max(2, ...(m || ['.00']).map(t => t.length - 1)) + 1); };

  /* ---------- ExcelJS 불러오기 ---------- */
  function loadScript(u) { return new Promise((ok, no) => { const s = document.createElement('script'); s.src = u; s.onload = ok; s.onerror = () => no(new Error(u)); document.head.appendChild(s); }); }
  async function needExcel() {
    if (window.ExcelJS) return;
    for (const u of ['https://cdn.jsdelivr.net/npm/exceljs@4.4.0/dist/exceljs.min.js', 'https://cdnjs.cloudflare.com/ajax/libs/exceljs/4.4.0/exceljs.min.js']) {
      try { await loadScript(u); if (window.ExcelJS) return; } catch (e) {}
    }
    throw new Error('엑셀 라이브러리(ExcelJS)를 불러오지 못했습니다');
  }

  /* ---------- 대화상자 ---------- */
  function dialog() {
    let dw = document.getElementById('rptDlg');
    if (!dw) {
      dw = document.createElement('div'); dw.id = 'rptDlg';
      dw.style.cssText = 'position:fixed;inset:0;background:rgba(15,23,42,.45);z-index:60;display:flex;align-items:center;justify-content:center;padding:16px';
      document.body.appendChild(dw);
    }
    const today = kst(), y0 = +today.slice(0, 4), mNow = +today.slice(5, 7);
    const custs = (typeof CUST_ORDER !== 'undefined' ? CUST_ORDER : ['SKF SBC']);
    const sel = (typeof CUST !== 'undefined' && CUST) ? CUST : 'SKF SBC';
    dw.innerHTML = `<div class="card" style="width:min(460px,100%);display:flex;flex-direction:column;gap:12px">
      <h2 style="justify-content:space-between">📑 SPC 정기 보고서 (엑셀) <button class="btn sm" id="rpX">✕</button></h2>
      <p class="note" style="margin:0">고객사 제출용. 기간 안의 검사를 모두 모아 <b>호기별로</b> 정리합니다. 호기가 없는 검사는 계산에서 빼고 「호기 미기재」 시트에 따로 적습니다.</p>
      <div class="row"><label style="width:70px;font-weight:700">고객사</label><select id="rpC" style="flex:1">${custs.map(c => `<option${c === sel ? ' selected' : ''}>${esc(c)}</option>`).join('')}</select></div>
      <div class="row"><label style="width:70px;font-weight:700">기간</label><select id="rpY">${[y0, y0 - 1, y0 - 2].map(y => `<option>${y}</option>`).join('')}</select>
        <div class="seg" id="rpH"></div></div>
      <div class="row" id="rpCu" hidden><label style="width:70px"></label><input type="date" id="rpF"> ~ <input type="date" id="rpT"></div>
      <div class="row"><label style="width:70px;font-weight:700">항목</label><label class="chk"><input type="radio" name="rpS" value="sc" checked> 특별특성만</label><label class="chk"><input type="radio" name="rpS" value="all"> 전체 치수 항목</label></div>
      <div class="row"><label style="width:70px;font-weight:700">언어</label><label class="chk"><input type="radio" name="rpL" value="ko" checked> 한국어</label><label class="chk"><input type="radio" name="rpL" value="en"> English</label><label class="chk"><input type="radio" name="rpL" value="both"> 둘 다</label></div>
      <div class="note" id="rpMsg" style="min-height:20px"></div>
      <button class="btn" id="rpGo" style="justify-content:center;background:var(--blue);color:#fff;border-color:var(--blue)">⬇ 엑셀 만들기</button>
    </div>`;
    dw.hidden = false;
    dw.onclick = (e) => { if (e.target === dw) dw.hidden = true; };
    dw.querySelector('#rpX').onclick = () => dw.hidden = true;
    const segs = () => {
      const P = perOf(dw.querySelector('#rpC').value);
      // 기본 선택: 올해 이미 시작한 기간 중 마지막
      let k = 0; P.forEach(([a], i) => { if (a <= mNow) k = i; });
      dw.querySelector('#rpH').innerHTML = P.map(([a, b], i) => `<button class="btn${i === k ? ' on' : ''}" data-m1="${a}" data-m2="${b}">${a}~${b}월</button>`).join('') + '<button class="btn" data-m1="">직접</button>';
      dw.querySelector('#rpCu').hidden = true;
      dw.querySelectorAll('#rpH .btn').forEach(b => b.onclick = () => { dw.querySelectorAll('#rpH .btn').forEach(x => x.classList.toggle('on', x === b)); dw.querySelector('#rpCu').hidden = !!b.dataset.m1; dw.querySelector('#rpY').disabled = !b.dataset.m1; });
      dw.querySelector('#rpY').disabled = false;
    };
    segs(); dw.querySelector('#rpC').onchange = segs;
    dw.querySelector('#rpF').value = addD(today, -90); dw.querySelector('#rpT').value = addD(today, -1);
    dw.querySelector('#rpGo').onclick = async (e) => {
      const btn = e.currentTarget, msg = dw.querySelector('#rpMsg');
      const hb = dw.querySelector('#rpH .btn.on'), y = +dw.querySelector('#rpY').value, m1 = +hb.dataset.m1 || 0, m2 = +hb.dataset.m2 || 0;
      const per = m1 ? { year: y, m1, m2, from: `${y}-${pad(m1)}-01`, to: `${y}-${pad(m2)}-${lastDay(y, m2)}`, tag: `${y}_${pad(m1)}-${pad(m2)}` }
        : { year: +dw.querySelector('#rpF').value.slice(0, 4), from: dw.querySelector('#rpF').value, to: dw.querySelector('#rpT').value, tag: dw.querySelector('#rpF').value.replace(/-/g, '') + '-' + dw.querySelector('#rpT').value.replace(/-/g, '') };
      if (!per.from || !per.to || per.from > per.to) { dw.querySelector('#rpMsg').innerHTML = '<span class="b">기간을 확인하세요</span>'; return; }
      const opt = { cust: dw.querySelector('#rpC').value, ...per,
        sc: dw.querySelector('[name=rpS]:checked').value === 'sc', lang: dw.querySelector('[name=rpL]:checked').value };
      btn.disabled = true;
      try { const nn = await build(opt, (t) => msg.textContent = t); msg.innerHTML = '✅ 내려받기 완료' + (nn ? `<br><span class="b">⚠️ 호기 미기재 검사 ${nn}건은 계산에서 뺐습니다</span> → <a href="spc_ho.html?cust=${encodeURIComponent(opt.cust)}&from=${opt.from}&to=${opt.to}" target="_blank">🏷️ 호기 입력하러 가기</a>` : ''); }
      catch (err) { msg.innerHTML = '<span class="b">' + esc(err.message) + '</span>'; }
      btn.disabled = false;
    };
  }

  /* ---------- 데이터 ---------- */
  async function collect(opt, say) {
    const from = opt.from, end = opt.to;
    const today = kst(), to = end < today ? end : today;
    if (from > today) throw new Error('아직 시작하지 않은 기간입니다');
    say('항목 목록 읽는 중…');
    const all = await rpc('spc_items', { p_from: from, p_to: to }) || [];
    const items = all.filter(x => custOf(x.customer) === opt.cust && (!opt.sc || isSC(x.special_char)))
      .sort((a, b) => a.part_number.localeCompare(b.part_number) || a.item_no - b.item_no);
    if (!items.length) throw new Error(`${opt.cust} — 이 기간에 ${opt.sc ? '특별특성 ' : ''}측정 항목이 없습니다`);
    const out = []; let i = 0;
    async function worker() {
      while (i < items.length) {
        const x = items[i++]; say(`측정값 읽는 중… ${Math.min(i, items.length)} / ${items.length}`);
        const ser = await rpc('spc_series', { p_part: x.part_id, p_item: x.item_no, p_lsl: x.lsl, p_usl: x.usl, p_from: from, p_to: to }) || [];
        ser.forEach(s => { s.vals = (s.vals || []).map(Number); });
        out.push({ x, ser });
      }
    }
    await Promise.all([worker(), worker(), worker(), worker()]);
    out.sort((a, b) => items.indexOf(a.x) - items.indexOf(b.x));
    out.forEach(prep);
    return { from, to, items: out };
  }
  /* 항목 하나: 호기 있는 부분군만으로 계산 · 호기별 · 월별 */
  function prep(o) {
      const x = o.x;
      o.rows = o.ser.filter(s => s.ho != null && s.ho !== '');
      o.noho = o.ser.filter(s => s.ho == null || s.ho === '');
      o.L = o.rows.length >= 2 ? calc(o.rows, x) : null;
      o.ok = !!(o.L && o.rows.length >= 5);
      o.req = need(x); o.mid = x.one_sided ? null : (+x.lsl + +x.usl) / 2;
      o.hos = [...new Set(o.rows.map(r => +r.ho))].sort((a, b) => a - b);
      o.byHo = o.hos.map(h => { const rs = o.rows.filter(r => +r.ho === h); return { h, rows: rs, L: calc(rs, x) }; });
      const mon = new Map(); o.rows.forEach(r => { const k = String(r.d).slice(0, 7) + '|' + r.ho; if (!mon.has(k)) mon.set(k, []); mon.get(k).push(r); });
      o.byMon = [...mon.entries()].sort().map(([k, rs]) => ({ m: k.split('|')[0], h: +k.split('|')[1], rows: rs }));
      return o;
  }
  /* spc.html 상세 화면·과제 등록용: 미달이면 [원인, 대책] 초안 */
  function analyze(x, ser, lang = 'ko') {
    const o = prep({ x, ser: (ser || []).map(s => ({ ...s, vals: (s.vals || []).map(Number) })) });
    return { o, ok: o.ok, met: !!(o.ok && o.L.cpk != null && o.L.cpk >= o.req), fix: cause(o, lang) };
  }

  /* 미달 원인 · 대책 자동 초안 */
  function cause(o, lang) {
    const t = T[lang].c, x = o.x, L = o.L, d = decOf(x), P = T[lang].ho;
    if (!o.rows.length) return [t.none(o.noho.length), t.aNone];
    if (!o.ok) return [t.fewK(o.rows.length), t.aFewK];
    if (L.cpk != null && L.cpk >= o.req) return null;
    const tol = +x.usl - +x.lsl, half = tol / 2, cpw = !x.one_sided && L.sw > 0 ? tol / (6 * L.sw) : null;
    const pk = (h) => Math.min(h.L.cpk == null ? 99 : h.L.cpk, h.L.ppk == null ? 99 : h.L.ppk);
    const hv = o.byHo.filter(h => h.rows.length >= 3 && h.L), hv5 = hv.filter(h => h.rows.length >= 5);
    const SP = [], CE = [], PR = [], A = [];
    // 산포: Cp(군내+군간) 미달 → 군내 능력이 충분하면 원인은 LOT·세팅 간 평균 이동
    const spreadBad = L.cp != null && L.cp < o.req;
    if (spreadBad) {
      if (cpw != null && cpw >= o.req) { SP.push(t.spreadB(fmt(L.cp, 2), fmt(cpw, 2))); A.push(t.aBetween); }
      else { SP.push(t.spread(fmt(L.cp, 2), fmt(L.sw, 4), fmt(L.sbw, 4))); A.push(t.aSpread); }
    }
    // 치우침: 평균이 규격중심에서 공차 반폭의 20% 이상 → 모든 호기가 같은 쪽이면 공통 세팅·금형 문제
    if (o.mid != null) {
      const off = L.gm - o.mid;
      if (Math.abs(off) / half >= 0.2) {
        const up = off > 0;
        CE.push(t.off(fmt(L.gm, d), fmt(o.mid, d), fmt(Math.abs(off), d), up, fmt(up ? +x.usl - L.gm : L.gm - +x.lsl, d)));
        const same = hv.length >= 2 && hv.every(h => (h.L.gm - o.mid) * off > 0 && Math.abs(h.L.gm - o.mid) / half >= 0.2);
        if (same) { CE.push(t.allSide(up, hv.map(h => P(h.h) + ' ' + fmt(h.L.gm, d)).join(' / '))); A.push(t.aAllSide(fmt(o.mid, d))); }
        else A.push(t.aOff(fmt(o.mid, d)));
      }
    }
    // 호기: 평균 차이 · 장기 능력(Cpk·Ppk 중 낮은 값)
    if (hv.length >= 2) {
      const ms = hv.map(h => h.L.gm), dd = Math.max(...ms) - Math.min(...ms);
      if (!CE.some(c => c.includes(P(hv[0].h))) && (dd >= 0.1 * tol || (L.so > 0 && dd >= 0.5 * L.so))) PR.push(t.hos(hv.map(h => P(h.h) + ' ' + fmt(h.L.gm, d)).join(' / '), fmt(dd, d)));
      const bad = hv5.filter(h => pk(h) < o.req);
      if (hv5.length >= 2 && bad.length === hv5.length) { PR.push(t.allPress(hv5.map(h => P(h.h) + ' ' + fmt(pk(h), 2)).join(' / '))); A.push(t.aAllPress); }
      else if (bad.length) { const w = bad.sort((a, b) => pk(a) - pk(b))[0]; PR.push(t.worst(P(w.h), fmt(pk(w), 2))); A.push(t.aHos(P(w.h))); }
    } else if (!spreadBad && !CE.length && L.sw > 0 && L.sbw / L.sw >= 2) { SP.push(t.between(fmt(L.sbw / L.sw, 1))); A.push(t.aBetween); }
    const C = spreadBad ? [...SP, ...PR, ...CE] : [...CE, ...PR, ...SP];
    if (L.oos) { C.push(t.oos(L.oos)); A.push(t.aOos); }
    if (o.rows.length < 25) { C.push(t.fewK(o.rows.length)); A.push(t.aFewK); }
    if (!A.length) A.push(t.aBetween);
    const num = (a) => a.map((s, i) => '①②③④⑤⑥⑦⑧'[i] + ' ' + s).join('\n');
    return [num(C), num([...new Set(A)])];
  }

  /* ---------- 관리도 그림 (캔버스 → PNG) ---------- */
  function chartPng(o, lang) {
    const W = 1100, H = 420, cv = document.createElement('canvas'); cv.width = W * 2; cv.height = H * 2;
    const g = cv.getContext('2d'); g.scale(2, 2); g.fillStyle = '#fff'; g.fillRect(0, 0, W, H);
    const x = o.x, L = o.L, rows = o.rows, d = decOf(x), lsl = +x.lsl, usl = +x.usl;
    g.font = 'bold 15px Arial'; g.fillStyle = '#0f172a';
    g.fillText(`${x.part_number} · ${x.item_no}. ${itemName(x.item_name, lang)}${x.special_char ? ' [' + x.special_char + ']' : ''}`, 14, 22);
    g.font = '12px Arial'; g.fillStyle = '#475569';
    g.fillText(`Cpk ${fmt(L.cpk, 2)} · Ppk ${fmt(L.ppk, 2)} · k=${rows.length} · ${T[lang].reqL} ${o.req}`, 14, 40);
    // 호기 범례
    let lx = W - 14; g.textAlign = 'right';
    [...o.hos].reverse().forEach(h => { const s = T[lang].ho(h); g.fillStyle = '#334155'; g.fillText(s, lx, 22); lx -= g.measureText(s).width + 6; g.fillStyle = HO_COL[o.hos.indexOf(h) % HO_COL.length]; g.beginPath(); g.arc(lx, 18, 5, 0, 7); g.fill(); lx -= 16; });
    g.textAlign = 'left';
    const panel = (top, hh, ys, lines, lab) => {
      const x0 = 70, x1 = W - 20, y0 = top, y1 = top + hh;
      let lo = Math.min(...ys, ...lines.map(l => l.v)), hi = Math.max(...ys, ...lines.map(l => l.v)); const pad = (hi - lo) * .08 || 0.001; lo -= pad; hi += pad;
      const X = (i) => x0 + (ys.length < 2 ? .5 : i / (ys.length - 1)) * (x1 - x0), Y = (v) => y0 + (hi - v) / (hi - lo) * (y1 - y0);
      g.strokeStyle = '#e2e8f0'; g.lineWidth = 1; g.strokeRect(x0, y0, x1 - x0, y1 - y0);
      g.font = '11px Arial'; g.fillStyle = '#64748b'; g.fillText(lab, 8, y0 + 12);
      lines.forEach(l => { g.strokeStyle = l.c; g.lineWidth = l.w || 1; g.setLineDash(l.dash || []); g.beginPath(); g.moveTo(x0, Y(l.v)); g.lineTo(x1, Y(l.v)); g.stroke(); g.setLineDash([]); });
      // 이름표가 겹치면 위아래로 벌림
      const lab2 = lines.map(l => ({ l, y: Y(l.v) + 4 })).sort((a, b) => a.y - b.y);
      for (let i = 1; i < lab2.length; i++) if (lab2[i].y - lab2[i - 1].y < 11) lab2[i].y = lab2[i - 1].y + 11;
      g.textAlign = 'right'; lab2.forEach(({ l, y }) => { g.fillStyle = l.c; g.fillText(l.t + ' ' + fmt(l.v, l.d), x0 - 4, y); }); g.textAlign = 'left';
      g.strokeStyle = '#94a3b8'; g.lineWidth = 1; g.beginPath(); ys.forEach((v, i) => i ? g.lineTo(X(i), Y(v)) : g.moveTo(X(i), Y(v))); g.stroke();
      ys.forEach((v, i) => { g.fillStyle = HO_COL[o.hos.indexOf(+rows[i].ho) % HO_COL.length]; g.beginPath(); g.arc(X(i), Y(v), 3.2, 0, 7); g.fill(); });
      return X;
    };
    const xb = rows.map(r => +r.xbar), rr = rows.map(r => +r.r);
    const sl = [{ v: L.ucl, c: '#dc2626', dash: [5, 4], t: 'UCL', d }, { v: L.gm, c: '#4f46e5', t: 'CL', d }, { v: L.lcl, c: '#dc2626', dash: [5, 4], t: 'LCL', d }, { v: usl, c: '#d97706', w: 1.6, t: 'USL', d }];
    if (!x.one_sided) sl.push({ v: lsl, c: '#d97706', w: 1.6, t: 'LSL', d });
    const X = panel(52, 250, xb, sl, 'X̄');
    panel(318, 80, rr, [{ v: L.rucl, c: '#dc2626', dash: [5, 4], t: 'UCL', d }, { v: L.rbar, c: '#4f46e5', t: 'R̄', d }], 'R');
    // 날짜 눈금
    g.fillStyle = '#64748b'; g.font = '10px Arial'; g.textAlign = 'center';
    const step = Math.max(1, Math.ceil(rows.length / 12)); rows.forEach((r, i) => { if (i % step === 0 || i === rows.length - 1) g.fillText(String(r.d).slice(5), X(i), 414); });
    return cv.toDataURL('image/png');
  }
  function cpkPng(list, lang) {
    const W = 1100, H = 60 + list.length * 26, cv = document.createElement('canvas'); cv.width = W * 2; cv.height = H * 2;
    const g = cv.getContext('2d'); g.scale(2, 2); g.fillStyle = '#fff'; g.fillRect(0, 0, W, H);
    g.font = 'bold 15px Arial'; g.fillStyle = '#0f172a'; g.fillText(T[lang].cpkTitle, 14, 24);
    const x0 = 330, x1 = W - 70, mx = Math.max(2, ...list.map(o => o.L && o.L.cpk != null ? Math.min(o.L.cpk, 10) : 0)), X = (v) => x0 + v / mx * (x1 - x0);
    list.forEach((o, i) => {
      const y = 44 + i * 26, v = o.ok && o.L.cpk != null ? o.L.cpk : null;
      g.font = '12px Arial'; g.fillStyle = '#334155'; g.textAlign = 'right';
      g.fillText(`${o.x.part_number} · ${itemName(o.x.item_name, lang)}`.slice(0, 44), x0 - 8, y + 13); g.textAlign = 'left';
      if (v != null) { g.fillStyle = v < 1 ? '#dc2626' : v < o.req ? '#d97706' : '#059669'; g.fillRect(x0, y + 2, Math.max(2, X(Math.min(v, mx)) - x0), 16); g.fillStyle = '#0f172a'; g.font = 'bold 12px Arial'; g.fillText(fmt(v, 2), X(Math.min(v, mx)) + 6, y + 15); }
      else { g.fillStyle = '#94a3b8'; g.fillText('—', x0 + 4, y + 15); }
      g.strokeStyle = '#0f172a'; g.setLineDash([4, 3]); g.beginPath(); g.moveTo(X(o.req), y); g.lineTo(X(o.req), y + 20); g.stroke(); g.setLineDash([]);
    });
    return { url: cv.toDataURL('image/png'), w: W, h: H };
  }

  /* ---------- 엑셀 ---------- */
  const thin = { style: 'thin', color: { argb: 'FF999999' } }, BOX = { top: thin, left: thin, bottom: thin, right: thin };
  const F = (o = {}) => ({ name: 'Arial', size: 10, ...o });
  const fill = (c) => ({ type: 'pattern', pattern: 'solid', fgColor: { argb: 'FF' + c } });
  function header(ws, r, cols, widths) {
    cols.forEach((c, i) => { const x = ws.getCell(r, i + 1); x.value = c; x.font = F({ bold: true, color: { argb: 'FFFFFFFF' } }); x.fill = fill(NAVY); x.alignment = { horizontal: 'center', vertical: 'middle', wrapText: true }; x.border = BOX; });
    ws.getRow(r).height = 30;
    if (widths) widths.forEach((w, i) => ws.getColumn(i + 1).width = w);
  }
  function put(ws, r, vals, fmts, opt = {}) {
    vals.forEach((v, i) => { const c = ws.getCell(r, i + 1); c.value = v; c.font = F(); c.border = BOX; c.alignment = { horizontal: opt.left && opt.left.includes(i + 1) ? 'left' : 'center', vertical: 'middle', wrapText: !!(opt.wrap && opt.wrap.includes(i + 1)) }; if (fmts && fmts[i]) c.numFmt = fmts[i]; });
  }

  async function book(D, opt, lang) {
    const t = T[lang], S = t.sh, wb = new ExcelJS.Workbook(); wb.creator = me() || 'SPC';
    const list = D.items, judged = list.filter(o => o.ok && o.L.cpk != null);
    const nMet = judged.filter(o => o.L.cpk >= o.req).length, nNo = judged.length - nMet;
    const nNoho = list.reduce((a, o) => a + o.noho.length, 0), nK = list.reduce((a, o) => a + o.rows.length, 0);
    const minCpk = judged.length ? Math.min(...judged.map(o => o.L.cpk)) : null;
    const period = `${D.from.replace(/-/g, '.')} ~ ${D.to.replace(/-/g, '.')}`;

    /* 표지 */
    const cv = wb.addWorksheet(S.cover, { views: [{ showGridLines: false }], pageSetup: { orientation: 'portrait', fitToPage: true, fitToWidth: 1, fitToHeight: 1 } });
    [3, 18, 18, 18, 18, 14, 14, 14].forEach((w, i) => cv.getColumn(i + 1).width = w);
    t.sign.forEach((s, j) => { const c = cv.getCell(2, 6 + j); c.value = s; c.font = F({ bold: true }); c.alignment = { horizontal: 'center' }; c.border = BOX; c.fill = fill('D9E1F2'); cv.getCell(3, 6 + j).border = BOX; });
    cv.getRow(3).height = 42;
    cv.mergeCells('B6:H6'); Object.assign(cv.getCell('B6'), { value: t.title(opt.cust, opt.sc) }); cv.getCell('B6').font = F({ bold: true, size: 20, color: { argb: 'FF' + NAVY } }); cv.getCell('B6').alignment = { horizontal: 'center', vertical: 'middle', wrapText: true }; cv.getRow(6).height = 60;
    cv.mergeCells('B7:H7'); cv.getCell('B7').value = t.half(opt) + ' · ' + t.sub; cv.getCell('B7').font = F({ size: 12, color: { argb: 'FF595959' } }); cv.getCell('B7').alignment = { horizontal: 'center' };
    const info = [opt.cust, t.scope(list.length, opt.sc), period, t.dataTxt, t.req(opt.sc), kst().replace(/-/g, '.'), [t.dept, me()].filter(Boolean).join(' · ')];
    let r = 10;
    t.info.forEach((k, i) => { const a = cv.getCell(r, 2); a.value = k; a.font = F({ bold: true, size: 11, color: { argb: 'FFFFFFFF' } }); a.fill = fill(NAVY); a.alignment = { horizontal: 'center', vertical: 'middle' }; a.border = BOX;
      cv.mergeCells(r, 3, r, 8); const b = cv.getCell(r, 3); b.value = info[i]; b.font = F({ size: 11 }); b.alignment = { vertical: 'middle', indent: 1 }; for (let j = 3; j <= 8; j++) cv.getCell(r, j).border = BOX; cv.getRow(r).height = 22; r++; });
    r++;
    const kv = [list.length, nMet, nNo, minCpk == null ? '—' : r2(minCpk, 2), nK, nNoho];
    t.kpi.forEach((k, j) => { const col = 2 + (j % 3) * 2, rr = r + Math.floor(j / 3) * 3;
      cv.mergeCells(rr, col, rr, col + 1); cv.mergeCells(rr + 1, col, rr + 1, col + 1);
      const a = cv.getCell(rr, col); a.value = k; a.font = F({ bold: true, color: { argb: 'FF595959' } }); a.alignment = { horizontal: 'center' }; a.fill = fill('F2F2F2');
      const b = cv.getCell(rr + 1, col); b.value = kv[j]; b.font = F({ bold: true, size: 20, color: { argb: 'FF' + ((j === 2 && nNo) || (j === 5 && nNoho) ? 'C00000' : NAVY) } }); b.alignment = { horizontal: 'center', vertical: 'middle' }; if (j === 3) b.numFmt = '0.00';
      for (let q = 0; q < 2; q++) for (let c2 = col; c2 <= col + 1; c2++) cv.getCell(rr + q, c2).border = BOX;
      cv.getRow(rr + 1).height = 36; });
    r += 7;
    cv.getCell(r, 2).value = t.toc; cv.getCell(r, 2).font = F({ bold: true, size: 12, color: { argb: 'FF' + NAVY } }); r++;
    const tocKeys = ['sum', 'chart', 'ho', 'mon', 'data'].concat(nNoho ? ['noho'] : []);
    tocKeys.forEach(k => { const a = cv.getCell(r, 2); a.value = { text: S[k], hyperlink: `#'${S[k]}'!A1` }; a.font = F({ size: 11, color: { argb: 'FF0563C1' }, underline: true });
      cv.mergeCells(r, 3, r, 8); cv.getCell(r, 3).value = t.tocs[k]; cv.getCell(r, 3).font = F({ color: k === 'noho' ? { argb: 'FFC00000' } : undefined }); r++; });

    /* 요약 */
    const su = wb.addWorksheet(S.sum, { views: [{ state: 'frozen', xSplit: 4, ySplit: 4 }], pageSetup: { orientation: 'landscape', fitToPage: true, fitToWidth: 1, fitToHeight: 0 } });
    su.getCell('A1').value = t.title(opt.cust, opt.sc) + ' — ' + t.half(opt) + ' (' + period + ')'; su.getCell('A1').font = F({ bold: true, size: 14 });
    su.getCell('A2').value = t.sumNote; su.getCell('A2').font = F({ size: 9, color: { argb: 'FF666666' } });
    header(su, 4, t.sumCols, [5, 14, 12, 18, 6, 9, 9, 9, 8, 5, 12, 10, 9, 9, 9, 9, 7, 7, 7, 7, 6, 8, 9, 60, 46]);
    list.forEach((o, i) => {
      const x = o.x, L = o.L, rr = 5 + i, d = decOf(x), cz = cause(o, lang), f = '0.' + '0'.repeat(d);
      const res = !o.ok ? t.short : L.cpk >= o.req ? t.met : t.nmet;
      put(su, rr, [i + 1, x.part_number, x.part_name || '', itemName(x.item_name, lang), x.special_char || '', +x.lsl, +x.usl, o.mid, o.rows.length, L ? L.n : null,
        o.hos.map(h => T[lang].ho(h)).join(', '), L ? r2(L.gm, 5) : null, L && o.mid != null ? r2(L.gm - o.mid, 5) : null, L ? r2(L.sw, 5) : null, L ? r2(L.sbw, 5) : null, L ? r2(L.so, 5) : null,
        L ? r2(L.cp, 2) : null, L ? r2(L.cpk, 2) : null, L ? r2(L.pp, 2) : null, L ? r2(L.ppk, 2) : null, o.req, L ? L.oos : null, res,
        cz ? cz[0] : t.ok, cz ? cz[1] : (L && L.ppk != null && L.ppk < o.req ? t.okP(fmt(L.ppk, 2)) : t.ok)],
        [, , , , , f, f, f, , , , f, '+' + f + ';-' + f + ';' + f, '0.0000', '0.0000', '0.0000', '0.00', '0.00', '0.00', '0.00', '0.00'], { left: [3, 4, 11, 24, 25], wrap: [11, 24, 25] });
      const col = !o.ok ? 'EDEDED' : L.cpk >= o.req ? 'E2F5E9' : 'FDE2E2';
      [18, 23].forEach(j => su.getCell(rr, j).fill = fill(col));
      if (cz) su.getRow(rr).height = Math.max(30, 15 * Math.max(cz[0].split('\n').length, cz[1].split('\n').length) + 6);
      else su.getRow(rr).height = 24;
    });
    su.autoFilter = { from: { row: 4, column: 1 }, to: { row: 4 + list.length, column: t.sumCols.length } };

    /* 관리도 */
    const ch = wb.addWorksheet(S.chart, { views: [{ showGridLines: false }], pageSetup: { orientation: 'landscape', fitToPage: true, fitToWidth: 1, fitToHeight: 0 } });
    ch.getColumn(1).width = 2;
    ch.getCell('B1').value = S.chart + ' — ' + t.half(opt); ch.getCell('B1').font = F({ bold: true, size: 14 });
    ch.getCell('B2').value = t.chartNote; ch.getCell('B2').font = F({ size: 9, color: { argb: 'FF666666' } });
    const cp = cpkPng(list, lang); let y = 3;
    ch.addImage(wb.addImage({ base64: cp.url, extension: 'png' }), { tl: { col: 1, row: y }, ext: { width: cp.w * .8, height: cp.h * .8 } });
    y += Math.ceil(cp.h * .8 / 20) + 2;
    list.forEach(o => { if (!o.L || o.rows.length < 2) return; const id = wb.addImage({ base64: chartPng(o, lang), extension: 'png' });
      ch.addImage(id, { tl: { col: 1, row: y }, ext: { width: 880, height: 336 } }); y += 18; });

    /* 호기별 */
    const hw = wb.addWorksheet(S.ho, { views: [{ state: 'frozen', ySplit: 1 }] });
    header(hw, 1, t.hoCols, [14, 18, 6, 10, 7, 11, 11, 11, 10, 10, 8, 8, 6, 9]); r = 2;
    list.forEach(o => { const x = o.x, d = decOf(x), f = '0.' + '0'.repeat(d);
      o.byHo.forEach(b => { const L = b.L, xb = b.rows.map(q => +q.xbar), okk = b.rows.length >= 5 && L && L.cpk != null;
        put(hw, r, [x.part_number, itemName(x.item_name, lang), x.special_char || '', T[lang].ho(b.h), b.rows.length, L ? r2(L.gm, 5) : null, Math.min(...xb), Math.max(...xb),
          L && o.mid != null ? r2(L.gm - o.mid, 5) : null, L ? r2(L.so, 5) : null, okk ? r2(L.cpk, 2) : null, L ? r2(L.ppk, 2) : null, o.req, !okk ? t.short : Math.min(L.cpk, L.ppk == null ? 99 : L.ppk) >= o.req ? t.met : t.nmet],
          [, , , , , f, f, f, '+' + f + ';-' + f + ';' + f, '0.0000', '0.00', '0.00', '0.00'], { left: [2] });
        if (okk) hw.getCell(r, 14).fill = fill(Math.min(L.cpk, L.ppk == null ? 99 : L.ppk) >= o.req ? 'E2F5E9' : 'FDE2E2');
        r++; }); });
    hw.autoFilter = { from: { row: 1, column: 1 }, to: { row: r - 1, column: t.hoCols.length } };

    /* 월별 */
    const mw = wb.addWorksheet(S.mon, { views: [{ state: 'frozen', ySplit: 1 }] });
    header(mw, 1, t.monCols, [14, 18, 9, 10, 7, 11, 11, 11, 9, 10, 10]); r = 2;
    list.forEach(o => { const x = o.x, d = decOf(x), f = '0.' + '0'.repeat(d);
      o.byMon.forEach(b => { const xb = b.rows.map(q => +q.xbar), m = xb.reduce((a, v) => a + v, 0) / xb.length, rb = b.rows.reduce((a, q) => a + +q.r, 0) / b.rows.length;
        put(mw, r, [x.part_number, itemName(x.item_name, lang), b.m, T[lang].ho(b.h), b.rows.length, r2(m, 5), Math.min(...xb), Math.max(...xb), r2(rb, 5), x.one_sided ? null : r2(Math.min(...xb) - +x.lsl, 5), r2(+x.usl - Math.max(...xb), 5)],
          [, , , , , f, f, f, '0.0000', f, f], { left: [2] }); r++; }); });
    mw.autoFilter = { from: { row: 1, column: 1 }, to: { row: r - 1, column: t.monCols.length } };

    /* 측정데이터 */
    const dw = wb.addWorksheet(S.data, { views: [{ state: 'frozen', ySplit: 1 }] });
    header(dw, 1, t.dataCols, [14, 18, 6, 11, 10, 16, 10, 9, 9, 9, 9, 9, 10, 9, 9, 9, 7]); r = 2;
    list.forEach(o => { const x = o.x, d = decOf(x), f = '0.' + '0'.repeat(d);
      o.rows.forEach(q => { const v = q.vals.slice(0, 5); while (v.length < 5) v.push(null);
        const ng = q.vals.some(z => z < +x.lsl || z > +x.usl);
        put(dw, r, [x.part_number, itemName(x.item_name, lang), x.special_char || '', String(q.d), T[lang].ho(q.ho), q.lot_no || '', q.inspector || '', ...v, r2(q.xbar, 5), r2(q.r, 5), +x.lsl, +x.usl, ng ? 'NG' : 'OK'],
          [, , , , , , , f, f, f, f, f, f, f, f, f], { left: [2] });
        if (ng) dw.getCell(r, 17).fill = fill('FDE2E2'); r++; }); });
    dw.autoFilter = { from: { row: 1, column: 1 }, to: { row: r - 1, column: t.dataCols.length } };

    /* 호기 미기재 */
    if (nNoho) {
      const nw = wb.addWorksheet(S.noho, { properties: { tabColor: { argb: 'FFC00000' } }, views: [{ state: 'frozen', ySplit: 1 }] });
      header(nw, 1, t.nohoCols, [14, 18, 11, 16, 10, 11, 26]); r = 2;
      list.forEach(o => { const f = '0.' + '0'.repeat(decOf(o.x));
        o.noho.forEach(q => { put(nw, r, [o.x.part_number, itemName(o.x.item_name, lang), String(q.d), q.lot_no || '', q.inspector || '', r2(q.xbar, 5), t.nohoNote], [, , , , , f], { left: [2, 7] }); r++; }); });
    }
    return wb;
  }

  async function build(opt, say) {
    await needExcel();
    const D = await collect(opt, say);
    for (const lang of opt.lang === 'both' ? ['ko', 'en'] : [opt.lang]) {
      say((lang === 'en' ? 'English' : '한국어') + ' 엑셀 만드는 중…');
      const wb = await book(D, opt, lang), buf = await wb.xlsx.writeBuffer();
      const a = document.createElement('a'); a.href = URL.createObjectURL(new Blob([buf], { type: 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet' }));
      a.download = T[lang].file(opt.cust, opt); document.body.appendChild(a); a.click(); setTimeout(() => { URL.revokeObjectURL(a.href); a.remove(); }, 2000);
    }
    return D.items.reduce((a, o) => a + o.noho.length, 0);
  }

  window.spcReport = { open: dialog, build, collect, analyze };
})();
