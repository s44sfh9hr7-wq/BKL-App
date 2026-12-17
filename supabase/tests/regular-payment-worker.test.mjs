import assert from "node:assert/strict";
import {createWorker, GMX_FROM} from "../functions/bkl-regular-payment-mail/worker.mjs";
const eventId="00000000-0000-0000-0000-000000000001";
const env=new Map(Object.entries({
 BKL_REGULAR_MAIL_WORKER_TOKEN:"fixture", SUPABASE_URL:"https://fixture.invalid",
 SUPABASE_SERVICE_ROLE_KEY:"fixture", BKL_GMX_SMTP_PASSWORD:"fixture"
}));
const row={id:"test-1",claim:"test-claim",recipient:"one@example.invalid",event_name:"BKL 2027",
 team_name:"Testteam",paid_amount:25};
let pending=[], error, resultWriteFails=false, calls=[], messages=[], closeCount=0;
const worker=createWorker({env:k=>env.get(k), fetchRpc:async(url, options)=>{
 const name=url.split("/").at(-1), body=JSON.parse(options.body); calls.push([name,body]);
 if(name==="bkl_claim_regular_confirmation_mail"){const batch=pending;pending=[];return Response.json(batch);}
 assert.equal(name,"bkl_finish_confirmation_mail");return resultWriteFails ? new Response("",{status:503}) : Response.json(true);
},createTransport:options=>{
 assert.equal(options.auth.user,GMX_FROM);assert.equal(options.secure,true);
 return {close(){closeCount++}, async sendMail(mail){
  messages.push(mail);if(error)throw error;
  return {accepted:[mail.to],rejected:[]};
 }};
}});
const call=(value={event_id:eventId}, token="fixture")=>worker(new Request("https://fixture.invalid/",{
 method:"POST",headers:{"x-bkl-worker-token":token,"content-type":"application/json"},body:JSON.stringify(value)
}));
assert.equal((await call(undefined,"wrong")).status,401);
assert.equal((await call()).status,503);
assert.equal(calls.length,0);assert.equal(messages.length,0);
env.set("BKL_REGULAR_MAIL_ENABLED","true");
assert.equal((await call({event_id:eventId,to:"external@example.invalid"})).status,400);
assert.equal((await call({event_id:"all"})).status,400);
assert.equal(calls.length,0);
assert.deepEqual(await (await call()).json(),{sent:0,failed:0});
assert.deepEqual(calls.shift(),["bkl_claim_regular_confirmation_mail",{p_event_id:eventId}]);
assert.equal(messages.length,0);
pending=[row];
assert.deepEqual(await (await call()).json(),{sent:1,failed:0});
assert.equal(messages[0].to,row.recipient);assert.equal(messages[0].from.address,GMX_FROM);
assert.match(messages[0].html,/BKL 2027/);
assert.match(messages[0].text,/25,00/);
assert.deepEqual(calls.pop(),["bkl_finish_confirmation_mail",{
 p_id:row.id,p_claim:row.claim,p_provider_id:"<bkl-test-1@gmx.de>",p_error:null
}]);
for(const [e,result] of [[{responseCode:451},"smtp_retry_451"],[new Error("timeout"),"hold_smtp_result_unclear"],[{responseCode:535},"hold_smtp_535"]]){
 error=e;pending=[row];
 assert.deepEqual(await (await call()).json(),{sent:0,failed:1});
 assert.equal(calls.at(-1)[1].p_error,result);
}
pending=[{...row,recipient:"one@example.invalid\r\nBcc: other@example.invalid"}];
const before=messages.length;
assert.deepEqual(await (await call()).json(),{sent:0,failed:1});
assert.equal(calls.at(-1)[1].p_error,"hold_invalid_recipient");
assert.equal(messages.length,before);
error=null;resultWriteFails=true;pending=[row];
assert.deepEqual(await (await call()).json(),{sent:0,failed:1});
const beforeRetry=messages.length;
assert.deepEqual(await (await call()).json(),{sent:0,failed:0});
assert.equal(messages.length,beforeRetry);
assert.equal(closeCount,8);
console.log("PASS: default off, exact event-only claim, approved sender, dynamic design, retries only explicit 4xx, ambiguous hold, no address injection.");
