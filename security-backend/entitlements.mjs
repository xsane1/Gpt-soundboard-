// Staged entitlement API. Keep disabled until the Play-distributed client is tested.
export const LIVE_ENTITLEMENTS = false;
export const INTERNAL_REWARDS = true;
const rewardEnabled = () => LIVE_ENTITLEMENTS || INTERNAL_REWARDS;
const te = new TextEncoder();
const HOUR = 3600000;
const SESSION_TTL = 20 * 60000;
const ID = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/;
const SECRET = /^[A-Za-z0-9_-]{43}$/;
const SCOPE = "https://www.googleapis.com/auth/playintegrity";
let cached;
const json = (v, status = 200) => Response.json(v, {status, headers: {"Cache-Control": "no-store"}});
const b64url = b => btoa(String.fromCharCode(...new Uint8Array(b))).replace(/\+/g,"-").replace(/\//g,"_").replace(/=+$/,"");
const hash = async s => b64url(await crypto.subtle.digest("SHA-256",te.encode(s)));
function bytes(s) {
  s = s.replace(/-/g,"+").replace(/_/g,"/");
  return Uint8Array.from(atob(s.padEnd(Math.ceil(s.length / 4)*4,"=")),c=>c.charCodeAt(0));
}
function hex(b) { return [...b].map(x=>x.toString(16).padStart(2,"0")).join(""); }
function config(env) {
  const packageName = env.PACKAGE_NAME;
  if (packageName !== "com.soundboardx") throw Error("configuration");
  const pins = String(env.PLAY_APP_SIGNING_SHA256 || "").split(",").map(s=>s.replace(/:/g,"").trim().toLowerCase());
  if (!pins.length || pins.some(s=>!/^[a-f0-9]{64}$/.test(s))) throw Error("configuration");
  const unit = /^ca-app-pub-\d+\/(\d+)$/.exec(String(env.ADMOB_REWARDED_ID || ""));
  if (!unit) throw Error("configuration");
  return {packageName,pins,adUnit:unit[1]};
}
async function oauth(env) {
  const key = JSON.parse(env.GOOGLE_SERVICE_ACCOUNT_JSON);
  if (key.type !== "service_account" || key.project_id !== "soundboard-x" ||
      typeof key.client_email !== "string" || typeof key.private_key !== "string") throw Error("configuration");
  const now = Math.floor(Date.now()/1000);
  if (cached?.id === key.private_key_id && cached?.email === key.client_email && cached.until > now+90) return cached.token;
  const jwtHeader = b64url(te.encode(JSON.stringify({alg:"RS256",typ:"JWT",kid:key.private_key_id})));
  const jwtClaim = b64url(te.encode(JSON.stringify({iss:key.client_email,scope:SCOPE,aud:"https://oauth2.googleapis.com/token",iat:now,exp:now+3600})));
  const msg = jwtHeader+"."+jwtClaim;
  const pem = key.private_key.replace(/-----BEGIN PRIVATE KEY-----|-----END PRIVATE KEY-----|\s/g,"");
  const privateKey = await crypto.subtle.importKey("pkcs8",bytes(pem),{name:"RSASSA-PKCS1-v1_5",hash:"SHA-256"},false,["sign"]);
  const signature = await crypto.subtle.sign("RSASSA-PKCS1-v1_5",privateKey,te.encode(msg));
  const r = await fetch("https://oauth2.googleapis.com/token",{method:"POST",headers:{"Content-Type":"application/x-www-form-urlencoded"},body:new URLSearchParams({grant_type:"urn:ietf:params:oauth:grant-type:jwt-bearer",assertion:msg+"."+b64url(signature)}),signal:AbortSignal.timeout(10000)});
  if (!r.ok) throw Error("oauth");
  const result = await r.json();
  if (typeof result.access_token !== "string" || !Number.isFinite(result.expires_in) || result.expires_in < 60) throw Error("oauth");
  cached = {id:key.private_key_id,email:key.client_email,until:now+Math.min(result.expires_in,3600),token:result.access_token};
  return cached.token;
}
export function allowedVerdict(v,c,requestHash,now) {
  try {
    const d=v.requestDetails, a=v.appIntegrity;
    const ts=Number(d.timestampMillis);
    return d.requestPackageName===c.packageName && d.requestHash===requestHash &&
      (!c.versionCode || String(a.versionCode)===c.versionCode) &&
      Number.isSafeInteger(ts) && ts>=now-120000 && ts<=now+30000 &&
      a.packageName===c.packageName && a.appRecognitionVerdict==="PLAY_RECOGNIZED" &&
      Array.isArray(a.certificateSha256Digest) && a.certificateSha256Digest.length>0 &&
      a.certificateSha256Digest.every(s=>c.pins.includes(hex(bytes(s)))) &&
      v.accountDetails?.appLicensingVerdict==="LICENSED" &&
      v.deviceIntegrity?.deviceRecognitionVerdict?.includes("MEETS_DEVICE_INTEGRITY") === true;
  } catch { return false; }
}
async function verify(env,c,token,requestHash) {
  const access=await oauth(env);
  const r=await fetch("https://playintegrity.googleapis.com/v1/"+encodeURIComponent(c.packageName)+":decodeIntegrityToken",{method:"POST",headers:{"Authorization":"Bearer "+access,"Content-Type":"application/json"},body:JSON.stringify({integrityToken:token}),signal:AbortSignal.timeout(12000)});
  if (r.status===400) return false;
  if (!r.ok) throw Error("integrity");
  return allowedVerdict((await r.json()).tokenPayloadExternal,c,requestHash,Date.now());
}
async function body(request) {
  if (!request.headers.get("content-type")?.toLowerCase().startsWith("application/json") || !request.body) return null;
  const reader=request.body.getReader(), decoder=new TextDecoder("utf-8",{fatal:true});
  let n=0, s="";
  try {
    while (true) {
      const {done,value}=await reader.read(); if (done) break;
      n+=value.byteLength; if (n>32768) {await reader.cancel(); return null;}
      s+=decoder.decode(value,{stream:true});
    }
    return JSON.parse(s+decoder.decode());
  } catch { return null; }
}
async function access(env,install) {
  return env.DB.prepare("SELECT premium_until,extended FROM premium_access WHERE installation_id=?").bind(install).first();
}
function view(a,now) {
  const active=Number(a?.premium_until)>now;
  return {serverNow:now,remainingMs:active?Number(a.premium_until)-now:0,extended:active && a.extended===1,initialHours:2,extensionHours:4};
}
export async function entitlementApi(request,env,path) {
  if (!rewardEnabled()) return json({error:"staging"},503);
  if (request.method!=="POST") return json({error:"method"},405);
  const p=await body(request);
  if (!p || typeof p.installationSecret!=="string" || !SECRET.test(p.installationSecret)) return json({error:"request"},400);
  const install=await hash((LIVE_ENTITLEMENTS?"soundboardx-install-v1:":"soundboardx-internal-v10:")+p.installationSecret);
  if (path==="/v1/access") return json(view(await access(env,install),Date.now()));
  if (typeof p.sessionId!=="string" || !ID.test(p.sessionId)) return json({error:"request"},400);
  if (path==="/v1/status") {
    const s=await env.DB.prepare("SELECT transaction_id,expires_at FROM reward_sessions WHERE session_id=? AND installation_id=?").bind(p.sessionId,install).first();
    if (!s) return json({error:"session"},404);
    const a=await access(env,install), now=Date.now();
    return json({...view(a,now),state:s.transaction_id?"granted":s.expires_at<now?"expired":"pending"});
  }
  if (path!=="/v1/session") return json({error:"path"},404);
  if (!["unlock","extend"].includes(p.action) || typeof p.integrityToken!=="string" || !p.integrityToken || p.integrityToken.length>28000) return json({error:"request"},400);
  const c=config(env);
  if (!LIVE_ENTITLEMENTS) {
    c.versionCode="10";
    await env.DB.prepare("CREATE TABLE IF NOT EXISTS integrity_test_budget (revision TEXT PRIMARY KEY, used INTEGER NOT NULL)").run();
    await env.DB.prepare("INSERT INTO integrity_test_budget(revision,used) VALUES('reward-v10',0) ON CONFLICT(revision) DO NOTHING").run();
    const take=await env.DB.prepare("UPDATE integrity_test_budget SET used=used+1 WHERE revision='reward-v10' AND used<80").run();
    if (take.meta.changes!==1) return json({error:"test_limit"},429);
  }
  const requestHash=await hash("soundboardx:v1:session:"+p.installationSecret+":"+p.sessionId+":"+p.action);
  if (!await verify(env,c,p.integrityToken,requestHash)) return json({error:"integrity"},403);
  const a=await access(env,install), now=Date.now();
  if (p.action==="unlock" ? a?.premium_until>now : !(a?.premium_until>now && a.extended===0)) return json({error:"not_eligible",...view(a,now)},409);
  const snapshot=p.action==="extend"?a.premium_until:null;
  await env.DB.prepare("INSERT INTO reward_sessions(session_id,installation_id,action,created_at,expires_at,granted_until) VALUES(?,?,?,?,?,?) ON CONFLICT(session_id) DO NOTHING").bind(p.sessionId,install,p.action,now,now+SESSION_TTL,snapshot).run();
  const s=await env.DB.prepare("SELECT installation_id,action,expires_at,transaction_id FROM reward_sessions WHERE session_id=?").bind(p.sessionId).first();
  if (!s || s.installation_id!==install || s.action!==p.action || s.transaction_id || s.expires_at<=now) return json({error:"session"},409);
  return json({sessionId:p.sessionId,expiresAt:s.expires_at,...view(a,now)});
}
export const CLAIM_SQL = `UPDATE reward_sessions SET
  transaction_id=?1, rewarded_at=?2,
  granted_until=CASE WHEN action='unlock' THEN ?2+7200000
    ELSE MAX(?2,granted_until)+14400000 END
WHERE session_id=?3 AND transaction_id IS NULL
  AND ?4>=created_at-60000 AND ?4<=expires_at AND ?2<=expires_at+300000
  AND NOT EXISTS (SELECT 1 FROM reward_sessions x WHERE x.transaction_id=?1)
  AND ((action='unlock' AND NOT EXISTS
        (SELECT 1 FROM premium_access a WHERE a.installation_id=reward_sessions.installation_id AND a.premium_until>?2))
    OR (action='extend' AND EXISTS
        (SELECT 1 FROM premium_access a WHERE a.installation_id=reward_sessions.installation_id
         AND a.extended=0 AND a.premium_until=reward_sessions.granted_until)))`;
export const APPLY_SQL = `INSERT INTO premium_access(installation_id,premium_until,extended,updated_at)
SELECT installation_id,granted_until,CASE action WHEN 'extend' THEN 1 ELSE 0 END,rewarded_at
FROM reward_sessions WHERE session_id=?1 AND transaction_id=?2
ON CONFLICT(installation_id) DO UPDATE SET premium_until=excluded.premium_until,
 extended=excluded.extended,updated_at=excluded.updated_at
WHERE excluded.premium_until>premium_access.premium_until`;
export async function verifiedReward(data,env) {
  // Only called after successful Google ECDSA verification.
  if (!rewardEnabled()) return new Response("Signature verified - test only");
  const required=["ad_unit","reward_amount","reward_item","timestamp","transaction_id","custom_data"];
  if (required.some(k=>data.getAll(k).length!==1)) return new Response("Verified; no eligible session");
  const c=config(env), id=data.get("custom_data"), tx=data.get("transaction_id"), raw=data.get("timestamp");
  // AdMob callback unit is the numeric suffix, not the publisher-prefixed SDK ID.
  if (data.get("ad_unit")!==c.adUnit || data.get("reward_amount")!=="1" || data.get("reward_item")!=="Reward" ||
      !ID.test(id) || !/^[a-fA-F0-9]{1,128}$/.test(tx) || !/^\d{13}(?:\d{3})?$/.test(raw)) return new Response("Verified; no eligible session");
  const eventTime=Math.floor(Number(raw)/(raw.length===16?1000:1)), now=Date.now();
  if (!Number.isSafeInteger(eventTime) || eventTime>now+30000 || eventTime<now-SESSION_TTL-300000) return new Response("Verified; expired callback");
  // Only a matching, previously authenticated session can be credited. Both writes are atomic.
  await env.DB.batch([env.DB.prepare(CLAIM_SQL).bind(tx,now,id,eventTime),env.DB.prepare(APPLY_SQL).bind(id,tx)]);
  return new Response("OK");
}

// One bounded, read-only credential probe per diagnostic revision. No real token,
// credentials or upstream error details are returned. Never grants premium.
export async function integrityReadiness(request,env) {
  if (request.method !== "GET") return json({error:"method"},405);
  if (LIVE_ENTITLEMENTS) return json({error:"not_found"},404);
  const revision="oauth-probe-v1";
  await env.DB.prepare("CREATE TABLE IF NOT EXISTS security_diagnostics (revision TEXT PRIMARY KEY, state TEXT NOT NULL)").run();
  const previous=await env.DB.prepare("SELECT state FROM security_diagnostics WHERE revision=?").bind(revision).first();
  if (previous) return json({check:revision,state:previous.state,premiumGrants:false});
  const claim=await env.DB.prepare("INSERT INTO security_diagnostics(revision,state) VALUES(?,?) ON CONFLICT(revision) DO NOTHING").bind(revision,"running").run();
  if (claim.meta.changes!==1) return json({check:revision,state:"running",premiumGrants:false});
  let state="configuration_failed";
  try {
    const c=config(env);
    // Validate schema using SELECT statements without touching entitlement data.
    await env.DB.batch([
      env.DB.prepare("SELECT session_id,installation_id,action,created_at,expires_at,transaction_id,rewarded_at,granted_until FROM reward_sessions LIMIT 0"),
      env.DB.prepare("SELECT installation_id,premium_until,extended,updated_at FROM premium_access LIMIT 0")
    ]);
    state="oauth_failed";
    const accessToken=await oauth(env);
    state="api_unavailable";
    const r=await fetch("https://playintegrity.googleapis.com/v1/"+encodeURIComponent(c.packageName)+":decodeIntegrityToken",{
      method:"POST",headers:{"Authorization":"Bearer "+accessToken,"Content-Type":"application/json"},
      body:JSON.stringify({integrityToken:"invalid-diagnostic-token"}),signal:AbortSignal.timeout(12000)
    });
    // A rejection of a deliberately invalid token is not a real app verdict.
    if (r.status===400) state="oauth_ok_invalid_token_rejected";
    else if (r.status===401 || r.status===403) state="api_permission_denied";
    else if (r.status===429) state="api_quota_limited";
    else if (r.ok) state="unexpected_invalid_token_response";
  } catch (_) {}
  await env.DB.prepare("UPDATE security_diagnostics SET state=? WHERE revision=?").bind(state,revision).run();
  return json({check:revision,state,premiumGrants:false});
}

// Internal test only: no reward session or entitlement is created.
// Fixed total cap limits Google API use even if this endpoint is abused.
export async function integrityAppTest(request,env) {
  if (LIVE_ENTITLEMENTS) return json({error:"not_found"},404);
  if (request.method!=="POST") return json({error:"method"},405);
  const p=await body(request);
  if (!p || typeof p.installationSecret!=="string" || !SECRET.test(p.installationSecret) ||
      typeof p.sessionId!=="string" || !ID.test(p.sessionId) ||
      typeof p.integrityToken!=="string" || !p.integrityToken || p.integrityToken.length>28000) return json({error:"request"},400);
  await env.DB.prepare("CREATE TABLE IF NOT EXISTS integrity_test_budget (revision TEXT PRIMARY KEY, used INTEGER NOT NULL)").run();
  await env.DB.prepare("INSERT INTO integrity_test_budget(revision,used) VALUES('internal-v9',0) ON CONFLICT(revision) DO NOTHING").run();
  const take=await env.DB.prepare("UPDATE integrity_test_budget SET used=used+1 WHERE revision='internal-v9' AND used<40").run();
  if (take.meta.changes!==1) return json({error:"test_limit"},429);
  try {
    const c=config(env);
    const requestHash=await hash("soundboardx:v1:session:"+p.installationSecret+":"+p.sessionId+":unlock");
    const passed=await verify(env,c,p.integrityToken,requestHash);
    return json({passed,premiumGrants:false});
  } catch { return json({error:"verification_unavailable"},503); }
}
