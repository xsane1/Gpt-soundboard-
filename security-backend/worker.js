import { LIVE_ENTITLEMENTS, entitlementApi, verifiedReward, integrityReadiness, integrityAppTest } from './entitlements.mjs';
// Google-signed callback verifier.
const KEY_URL = "https://www.gstatic.com/admob/reward/verifier-keys.json";
const encoder = new TextEncoder();

function decode64(s) {
  s = s.replace(/-/g, "+").replace(/_/g, "/");
  if (!/^[A-Za-z0-9+/]+={0,2}$/.test(s)) throw Error("base64");
  return Uint8Array.from(atob(s.padEnd(Math.ceil(s.length / 4) * 4, "=")), c => c.charCodeAt(0));
}

function derToRaw(d) {
  if (d.length < 8 || d.length > 72 || d[0] !== 48 || d[1] !== d.length - 2) throw Error("DER");
  let p = 2;
  const out = new Uint8Array(64);
  for (let i = 0; i < 2; i++) {
    if (d[p++] !== 2) throw Error("DER");
    const n = d[p++];
    if (!n || n > 33 || p + n > d.length) throw Error("DER");
    let v = d.slice(p, p + n);
    p += n;
    if (v[0] & 128) throw Error("DER");
    if (v.length > 1 && v[0] === 0) {
      if (!(v[1] & 128)) throw Error("DER");
      v = v.slice(1);
    }
    if (v.length > 32) throw Error("DER");
    out.set(v, i * 32 + 32 - v.length);
  }
  if (p !== d.length) throw Error("DER");
  return out;
}

function reply(message, status = 200) {
  return new Response(message, {status, headers: {"Cache-Control": "no-store", "Content-Type": "text/plain; charset=utf-8"}});
}

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    try {
      if (url.pathname === '/v1/internal-integrity-test') return await integrityAppTest(request,env);
      if (url.pathname === '/health/integrity') return await integrityReadiness(request,env);
      if (url.pathname === '/v1/session' || url.pathname === '/v1/status' || url.pathname === '/v1/access') return await entitlementApi(request,env,url.pathname);
      if (request.method !== 'GET') return reply('Method not allowed',405);
      if (url.pathname === "/") {
        await env.DB.prepare("SELECT 1").first();
        return Response.json({status: "online", database: "connected", mode: LIVE_ENTITLEMENTS ? "entitlement-live" : "signature-test", entitlementBackend: "staged"}, {headers: {"Cache-Control": "no-store"}});
      }
      if (url.pathname !== "/admob/ssv") return reply("Not found", 404);
      if (url.search.length > 8192) return reply("Invalid callback", 400);
      const m = url.search.slice(1).match(/^(.+)&signature=([A-Za-z0-9_=%+/-]+)&key_id=([0-9]+)$/);
      if (!m) return reply("Invalid callback", 400);
      const data = new URLSearchParams(m[1]);
      if (data.has("signature") || data.has("key_id")) return reply("Invalid callback", 400);
      let signature;
      try {
        signature = derToRaw(decode64(decodeURIComponent(m[2])));
      } catch {
        return reply("Invalid signature", 403);
      }
      const keys = await fetch(KEY_URL, {cf: {cacheEverything: true, cacheTtl: 300}});
      if (!keys.ok) throw Error("Keys unavailable");
      const list = (await keys.json()).keys;
      if (!Array.isArray(list)) throw Error("Keys unavailable");
      const selected = list.find(k => String(k.keyId) === m[3]);
      if (!selected) return reply("Unknown key", 503);
      const key = await crypto.subtle.importKey("spki", decode64(selected.base64), {name: "ECDSA", namedCurve: "P-256"}, false, ["verify"]);
      const valid = await crypto.subtle.verify({name: "ECDSA", hash: "SHA-256"}, key, signature, encoder.encode(m[1]));
      return valid ? await verifiedReward(data,env) : reply("Invalid signature",403);
    } catch {
      return reply("Verification unavailable", 503);
    }
  }
};
