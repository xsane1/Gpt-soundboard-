// Subscription verifier only. This worker is independent of rewarded ads.
// Deploy separately, with no logging of purchase tokens or credentials.
const PACKAGE = 'com.soundboardx';
const PRODUCT = 'soundboardx_premium';
const PLANS = new Set(['monthly', 'yearly']);
const MAX_LEASE = 6 * 60 * 60 * 1000;
const SCOPE = 'https://www.googleapis.com/auth/androidpublisher';
const ROOT = 'https://androidpublisher.googleapis.com/androidpublisher/v3/applications/' + PACKAGE;
const te = new TextEncoder();
const json = (value, status = 200) => Response.json(value, {
  status, headers: {'Cache-Control': 'no-store', 'X-Content-Type-Options': 'nosniff'}
});
const b64 = bytes => btoa(String.fromCharCode(...new Uint8Array(bytes))).replace(/\+/g,'-').replace(/\//g,'_').replace(/=+$/,'');
let cachedAccess;
async function accessToken(env) {
  const key = JSON.parse(env.PLAY_BILLING_SERVICE_ACCOUNT_JSON || '{}');
  if (key.type !== 'service_account' || !key.client_email || !key.private_key || !key.private_key_id) throw new Error('configuration');
  const now = Math.floor(Date.now()/1000);
  if (cachedAccess?.id === key.private_key_id && cachedAccess.until > now + 90) return cachedAccess.token;
  const b64body = value => b64(te.encode(JSON.stringify(value)));
  const message = b64body({alg:'RS256',typ:'JWT',kid:key.private_key_id}) + '.' +
    b64body({iss:key.client_email,scope:SCOPE,aud:'https://oauth2.googleapis.com/token',iat:now,exp:now+3600});
  const pem = key.private_key.replace(/-----BEGIN PRIVATE KEY-----|-----END PRIVATE KEY-----|\s/g,'');
  const pkcs8 = Uint8Array.from(atob(pem), c => c.charCodeAt(0));
  const signingKey = await crypto.subtle.importKey('pkcs8',pkcs8,{name:'RSASSA-PKCS1-v1_5',hash:'SHA-256'},false,['sign']);
  const signature = await crypto.subtle.sign('RSASSA-PKCS1-v1_5',signingKey,te.encode(message));
  const response = await fetch('https://oauth2.googleapis.com/token',{
    method:'POST', headers:{'Content-Type':'application/x-www-form-urlencoded'},
    body:new URLSearchParams({grant_type:'urn:ietf:params:oauth:grant-type:jwt-bearer',assertion:message+'.'+b64(signature)}),
    signal:AbortSignal.timeout(6000)
  });
  if (!response.ok) throw new Error('authentication');
  const value = await response.json();
  if (typeof value.access_token !== 'string' || !Number.isFinite(value.expires_in)) throw new Error('authentication');
  cachedAccess = {id:key.private_key_id, token:value.access_token, until:now+Math.min(3600,value.expires_in)};
  return cachedAccess.token;
}

export function entitlement(purchase, now, allowTests = false) {
  // Cancelled but not yet expired subscriptions retain their paid access.
  // Grace-period access remains valid. Pending, on hold, paused, revoked,
  // expired, or a different product/base plan must not grant premium.
  const allowed = new Set(['SUBSCRIPTION_STATE_ACTIVE','SUBSCRIPTION_STATE_IN_GRACE_PERIOD','SUBSCRIPTION_STATE_CANCELED']);
  if (!purchase || !allowed.has(purchase.subscriptionState) || (purchase.testPurchase && !allowTests)) {
    return {active:false,remainingMs:0};
  }
  let expiry = 0;
  let selected = null;
  for (const line of purchase.lineItems || []) {
    if (line.productId !== PRODUCT || !PLANS.has(line.offerDetails?.basePlanId) || !line.autoRenewingPlan) continue;
    const time = Date.parse(line.expiryTime);
    if (Number.isFinite(time) && time > expiry) {
      expiry = time;
      selected = line;
    }
  }
  const remainingMs = Math.max(0, Math.min(MAX_LEASE, expiry-now));
  if (!remainingMs) return {active:false,remainingMs:0};
  // Do not recognize new purchases until backend acknowledges them.
  const acknowledgement = purchase.acknowledgementState;
  if (!['ACKNOWLEDGEMENT_STATE_PENDING','ACKNOWLEDGEMENT_STATE_ACKNOWLEDGED'].includes(acknowledgement)) {
    return {active:false,remainingMs:0};
  }
  // Expose the verified membership details separately from the short lease.
  // The lease caps offline access, not the displayed monthly/yearly billing date.
  return {active:true,remainingMs,basePlanId:selected.offerDetails.basePlanId,
    expiresAt:expiry,autoRenew:purchase.subscriptionState!=='SUBSCRIPTION_STATE_CANCELED' &&
      selected.autoRenewingPlan.autoRenewEnabled===true,
    state:purchase.subscriptionState};
}

async function readToken(request) {
  if (!request.headers.get('content-type')?.startsWith('application/json') || !request.body) return null;
  const reader = request.body.getReader();
  const decoder = new TextDecoder('utf-8',{fatal:true});
  let length = 0, text = '';
  try {
    while (true) {
      const {done,value} = await reader.read();
      if (done) break;
      length += value.byteLength;
      if (length > 8192) { await reader.cancel(); return null; }
      text += decoder.decode(value,{stream:true});
    }
    const token = JSON.parse(text+decoder.decode()).purchaseToken;
    return typeof token === 'string' && /^[\x21-\x7e]{1,4096}$/.test(token) ? token : null;
  } catch { return null; }
}

async function googleGet(path, auth) {
  return fetch(ROOT + path,{headers:{Authorization:'Bearer '+auth},signal:AbortSignal.timeout(6000)});
}
export default {
  async fetch(request, env) {
    const path = new URL(request.url).pathname;
    if (env.SUBSCRIPTIONS_ENABLED !== 'true') return json({error:'not_configured'},503);
    try {
      if (path === '/health' && request.method === 'GET') {
        // Authenticate and check the product exists before letting a user pay.
        const auth = await accessToken(env);
        const response = await googleGet('/subscriptions/'+PRODUCT,auth);
        if (!response.ok) return json({ready:false},503);
        const product = await response.json();
        const activePlans = new Set((product.basePlans || []).filter(p=>p.state==='ACTIVE' && p.autoRenewingBasePlanType).map(p=>p.basePlanId));
        return json({ready:product.productId===PRODUCT && [...PLANS].every(p=>activePlans.has(p))});
      }
      if (path !== '/v1/subscriptions/verify' || request.method !== 'POST') return json({error:'not_found'},404);
      const token = await readToken(request);
      if (!token) return json({error:'invalid_request'},400);
      const auth = await accessToken(env);
      const encoded = encodeURIComponent(token);
      const response = await googleGet('/purchases/subscriptionsv2/tokens/'+encoded,auth);
      if (response.status === 400 || response.status === 404 || response.status === 410) return json({active:false,remainingMs:0});
      if (!response.ok) return json({error:'temporarily_unavailable'},503);
      const purchase = await response.json();
      const grant = entitlement(purchase,Date.now(),env.ALLOW_LICENSE_TESTS==='true');
      if (!grant.active) return json(grant);
      if (purchase.acknowledgementState==='ACKNOWLEDGEMENT_STATE_PENDING') {
        const ack = await fetch(ROOT+'/purchases/subscriptions/'+PRODUCT+'/tokens/'+encoded+':acknowledge',{
          method:'POST',headers:{Authorization:'Bearer '+auth,'Content-Type':'application/json'},
          body:'{}',signal:AbortSignal.timeout(6000)
        });
        if (!ack.ok) {
          // A duplicate racing request may have acknowledged the same purchase.
          const retry = await googleGet('/purchases/subscriptionsv2/tokens/'+encoded,auth);
          if (!retry.ok) return json({error:'temporarily_unavailable'},503);
          const updated = await retry.json();
          if (updated.acknowledgementState!=='ACKNOWLEDGEMENT_STATE_ACKNOWLEDGED') return json({error:'temporarily_unavailable'},503);
          return json(entitlement(updated,Date.now(),env.ALLOW_LICENSE_TESTS==='true'));
        }
      }
      return json(entitlement(purchase,Date.now(),env.ALLOW_LICENSE_TESTS==='true'));
    } catch {
      return json({error:'temporarily_unavailable'},503);
    }
  }
};
