// 지운 기록 조회·되살리기, 매월 보관본 저장            (2026-12-29)
//  POST {act:'list', pin, from, to, user, page, limit}  → 관리자 PIN 확인 뒤 지운 기록 목록
//  POST {act:'restore', pin, tx:[...]}                   → 지운 기록 되살리기 (함께 지운 것끼리 한꺼번에)
//  POST {act:'status'}                                    → 달마다 보관본 건수·크기 (내용 없음)
//  POST {act:'archive', ticket}                           → 예약 작업(keep.archive_tick) 전용
//      표 내용을 받아 gzip 으로 비공개 보관함 monthly-archive 에 올리고, 다시 내려받아 풀어 본 내용이 같아야 '완료'로 적는다
//  PIN 은 user_pin.pin_hash(SHA-256)와 대조하고 ADMINS 이름만 허용 (audit-log 와 같은 기준, 10분에 20번 틀리면 잠시 막음)
//  브라우저·예약 작업에서 키 없이 부르므로 verify_jwt=false. DB 쪽 창구는 public.keep_api (service_role 전용)
const SB_URL = Deno.env.get("SUPABASE_URL")!;
const SB_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const ADMINS = (Deno.env.get("AUDIT_ADMINS") || "김상기,강병주").split(",").map((s) => s.trim()).filter(Boolean);
const BUCKET = "monthly-archive";
const MAX_BODY = 40000;
const AUTH = { apikey: SB_KEY, Authorization: `Bearer ${SB_KEY}` };

const CORS = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Access-Control-Allow-Headers": "authorization, apikey, content-type",
};
const J = (o: unknown, status = 200) => new Response(JSON.stringify(o), { status, headers: { "Content-Type": "application/json", ...CORS } });
const text = (v: unknown, n: number) => (v == null || String(v).trim() === "" ? null : String(v).trim().slice(0, n));
const day = (v: unknown) => (/^\d{4}-\d{2}-\d{2}$/.test(String(v || "")) ? String(v) : null);

async function sha(b: Uint8Array) {
  const h = await crypto.subtle.digest("SHA-256", b);
  return Array.from(new Uint8Array(h)).map((x) => x.toString(16).padStart(2, "0")).join("");
}

function clientIp(req: Request) {
  const xf = req.headers.get("x-forwarded-for") || "";
  return (xf.split(",")[0] || req.headers.get("cf-connecting-ip") || req.headers.get("x-real-ip") || "").trim() || null;
}

async function db(act: string, p: Record<string, unknown>) {
  const r = await fetch(`${SB_URL}/rest/v1/rpc/keep_api`, { method: "POST", headers: { ...AUTH, "Content-Type": "application/json" }, body: JSON.stringify({ act, p }) });
  if (!r.ok) throw new Error(`${act} ${r.status} ${(await r.text()).slice(0, 200)}`);
  return await r.json();
}

async function through(b: Uint8Array, t: CompressionStream | DecompressionStream) {
  return new Uint8Array(await new Response(new Blob([b]).stream().pipeThrough(t)).arrayBuffer());
}

// 조각 하나 : 받기 → 압축 → 올리기 → 다시 내려받아 같은지 확인 → 완료 표시
async function saveOne(it: { id: number; path: string }, ticket: string) {
  const d = await db("dump", { ticket, id: it.id });
  if (!d.ok) throw new Error(d.error);
  const raw = new TextEncoder().encode(d.text);
  if (await sha(raw) !== d.sha256) throw new Error("받은 내용이 DB 와 다름");
  const gz = await through(raw, new CompressionStream("gzip"));
  const up = await fetch(`${SB_URL}/storage/v1/object/${BUCKET}/${it.path}`, { method: "POST", headers: { ...AUTH, "Content-Type": "application/gzip", "cache-control": "max-age=0", "x-upsert": "true" }, body: gz });
  if (!up.ok) throw new Error(`올리기 ${up.status} ${(await up.text()).slice(0, 150)}`);
  await up.body?.cancel();
  const back = await fetch(`${SB_URL}/storage/v1/object/authenticated/${BUCKET}/${it.path}?t=${Date.now()}`, { headers: AUTH });
  if (!back.ok) throw new Error(`다시 읽기 ${back.status} ${(await back.text()).slice(0, 150)}`);
  const again = await through(new Uint8Array(await back.arrayBuffer()), new DecompressionStream("gzip"));
  if (await sha(again) !== d.sha256) throw new Error("저장한 파일이 원본과 다름");
  await db("saved", { ticket, id: it.id, rows: d.rows, bytes: raw.length, gz: gz.length, sha256: d.sha256 });
}

async function archive(ticket: string) {
  const n = await db("next", { ticket });
  if (!n.ok) return n;
  const q = [...n.items];
  let saved = 0, failed = 0;
  await Promise.all(Array.from({ length: 4 }, async () => {
    for (let it = q.shift(); it; it = q.shift()) {
      try { await saveOne(it, ticket); saved++; } catch (e) {
        failed++;
        await db("failed", { ticket, id: it.id, err: String((e as Error).message || e) }).catch(() => {});
      }
    }
  }));
  return { ok: true, saved, failed };
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: CORS });
  if (req.method !== "POST") return J({ ok: false, error: "POST only" }, 405);
  try {
    const raw = await req.text();
    if (raw.length > MAX_BODY) return J({ ok: false, error: "too large" }, 413);
    const b = JSON.parse(raw || "{}");
    let r: any;
    if (b.act === "status") r = await db("status", {});
    else if (b.act === "archive") r = await archive(String(b.ticket || ""));
    else if (b.act === "list" || b.act === "restore") {
      const pin = String(b.pin || "");
      const who = { hash: /^\d{3,8}$/.test(pin) ? await sha(new TextEncoder().encode(pin)) : "-", admins: ADMINS, ip: clientIp(req) };
      if (b.act === "list") r = await db("list", { ...who, from: day(b.from), to: day(b.to), user: text(b.user, 50), page: text(b.page, 80), limit: Math.min(Math.max(+b.limit || 300, 1), 1000) });
      else {
        const tx = (Array.isArray(b.tx) ? b.tx : []).map(String).filter((x: string) => /^\d{1,20}$/.test(x));
        if (!tx.length || tx.length > 1000) return J({ ok: false, error: "되살릴 기록을 고르지 않았습니다" }, 400);
        r = await db("restore", { ...who, tx });
      }
    } else return J({ ok: false, error: "act" }, 400);
    return J(r, r.ok ? 200 : r.code || 400);
  } catch (e) {
    return J({ ok: false, error: String((e as Error).message || e).slice(0, 300) }, 500);
  }
});
