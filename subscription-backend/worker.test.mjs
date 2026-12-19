import test from 'node:test';
import assert from 'node:assert/strict';
import { entitlement } from './worker.mjs';
const now = Date.UTC(2026,11,19);
const make = (state='SUBSCRIPTION_STATE_ACTIVE', basePlanId='monthly', expiry=now+86400000) => ({
  subscriptionState:state, acknowledgementState:'ACKNOWLEDGEMENT_STATE_ACKNOWLEDGED',
  lineItems:[{productId:'soundboardx_premium',offerDetails:{basePlanId},autoRenewingPlan:{autoRenewEnabled:true},expiryTime:new Date(expiry).toISOString()}]
});
test('monthly and yearly entitlement capped to six hours',()=> {
  for (const p of ['monthly','yearly']) assert.deepEqual(entitlement(make(undefined,p),now),{active:true,remainingMs:21600000,basePlanId:p,expiresAt:now+86400000,autoRenew:true,state:'SUBSCRIPTION_STATE_ACTIVE'});
});
test('cancelled stays active until expiration and grace remains active',()=> {
  for (const s of ['SUBSCRIPTION_STATE_CANCELED','SUBSCRIPTION_STATE_IN_GRACE_PERIOD']) assert.equal(entitlement(make(s),now).active,true);
});
test('pending, expired, paused and on hold denied',()=> {
  for (const s of ['SUBSCRIPTION_STATE_PENDING','SUBSCRIPTION_STATE_EXPIRED','SUBSCRIPTION_STATE_PAUSED','SUBSCRIPTION_STATE_ON_HOLD','SUBSCRIPTION_STATE_PENDING_PURCHASE_CANCELED']) assert.equal(entitlement(make(s),now).active,false);
});
test('wrong plan, expired date, wrong product, prepaid plan, invalid acknowledgement denied',()=> {
  assert.equal(entitlement(make(undefined,'weekly'),now).active,false);
  assert.equal(entitlement(make(undefined,'monthly',now-1),now).active,false);
  const wrong=make(); wrong.lineItems[0].productId='other'; assert.equal(entitlement(wrong,now).active,false);
  const prepaid=make(); delete prepaid.lineItems[0].autoRenewingPlan; assert.equal(entitlement(prepaid,now).active,false);
  const invalid=make(); invalid.acknowledgementState='UNKNOWN'; assert.equal(entitlement(invalid,now).active,false);
});
test('license test purchases require opt-in',()=>{
  const p=make(); p.testPurchase={}; assert.equal(entitlement(p,now).active,false); assert.equal(entitlement(p,now,true).active,true);
});
test('no entitlement when service disabled',async()=>{
  const worker=(await import('./worker.mjs')).default;
  const r=await worker.fetch(new Request('https://example.invalid/v1/subscriptions/verify',{method:'POST'}),{});
  assert.equal(r.status,503);
});

test('expiry boundary automatically revokes; last valid second uses actual expiry',()=>{
  const p=make(undefined,'yearly',now+1000);
  assert.equal(entitlement(p,now).remainingMs,1000);
  assert.equal(entitlement(p,now+999).remainingMs,1);
  assert.deepEqual(entitlement(p,now+1000),{active:false,remainingMs:0});
});
test('cancelled membership shows paid-through date without renewal',()=>{
  const p=make('SUBSCRIPTION_STATE_CANCELED','monthly',now+10000);
  const grant=entitlement(p,now);
  assert.equal(grant.active,true);
  assert.equal(grant.autoRenew,false);
  assert.equal(grant.expiresAt,now+10000);
});
test('grace period state and disabled auto-renew are displayed without inventing a renewal',()=>{
  const p=make('SUBSCRIPTION_STATE_IN_GRACE_PERIOD','yearly');
  p.lineItems[0].autoRenewingPlan.autoRenewEnabled=false;
  const grant=entitlement(p,now);
  assert.equal(grant.state,'SUBSCRIPTION_STATE_IN_GRACE_PERIOD');
  assert.equal(grant.autoRenew,false);
});
test('latest eligible line item is used for membership details',()=>{
  const p=make(undefined,'monthly',now+10000);
  p.lineItems.push(make(undefined,'yearly',now+20000).lineItems[0]);
  const grant=entitlement(p,now);
  assert.equal(grant.basePlanId,'yearly');
  assert.equal(grant.expiresAt,now+20000);
});
