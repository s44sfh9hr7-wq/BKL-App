import test from 'node:test';
import assert from 'node:assert/strict';
import {createWorker, GMX_FROM} from './worker.mjs';

const event='10000000-0000-0000-0000-000000000001';
const testRecipient='controlled@example.invalid';
const row={event_id:event,id:'10000000-0000-0000-0000-000000000002',claim:'10000000-0000-0000-0000-000000000003',recipient:testRecipient,event_name:'BKL & Probe',changes:['date','rules']};
function fixture({flags={},rows=[row],send,finish=true}={}){
 const environment={BKL_EVENT_CHANGE_MAIL_ENABLED:'true',BKL_EVENT_CHANGE_WORKER_TOKEN:'test-token',BKL_EVENT_CHANGE_TEST_RECIPIENT:testRecipient,
   SUPABASE_URL:'https://mock.invalid',SUPABASE_SERVICE_ROLE_KEY:'fake-role',BKL_GMX_SMTP_PASSWORD:'fake-password',...flags};
 const calls=[],mails=[],transports=[];
 const worker=createWorker({env:key=>environment[key],fetchRpc:async(url,opts)=>{
   const name=url.split('/').pop();calls.push([name,JSON.parse(opts.body)]);
   return Response.json(name.includes('claim')?rows:finish);
 },createTransport:opts=>{
   transports.push(opts);
   return {sendMail:async m=>{mails.push(m);return send?send(m):{accepted:[m.to],rejected:[]};}};
 }});
 const run=async(body={event_id:event},token='test-token')=>worker(new Request('https://mock.invalid',{
   method:'POST',headers:{'content-type':'application/json','x-bkl-worker-token':token},body:JSON.stringify(body)}));
 return {run,calls,mails,transports};
}
test('authorization, stop switches and exact event input before database access', async()=>{
 for(const [f,args,code] of [
   [fixture(),[{event_id:event},'wrong'],401],
   [fixture({flags:{BKL_EVENT_CHANGE_MAIL_ENABLED:''}}),[],503],
   [fixture({flags:{BKL_EVENT_CHANGE_TEST_RECIPIENT:''}}),[],503],
   [fixture(),[{event_id:event,recipient:'world@example.invalid'}],400],
 ]){
   assert.equal((await f.run(...args)).status,code);assert.equal(f.calls.length,0);assert.equal(f.transports.length,0);
 }
});
test('exact-event claim, controlled recipient, test subject, GMX sender',async()=>{
 const f=fixture();
 assert.deepEqual(await (await f.run()).json(),{sent:1,failed:0});
 assert.deepEqual(f.calls[0],['bkl_claim_event_change_mail',{p_event_id:event,p_test_recipient:testRecipient}]);
 assert.equal(f.mails[0].to,testRecipient);
 assert.equal(f.mails[0].from.address,GMX_FROM);
 assert.match(f.mails[0].subject,/^\[TEST\] /);
 assert.match(f.mails[0].text,/BKL & Probe/);
 assert.doesNotMatch(f.mails[0].text,/erneut bestätigen/);
 assert.equal(f.calls[1][0],'bkl_finish_event_change_mail');
 assert.ok(f.calls[1][1].p_provider_id);
 assert.equal(f.transports[0].tls.rejectUnauthorized,true);
});
test('refuses another event or test recipient; no mail on empty queue',async()=>{
 const wrong=fixture({rows:[{...row,event_id:row.id}]});
 assert.equal((await wrong.run()).status,503);
 assert.equal(wrong.mails.length,0);assert.equal(wrong.transports.length,0);
 const other=fixture({rows:[{...row,recipient:'other@example.invalid'}]});
 assert.equal((await (await other.run()).json()).failed,1);
 assert.equal(other.mails.length,0);
 assert.equal(other.calls[1][1].p_error,'hold_recipient_not_authorized');
 const empty=fixture({rows:[]});
 assert.deepEqual(await (await empty.run()).json(),{sent:0,failed:0});
 assert.equal(empty.transports.length,0);
});
test('explicit temporary SMTP failure retries; uncertain and permanent responses are held',async()=>{
 for(const [code,want] of [[451,'smtp_retry_451'],[535,'hold_smtp_535'],[undefined,'hold_smtp_result_unclear']]){
   const f=fixture({send:()=>{throw Object.assign(Error(),{responseCode:code});}});
   assert.equal((await (await f.run()).json()).failed,1);
   assert.equal(f.calls[1][1].p_error,want);
 }
 const uncertain=fixture({send:()=>({accepted:[],rejected:[]})});
 await uncertain.run();
 assert.equal(uncertain.calls[1][1].p_error,'hold_smtp_result_unclear');
 const lostReceipt=fixture({finish:false});
 assert.equal((await (await lostReceipt.run()).json()).sent,0);
});
