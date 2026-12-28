// ============================================================
//  win_gesture.js — 창 공통 조작 (트윈팩토리 화면들이 같이 씀)
//   ① 위아래로 끌기          : 창 내용 스크롤 (마우스. 손가락은 원래대로)
//   ② 0.35초 길게 누른 뒤 끌기 : 창이 따라오고, 사방 어디로든 젖히면 닫힘. 조금만 끌면 제자리
//  쓰는 법: winGesture([{win:'#modal .ms', close:closeModal}, …])   win=움직일 창, close=그 창을 닫는 함수
//  글 넣는 칸 · 선택 칸 · 막대 조절에서는 작동하지 않는다
// ============================================================
(function () {
  if (window.winGesture) return;
  const HOLD = 350, SLOP = 6, FAR = 90, FAST = 0.6;   // 길게 누름(ms) · 손떨림(px) · 젖힘 거리(px) · 젖힘 빠르기(px/ms)
  const SKIP = 'input,textarea,select,option,[contenteditable]';
  const list = [];
  let g = null, eatUntil = 0;

  const st = document.createElement('style');
  st.textContent = '.wg-held{cursor:grabbing!important;outline:2px solid #38bdf8;outline-offset:-2px;box-shadow:0 24px 60px rgba(0,0,0,.7)!important;user-select:none;-webkit-user-select:none}';
  document.head.appendChild(st);

  function scroller(el, win) {
    for (let e = el; e; e = e.parentElement) {
      if (e.scrollHeight > e.clientHeight + 1 && /auto|scroll/.test(getComputedStyle(e).overflowY)) return e;
      if (e === win) return null;
    }
    return null;
  }
  function move(dx, dy) { g.win.style.transform = `translate(${dx}px,${dy}px) rotate(${Math.max(-6, Math.min(6, dx / 60))}deg)`; }
  function clean(w) { w.classList.remove('wg-held'); w.style.transition = w.style.transform = w.style.opacity = ''; }
  function fly(q, dx, dy) {
    const w = q.win, n = Math.hypot(dx, dy) || 1, far = Math.max(innerWidth, innerHeight);
    w.style.transition = 'transform .24s ease-in,opacity .24s ease-in';
    w.style.transform = `translate(${dx / n * far}px,${dy / n * far}px) rotate(${dx / n * 10}deg)`; w.style.opacity = '0';
    setTimeout(() => { try { q.close(); } finally { clean(w); } }, 240);
  }
  function back(w) {
    w.classList.remove('wg-held'); w.style.transition = 'transform .18s ease-out'; w.style.transform = 'none';
    setTimeout(() => { if (!g || g.win !== w) clean(w); }, 190);
  }
  function end(e, cancel) {
    if (!g || (e && e.pointerId !== g.id)) return;
    const q = g; g = null; clearTimeout(q.t);
    if (q.moved) eatUntil = Date.now() + 80;            // 끈 뒤에 딸려 오는 '누름'은 버림
    if (!q.held) return;
    const dx = q.x - q.X, dy = q.y - q.Y, d = Math.hypot(dx, dy);
    if (!cancel && (d > FAR || (d > 30 && q.v > FAST && Date.now() - q.last < 80))) fly(q, dx, dy); else back(q.win);
  }

  addEventListener('pointerdown', e => {
    if (g) { end(null, true); return; }                 // 두 번째 손가락 = 취소
    if (e.button !== 0 || !e.isPrimary || !e.target.closest || e.target.closest(SKIP)) return;
    let win = null; const it = list.find(i => (win = e.target.closest(i.win)));
    if (!it) return;
    const r = e.target.getBoundingClientRect();
    if (e.target.clientWidth && e.clientX > r.left + e.target.clientLeft + e.target.clientWidth) return;   // 스크롤 막대
    const me = g = { id: e.pointerId, win, close: it.close, X: e.clientX, Y: e.clientY, x: e.clientX, y: e.clientY, v: 0, last: Date.now(), mouse: e.pointerType === 'mouse' };
    me.sc = scroller(e.target, win); me.top = me.sc ? me.sc.scrollTop : 0;
    me.t = setTimeout(() => {
      if (g !== me || me.moved) return;
      me.held = true; if (it.hold) it.hold();
      win.style.transition = 'none'; win.classList.add('wg-held'); if (navigator.vibrate && !me.mouse) navigator.vibrate(15);
    }, HOLD);
  }, true);
  addEventListener('pointermove', e => {
    if (!g || e.pointerId !== g.id) return;
    if (g.mouse && !e.buttons) { end(null, true); return; }   // 화면 밖에서 단추를 뗐음
    const dx = e.clientX - g.X, dy = e.clientY - g.Y, now = Date.now(), dt = Math.max(1, now - g.last);
    g.v = g.v * .4 + Math.hypot(e.clientX - g.x, e.clientY - g.y) / dt * .6; g.x = e.clientX; g.y = e.clientY; g.last = now;
    if (!g.moved && Math.hypot(dx, dy) < SLOP) return;
    if (!g.moved) { g.moved = true; clearTimeout(g.t); }
    if (g.held) move(dx, dy); else if (g.mouse && g.sc) g.sc.scrollTop = g.top - dy;
  }, true);
  addEventListener('pointerup', e => end(e), true);
  addEventListener('pointercancel', e => end(e, true), true);
  addEventListener('blur', () => end(null, true));
  addEventListener('touchmove', e => { if (g && g.held && e.cancelable) e.preventDefault(); }, { passive: false, capture: true });
  addEventListener('contextmenu', e => { if (g && g.held) e.preventDefault(); }, true);
  for (const t of ['selectstart', 'dragstart']) addEventListener(t, e => { if (g) e.preventDefault(); }, true);
  addEventListener('click', e => { if (Date.now() < eatUntil) { eatUntil = 0; e.preventDefault(); e.stopPropagation(); } }, true);

  window.winGesture = a => { list.push(...a); };
})();
