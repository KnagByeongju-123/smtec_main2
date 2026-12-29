// ============================================================
//  app_who.js — 앱 변경이력에 「누가」를 남긴다 (kimsanggi85-del.github.io 의 앱 공용 · <head> 맨 앞에서 로드)
//   서버 저장 요청에 이름 · 앱 이름 · 손으로 한 저장인지를 실어 보낸다 → 서버가 바꾸기 전 → 후와 함께 기록한다
//   이름 : ① 그 앱의 로그인·작업자 선택(window.tjMe) ② 포털에서 앱을 열 때 넘겨받은 이름(7일) ③ 앱에 적어 둔 이름(data-typed)
//   이름을 모르는 채 손으로 저장하면 아래쪽에 이름 고르는 줄이 나온다 (저장은 이미 끝났고, 하던 일을 막지 않는다)
//   조회 : 포털 > 앱 변경이력 (smtec_main2/app_change_view.html)
//  <script src="…/Daily-Production-Report/app_who.js?v=1" data-app="일일 생산일보" data-typed="tj_me"></script>
// ============================================================
(function () {
  if (window.tjWho) return;
  const SB = 'https://omngtyewdaqpphnzeate.supabase.co', LK = 'tj_who', DAY = 864e5, IDLE = 20000;
  const D = (document.currentScript && document.currentScript.dataset) || {}, APP = D.app || document.title;
  const ls = {
    get(k) { try { return localStorage.getItem(k); } catch (_) { return null; } },
    set(k, v) { try { if (v == null) localStorage.removeItem(k); else localStorage.setItem(k, v); } catch (_) {} },
    obj(k) { try { return JSON.parse(localStorage.getItem(k) || 'null'); } catch (_) { return null; } },
  };
  const text = (v) => (typeof v === 'string' ? v.trim().slice(0, 40) : '');
  let given = null;                                  // 이번에 넘겨받은 이름 (저장소를 못 쓰는 창에서도 쓴다)

  function keep(n) {
    given = n ? { n, t: Date.now() + 7 * DAY } : null;
    ls.set(LK, given && JSON.stringify(given));
    if (!n || !D.typed) return;
    // 앱 안의 「작성자 이름」이 비어 있거나 전에 여기서 채운 이름이면 지금 로그인한 이름으로 맞춘다 (직접 적은 이름은 그대로)
    const cur = text(ls.get(D.typed)), mine = LK + '|' + D.typed;
    if (!cur || cur === ls.get(mine)) { ls.set(D.typed, n); ls.set(mine, n); }
  }
  // 포털이 주소 끝(#tj=…)에 실어 준 이름 : 앱이 자기 주소(#plan 등)를 읽기 전에 받아 두고 지운다
  (function take() {
    const h = location.hash.slice(1).split('&'), i = h.findIndex((x) => x.indexOf('tj=') === 0);
    if (i < 0) return;
    const v = h.splice(i, 1)[0].slice(3), rest = h.join('&');
    try { history.replaceState(history.state, '', location.pathname + location.search + (rest ? '#' + rest : '')); } catch (_) {}
    try { keep(v === '-' ? '' : text(decodeURIComponent(escape(atob(v.replace(/-/g, '+').replace(/_/g, '/')))))); } catch (_) {}
  })();

  function name() {
    let n = '';
    try { n = text(window.tjMe && window.tjMe()); } catch (_) {}
    if (n) return n;
    const o = ls.obj(LK) || given;
    return o && o.t > Date.now() ? text(o.n) : D.typed ? text(ls.get(D.typed)) : '';
  }

  // 최근 20초 안에 누르거나 적은 것이 없으면 화면이 저절로 한 저장으로 본다
  let hand = 0;
  ['pointerdown', 'keydown', 'change', 'drop'].forEach((t) => window.addEventListener(t, () => { hand = Date.now(); }, { capture: true, passive: true }));

  const orig = window.fetch.bind(window);
  window.fetch = function (input, init) {
    let ask = '';
    try {
      const req = input instanceof Request, url = req ? input.url : String(input);
      const method = String((init && init.method) || (req && input.method) || 'GET').toUpperCase();
      if (method !== 'GET' && method !== 'HEAD' && url.indexOf(SB + '/rest/v1/') === 0) {
        const h = new Headers((init && init.headers) || (req ? input.headers : undefined)), n = name(), auto = Date.now() - hand > IDLE;
        if (n) h.set('x-tj-user', encodeURIComponent(n));
        h.set('x-tj-page', encodeURIComponent(APP));
        if (auto) h.set('x-tj-how', 'auto');
        init = Object.assign({}, init, { headers: h });
        if (!n && !auto && !/\/rpc\/(?!app_change_add)/.test(url)) ask = h.get('apikey');
      }
    } catch (_) {}
    const p = orig(input, init);
    if (ask) p.then((r) => { if (r.ok) askName(ask); }).catch(() => {});
    return p;
  };
  window.tjWho = { name, app: APP };

  // ---------- 이름 고르기 ----------
  let asked = false;
  async function askName(key) {
    const day = new Date().toDateString();
    if (asked || !document.body || ls.get('tj_who_later') === day) return;
    asked = true;
    let list = [];
    try { const r = await orig(SB + '/rest/v1/user_pin?select=name,dept&order=dept,name', { headers: { apikey: key, Authorization: 'Bearer ' + key } }); if (r.ok) list = await r.json(); } catch (_) {}
    if (!list.length) return;
    const box = document.createElement('div'); box.id = 'tj-who';
    box.setAttribute('role', 'region'); box.setAttribute('aria-label', '변경이력에 남길 이름');
    box.innerHTML = '<style>#tj-who{position:fixed;left:50%;bottom:12px;transform:translateX(-50%);z-index:2147483000;display:flex;flex-wrap:wrap;gap:8px;align-items:center;justify-content:center;width:max-content;max-width:94vw;box-sizing:border-box;'
      + "padding:10px 14px;background:#fff;color:#111;border:1px solid #94a3b8;border-radius:10px;box-shadow:0 6px 24px rgba(0,0,0,.28);font:14px/1.4 'Malgun Gothic',sans-serif}"
      + '#tj-who select,#tj-who button{font:inherit;min-height:40px;padding:6px 12px;border-radius:7px;border:1px solid #94a3b8;background:#fff;color:#111;cursor:pointer;width:auto;margin:0}#tj-who .ok{background:#1d4ed8;border-color:#1d4ed8;color:#fff;font-weight:700}@media print{#tj-who{display:none!important}}</style>'
      + '<span>저장됐습니다. 변경이력에 남길 이름을 골라 주세요.</span><select aria-label="이름"><option value="">이름 선택</option></select><button type="button" class="ok">확인</button><button type="button" class="no">오늘은 안 함</button>';
    const sel = box.querySelector('select'), G = {};
    list.forEach((u) => {
      const d = u.dept || '기타';
      if (!G[d]) { G[d] = document.createElement('optgroup'); G[d].label = d; sel.appendChild(G[d]); }
      const o = document.createElement('option'); o.value = o.textContent = u.name; G[d].appendChild(o);
    });
    box.querySelector('.ok').onclick = () => { if (!sel.value) { sel.focus(); return; } keep(sel.value); box.remove(); };
    box.querySelector('.no').onclick = () => { ls.set('tj_who_later', day); box.remove(); };
    document.body.appendChild(box);
  }
})();
