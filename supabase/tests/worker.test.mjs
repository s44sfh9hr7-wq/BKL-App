import test from 'node:test';
import assert from 'node:assert/strict';
import {createWorker, GMX_FROM} from '../functions/bkl-confirmation-mail/worker.mjs';
function fixture({recipient='test@example.invalid', result, mode='test', password='isolated-only'}={}){
 const row={id:'mail-1',claim:'claim-1',recipient,event_name:'<BKL>',team_name:'Team & Co',paid_amount:'15.00'};
 const e={BKL_MAIL_WORKER_TOKEN:'fixture',SUPABASE_URL:'https://db.invalid',SUPABASE_SERVICE_ROLE_KEY:'fixture',
  BKL_GMX_SMTP_PASSWORD:password,BKL_MAIL_MODE:mode,BKL_MAIL_TEST_TO:'test@example.invalid'};
 const calls=[],mails=[]; let opts;
 const worker=createWorker({env:k=>e[k],fetchRpc:async(url,o)=>{
  calls.push([url,JSON.parse(o.body)]);
  if(url.endsWith('/bkl_claim_confirmation_mail'))return Response.json([row]);
  return Response.json(true);
 },createTransport:options=>{opts=options;return {sendMail:async m=>{mails.push(m);if(result instanceof Error)throw result;return result??{accepted:[recipient],rejected:[]};}};}});
 const run=(auth='fixture')=>worker(new Request('https://worker.invalid',{method:'POST',headers:{"x-bkl-worker-token":auth}}));
 return {calls,mails,run,getConfig:()=>opts};
}
test('authorization and configuration fail before claiming',async()=>{
 const x=fixture();assert.equal((await x.run('wrong')).status,401);assert.equal(x.calls.length,0);
 const y=fixture({password:''});assert.equal((await y.run()).status,503);assert.equal(y.calls.length,0);
});
test('GMX is the actual From; restricted claim; TLS, escaping and receipt',async()=>{
 const x=fixture();assert.deepEqual(await (await x.run()).json(),{sent:1,failed:0});
 assert.deepEqual(x.calls[0][1],{p_test_recipient:'test@example.invalid'});
 assert.equal(x.getConfig().host,'mail.gmx.net');assert.equal(x.getConfig().port,465);
 assert.equal(x.getConfig().secure,true);assert.equal(x.getConfig().tls.rejectUnauthorized,true);
 assert.equal(x.mails[0].from.address,GMX_FROM);assert.equal(x.mails[0].to,'test@example.invalid');
 assert.match(x.mails[0].html,/&lt;BKL&gt;/);assert.match(x.mails[0].html,/Team &amp; Co/);
 assert.equal(x.calls[1][1].p_provider_id,'<bkl-mail-1@gmx.de>');
});
test('misrouted test recipient cannot be sent even if database returns it',async()=>{
 const x=fixture({recipient:'other@example.invalid'});
 assert.deepEqual(await (await x.run()).json(),{sent:0,failed:1});
 assert.equal(x.mails.length,0);assert.equal(x.calls[1][1].p_error,'hold_test_recipient');
});
test('definite 4xx retry, unknown or invalid credentials held',async()=>{
 for(const [code,want] of [[421,'smtp_retry_421'],[535,'hold_smtp_535'],[undefined,'hold_smtp_result_unclear']]){
  const x=fixture({result:Object.assign(Error('no secrets in result'),{responseCode:code})});
  assert.deepEqual(await (await x.run()).json(),{sent:0,failed:1});
  assert.equal(x.calls[1][1].p_error,want);assert.equal(x.calls[1][1].p_provider_id,null);
 }
});
test('enabled event mailbox uses same protected transport and finishes its own queue only',async()=>{
 const to='test@example.invalid';
 const e={BKL_MAIL_WORKER_TOKEN:'fixture',SUPABASE_URL:'https://db.invalid',SUPABASE_SERVICE_ROLE_KEY:'fixture',
  BKL_GMX_SMTP_PASSWORD:'isolated-only',BKL_MAIL_MODE:'test',BKL_MAIL_TEST_TO:to,BKL_EVENT_MAIL_ENABLED:'true'};
 const calls=[],mails=[];
 const worker=createWorker({env:k=>e[k],fetchRpc:async(url,o)=>{
  const name=url.split('/').at(-1); calls.push([name,JSON.parse(o.body)]);
  if(name==='bkl_claim_confirmation_mail')return Response.json([]);
  if(name==='bkl_claim_event_change_mail')return Response.json([
    {id:'event-1',claim:'c1',event_name:'BKL Polch',changes:['date','rules'],recipient:to},
    {id:'event-2',claim:'c2',event_name:'BKL Polch',changes:['venue'],recipient:'deny@example.invalid'},
  ]);
  return Response.json(true);
 },createTransport:()=>({sendMail:async m=>{mails.push(m);return {accepted:[to],rejected:[]};}})});
 const res=await worker(new Request('https://worker.invalid',{method:'POST',headers:{'x-bkl-worker-token':'fixture'}}));
 assert.deepEqual(await res.json(),{sent:1,failed:1});
 assert.deepEqual(calls.map(x=>x[0]),['bkl_claim_confirmation_mail','bkl_claim_event_change_mail','bkl_finish_event_change_mail','bkl_finish_event_change_mail']);
 assert.deepEqual(calls[1][1],{p_test_recipient:to});
 assert.equal(calls[3][1].p_error,'hold_test_recipient');
 assert.equal(mails[0].from.address,GMX_FROM);
 assert.match(mails[0].text,/Datum, Regelwerk/);
 assert.doesNotMatch(mails[0].text,/erneut/);
 assert.equal(mails.length,1);
});
