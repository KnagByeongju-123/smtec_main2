// tg-relay — 텔레그램 알림 중계 · v2 (2026-12-28)
//
//  화면(공개 저장소)에 봇 토큰을 두지 않으려고, 화면은 내용만 보내고 이 함수가 대신 텔레그램으로 보낸다.
//
//  POST …/functions/v1/tg-relay/sendMessage?p=화면이름   { chat_id, text, parse_mode? }
//  POST …/functions/v1/tg-relay/sendPhoto?p=화면이름     { chat_id, photo(사진 주소), caption? } 또는 multipart(photo 파일)
//  GET  …/functions/v1/tg-relay/status                  토큰·수신자 점검 (알림은 나가지 않는다)
//
//  · 봇 토큰은 비밀값 TELEGRAM_BOT_TOKEN 에만 둔다 (Supabase → Edge Functions → Secrets). 화면·저장소·DB·대화에 적지 않는다.
//  · 받는 사람은 서버에 등록된 chat_id 만 된다 (common_code 의 텔레그램 그룹들, car_settings 의 car_tg).
//  · 우리 화면 주소에서 온 요청만 받는다 (비밀값 TG_ALLOWED_ORIGINS 로 바꿀 수 있다, 쉼표 구분).
//  · sendMessage·sendPhoto 말고 다른 봇 기능(getUpdates·setWebhook 등)은 쓸 수 없다.
//  · 발송 기록은 함수 로그에 남는다: 화면이름, 받는 사람 끝 3자리, 성공 여부 (내용·토큰은 남기지 않는다).

const API = "https://api.telegram.org";
const DB = (Deno.env.get("SUPABASE_URL") || "") + "/rest/v1/";
const KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") || "";
const ORIGINS = (Deno.env.get("TG_ALLOWED_ORIGINS") || "https://knagbyeongju-123.github.io")
  .split(",").map((s) => s.trim()).filter(Boolean);
const FIELDS: Record<string, string[]> = {
  sendMessage: ["chat_id", "text", "parse_mode"],
  sendPhoto: ["chat_id", "photo", "caption", "parse_mode"],
};
const MAX_BODY = 12 * 1024 * 1024;
const PER_MIN = 60; // 한 사람에게 1분에 보낼 수 있는 최대 건수
const JSONH = { "Content-Type": "application/json" };

async function db(path: string) {
  const r = await fetch(DB + path, {
    headers: { apikey: KEY, Authorization: `Bearer ${KEY}` },
    signal: AbortSignal.timeout(5000),
  });
  if (!r.ok) throw new Error("db " + r.status);
  return await r.json();
}

// ── 봇 토큰 ─────────────────────────────────────────────
async function botToken(): Promise<{ token: string; from: string }> {
  const s = (Deno.env.get("TELEGRAM_BOT_TOKEN") || "").trim();
  if (s) return { token: s, from: "secret" };
  // [임시] 새 토큰을 비밀값에 넣기 전까지 알림이 끊기지 않게, 예전 화면들이 읽던 서버 등록값을 여기서만 읽어 쓴다.
  //        새 토큰 저장을 확인하면 이 부분과 그 행(common_code 'telegram' 0번)을 함께 지운다.
  try {
    const rows = await db("common_code?select=code_value&code_group=eq.telegram&sort_order=eq.0&limit=1");
    const enc = atob(String(rows?.[0]?.code_value ?? "").trim()), k = "smtec";
    let t = "";
    for (let i = 0; i < enc.length; i++) t += String.fromCharCode(enc.charCodeAt(i) ^ k.charCodeAt(i % k.length));
    if (/^\d{6,12}:[A-Za-z0-9_-]{30,}$/.test(t)) return { token: t, from: "old" };
  } catch (_) { /* 없으면 아래 */ }
  return { token: "", from: "none" };
}

// fetch 오류 글에는 주소(토큰 포함)가 들어갈 수 있으므로 그대로 돌려주거나 기록하지 않는다
async function tg(token: string, method: string, body: BodyInit, headers: HeadersInit = {}, ms = 10000) {
  try {
    const r = await fetch(`${API}/bot${token}/${method}`, { method: "POST", headers, body, signal: AbortSignal.timeout(ms) });
    return { status: r.status, data: await r.json() };
  } catch (_) {
    return { status: 502, data: { ok: false, description: "텔레그램 서버에 연결하지 못했습니다" } };
  }
}

// ── 등록된 수신자 ───────────────────────────────────────
//  저장 모양이 화면마다 다르다: 숫자만 / '부서:이름:번호' / [{chat_id}|{chatId}] / {tg_…_ids:[…]}
function idsOf(v: unknown): string[] {
  const out: string[] = [], s = String(v ?? "").trim();
  const add = (x: unknown) => { const t = String(x ?? "").trim(); if (/^-?\d{5,16}$/.test(t)) out.push(t); };
  let j: unknown = null;
  try { j = JSON.parse(s); } catch (_) { /* JSON 아님 */ }
  if (j && typeof j === "object") {
    const walk = (o: unknown, key: string) => {
      if (Array.isArray(o)) o.forEach((x) => walk(x, key));
      else if (o && typeof o === "object") Object.entries(o).forEach(([k, x]) => walk(x, k));
      else if (/^chat_?id$/i.test(key) || /^tg_\w*ids$/i.test(key)) add(o);
    };
    walk(j, "");
  } else add(s.split(":").pop());
  return out;
}
async function loadIds(): Promise<Set<string>> {
  const [cc, car] = await Promise.all([
    db("common_code?select=code_group,sort_order,code_value&or=(code_group.ilike.*telegram*,code_group.ilike.*tg*,code_group.ilike.*noti_settings)"),
    db("car_settings?select=code_value&code_group=eq.car_tg"),
  ]);
  const ids = new Set<string>();
  for (const r of cc) {
    if (r.code_group === "telegram" && r.sort_order === 0) continue; // 토큰 자리
    if (/telegram|(^|_)tg(_|$)|noti_settings$/i.test(r.code_group)) idsOf(r.code_value).forEach((x) => ids.add(x));
  }
  for (const r of car) idsOf(r.code_value).forEach((x) => ids.add(x));
  return ids;
}
let reg = { at: 0, ids: new Set<string>() };
async function registered(chat: string) {
  const age = Date.now() - reg.at;
  if (age < 60_000 && reg.ids.has(chat)) return true;
  // 방금 등록한 사람일 수 있으므로 다시 읽는다 (2초에 한 번까지)
  if (age > 2_000) {
    try { reg = { at: Date.now(), ids: await loadIds() }; }
    catch (e) { if (!reg.ids.has(chat)) throw e; }
  }
  return reg.ids.has(chat);
}

