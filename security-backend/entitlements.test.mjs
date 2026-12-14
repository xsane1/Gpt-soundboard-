import test from "node:test";
import assert from "node:assert/strict";
import {allowedVerdict,entitlementApi,LIVE_ENTITLEMENTS} from "./entitlements.mjs";
const now=1700000000000;
const c={packageName:"com.soundboardx",pins:["ab".repeat(32)]};
const cert=Buffer.alloc(32,0xab).toString("base64url");
const original={requestDetails:{requestPackageName:c.packageName,requestHash:"bound",timestampMillis:String(now)},appIntegrity:{packageName:c.packageName,appRecognitionVerdict:"PLAY_RECOGNIZED",certificateSha256Digest:[cert]},accountDetails:{appLicensingVerdict:"LICENSED"},deviceIntegrity:{deviceRecognitionVerdict:["MEETS_DEVICE_INTEGRITY"]}};
for(const [name,mutate,expected] of [
 ["valid fixture",()=>{},true],
 ["wrong package",x=>x.appIntegrity.packageName="other",false],
 ["wrong certificate",x=>x.appIntegrity.certificateSha256Digest=["AAAA"],false],
 ["unlicensed",x=>x.accountDetails.appLicensingVerdict="UNLICENSED",false],
 ["stale token",x=>x.requestDetails.timestampMillis=String(now-180000),false],
 ["wrong request hash",x=>x.requestDetails.requestHash="other",false],
 ["modified app",x=>x.appIntegrity.appRecognitionVerdict="UNRECOGNIZED_VERSION",false],
 ["untrusted device",x=>x.deviceIntegrity.deviceRecognitionVerdict=[],false]
]) test(name,()=>{const v=structuredClone(original);mutate(v);assert.equal(allowedVerdict(v,c,"bound",now),expected);});
test("staging never grants premium",async()=>{assert.equal(LIVE_ENTITLEMENTS,false);const r=await entitlementApi(new Request("https://example.invalid/v1/session",{method:"POST"}),{},"/v1/session");assert.equal(r.status,503);});
