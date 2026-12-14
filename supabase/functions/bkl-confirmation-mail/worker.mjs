import {renderAppMail} from "./templates.mjs";

export const GMX_FROM = "bkl-polch@gmx.de";
const response = (data,status=200) => Response.json(data,{status});
export function createWorker({env,fetchRpc,createTransport}) {
  return async req => {
    const token=env("BKL_MAIL_WORKER_TOKEN");
    if(req.method!=="POST"||!token||req.headers.get("x-bkl-worker-token")!==token)
      return response({error:"unauthorized"},401);
    const base=env("SUPABASE_URL"), role=env("SUPABASE_SERVICE_ROLE_KEY"),
      password=env("BKL_GMX_SMTP_PASSWORD"), mode=env("BKL_MAIL_MODE"),
      testTo=env("BKL_MAIL_TEST_TO");
    if(!base||!role||!password||!["test","live"].includes(mode)||mode==="test"&&!testTo)
      return response({error:"mail_not_configured"},503);
    // Hosted Edge Functions cannot use 587. GMX also provides implicit TLS on 465.
    const transport=createTransport({host:"mail.gmx.net",port:465,secure:true,
      auth:{user:GMX_FROM,pass:password},tls:{minVersion:"TLSv1.2",rejectUnauthorized:true},
      connectionTimeout:6500,greetingTimeout:6500,socketTimeout:10000});
    const rpc=async(name,body)=>{
      const res=await fetchRpc(base+"/rest/v1/rpc/"+name,{method:"POST",
        headers:{authorization:"Bearer "+role,apikey:role,"content-type":"application/json"},
        body:JSON.stringify(body),signal:AbortSignal.timeout(6000)});
      if(!res.ok)throw Error("database_not_available");
      return res.json();
    };
    const queues=[{claim:"bkl_claim_confirmation_mail",finish:"bkl_finish_confirmation_mail",kind:"participation_confirmed"}];
    if(env("BKL_EVENT_MAIL_ENABLED")==="true")
      queues.push({claim:"bkl_claim_event_change_mail",finish:"bkl_finish_event_change_mail",kind:"event_changed"});
    let sent=0,failed=0,queueUnavailable=false;
    for(const queue of queues){
      let rows;
      try{
        rows=await rpc(queue.claim,mode==="test"?{p_test_recipient:testTo}:{});
        if(!Array.isArray(rows))throw Error("unexpected_queue_response");
      }catch{queueUnavailable=true;continue;}
      for(const row of rows){
        let providerId=null,error=null;
        try{
          if(mode==="test" && row.recipient!==testTo) error="hold_test_recipient";
          else if(!/^[^\s@<>(),;]+@[^\s@<>(),;]+$/.test(row.recipient)||/[\r\n]/.test(row.recipient))
            error="hold_invalid_recipient";
          else {
            const messageId="<bkl-"+row.id+"@gmx.de>";
            const rendered=renderAppMail({...row,kind:queue.kind});
            const info=await transport.sendMail({from:{name:"Bierkistenlauf Polch",address:GMX_FROM},
              replyTo:GMX_FROM,to:row.recipient,messageId,...rendered});
            if(Array.isArray(info.accepted)&&info.accepted.includes(row.recipient)&&!info.rejected?.length)
              providerId=messageId;
            else error="hold_smtp_result_unclear";
          }
        }catch(e){
          const code=Number(e?.responseCode);
          // A server-confirmed 4xx is safe to retry. Unknown delivery, timeouts,
          // and permanent errors are held. SMTP is not an idempotent API.
          error=code>=400&&code<500?"smtp_retry_"+code:
            code>=500&&code<600?"hold_smtp_"+code:"hold_smtp_result_unclear";
        }
        try{
          const ok=await rpc(queue.finish,{p_id:row.id,p_claim:row.claim,p_provider_id:providerId,p_error:error});
          if(ok&&providerId)sent++;else failed++;
        }catch{failed++;}
      }
    }
    transport.close?.();
    return queueUnavailable?response({error:"queue_not_available",sent,failed},503):response({sent,failed});
  };
}