const hits = new Map<string, number[]>();
function tooMany(chat: string) {
  const now = Date.now(), a = (hits.get(chat) || []).filter((t) => now - t < 60_000);
  a.push(now);
  hits.set(chat, a);
  return a.length > PER_MIN;
}

// ── 점검 (알림 없이 토큰과 수신자 확인) ─────────────────
let st: { at: number; body: Record<string, unknown> } = { at: 0, body: {} };
async function status() {
  if (Date.now() - st.at < 15_000) return st.body;
  const { token, from } = await botToken();
  const body: Record<string, unknown> = { ok: false, token: from, valid: false };
  if (token) {
    const me = await tg(token, "getMe", "{}", JSONH);
    body.valid = !!me.data.ok;
    if (me.data.ok) {
      console.log(JSON.stringify({ m: "status", bot: "@" + me.data.result?.username, from }));
      const ids = [...await loadIds()];
      const r = await Promise.all(ids.map((id) => tg(token, "getChat", JSON.stringify({ chat_id: id }), JSONH)));
      body.recipients = ids.length;
      body.reachable = r.filter((x) => x.data.ok).length;
      body.ok = true;
    }
  }
  st = { at: Date.now(), body };
  return body;
}

Deno.serve(async (req) => {
  const url = new URL(req.url);
  const method = url.pathname.split("/").filter(Boolean).pop() || "";
  const page = (url.searchParams.get("p") || "?").replace(/[^\w-]/g, "").slice(0, 30);
  const origin = req.headers.get("origin") || "";
  const h = {
    "Access-Control-Allow-Origin": ORIGINS.includes(origin) ? origin : ORIGINS[0],
    "Access-Control-Allow-Methods": "POST, GET, OPTIONS",
    "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-client-info",
    "Vary": "Origin",
  };
  const out = (status: number, body: unknown) => Response.json(body, { status, headers: h });
  let to = "";
  const no = (status: number, description: string) => {
    console.log(JSON.stringify({ m: method.slice(0, 20), p: page, to, ok: false, why: description }));
    return out(status, { ok: false, description });
  };

  if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: h });
  if (req.method === "GET" && method === "status") {
    try { return out(200, await status()); } catch (_) { return no(503, "점검 실패"); }
  }
  if (req.method !== "POST" || !Object.hasOwn(FIELDS, method)) return no(405, "허용되지 않은 요청입니다");
  if (!ORIGINS.includes(origin)) return no(403, "허용되지 않은 주소에서 온 요청입니다");
  if (Number(req.headers.get("content-length") || 0) > MAX_BODY) return no(413, "파일이 너무 큽니다");

  // 필요한 항목만 골라 넘긴다
  let body: BodyInit, headers: HeadersInit = {}, chat = "";
  try {
    if ((req.headers.get("content-type") || "").includes("multipart/form-data")) {
      const src = await req.formData(), fd = new FormData();
      for (const f of FIELDS[method]) { const v = src.get(f); if (v !== null) fd.append(f, v); }
      chat = String(fd.get("chat_id") ?? "").trim();
      body = fd;
    } else {
      const src = await req.json(), o: Record<string, unknown> = {};
      for (const f of FIELDS[method]) if (src?.[f] !== undefined) o[f] = src[f];
      chat = String(o.chat_id ?? "").trim();
      body = JSON.stringify(o);
      headers = JSONH;
    }
  } catch (_) {
    return no(400, "보낸 내용을 읽지 못했습니다");
  }
  if (!/^-?\d{5,16}$/.test(chat)) return no(400, "Chat ID 가 올바르지 않습니다");
  to = "…" + chat.slice(-3);

  try {
    if (!await registered(chat)) return no(403, "서버에 등록되지 않은 수신자입니다. 설정을 서버에 저장한 뒤 다시 보내세요");
  } catch (_) {
    return no(503, "수신자 목록을 확인하지 못했습니다");
  }
  if (tooMany(chat)) return no(429, "짧은 시간에 너무 많이 보냈습니다. 1분 뒤 다시 보내세요");

  const { token } = await botToken();
  if (!token) return no(500, "서버에 봇 토큰이 없습니다");
  const r = await tg(token, method, body, headers, method === "sendPhoto" ? 25000 : 10000);
  if (!r.data.ok) {
    return no(r.status, r.status === 401 || r.status === 404 ? "봇 토큰이 맞지 않습니다 (서버 비밀값 확인)" : String(r.data.description || "발송 실패"));
  }
  console.log(JSON.stringify({ m: method, p: page, to, ok: true }));
  return out(200, { ok: true });
});
