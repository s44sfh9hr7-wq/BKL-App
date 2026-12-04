import assert from "node:assert/strict";
let serve, calls=[];
const vars={BKL_MAIL_WORKER_TOKEN:"test-only",SUPABASE_URL:"https://test-db.invalid",
  SUPABASE_SERVICE_ROLE_KEY:"test-only",RESEND_API_KEY:"test-only",BKL_MAIL_FROM:"Test <test@example.invalid>"};
globalThis.Deno={env:{get:k=>vars[k]},serve:fn=>{serve=fn}};
globalThis.fetch=async (url,options)=>{
  calls.push({url,options});
  if(url.endsWith("/bkl_claim_confirmation_mail"))return Response.json([{id:"mail-1",claim:"claim-1",recipient:"test@example.invalid",event_name:"<BKL>",team_name:"Team & Co",paid_amount:"15.00"}]);
  if(url==="https://api.resend.com/emails")return Response.json({id:"mock-provider-id"});
  if(url.endsWith("/bkl_finish_confirmation_mail"))return Response.json(true);
  throw new Error("unexpected request");
};
const modulePath=process.argv[2]||"../functions/bkl-confirmation-mail/index.ts";
await import(modulePath);
function req(header){return new Request("https://worker.invalid",{method:"POST",headers:{authorization:header}});}
assert.equal((await serve(req("Bearer wrong"))).status,401);
assert.equal(calls.length,0);
const sending=await serve(req("Bearer test-only"));
assert.deepEqual(await sending.json(),{sent:1,failed:0});
assert.equal(calls.length,3);
assert.equal(calls[1].options.headers["idempotency-key"],"bkl-team-confirmation/mail-1");
const mail=JSON.parse(calls[1].options.body);
assert.deepEqual(mail.to,["test@example.invalid"]);
assert.equal(mail.reply_to,"bkl-polch@gmx.de");
assert.match(mail.html,/&lt;BKL&gt;/);
assert.match(mail.html,/Team &amp; Co/);
assert.equal(JSON.parse(calls[2].options.body).p_provider_id,"mock-provider-id");
const backup=globalThis.fetch;
globalThis.fetch=(url,options)=>url==="https://api.resend.com/emails"?Promise.resolve(new Response("",{status:429})):backup(url,options);
assert.deepEqual(await (await serve(req("Bearer test-only"))).json(),{sent:0,failed:1});
assert.equal(JSON.parse(calls.at(-1).options.body).p_error,"provider_http_429");
assert.equal(JSON.parse(calls.at(-1).options.body).p_provider_id,null);
console.log("PASS: worker authorization, idempotency, rendering, simulated success and provider error; no external calls");
