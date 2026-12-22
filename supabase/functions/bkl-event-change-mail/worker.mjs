import {renderAppMail} from "./templates.mjs";

export const GMX_FROM = "bkl-polch@gmx.de";
const response = (data,status=200) => Response.json(data,{status});
export function createWorker({env,fetchRpc,createTransport}) {
  return async req => {
    const token=env("BKL_EVENT_CHANGE_WORKER_TOKEN");
    const manual=!!token&&req.headers.get("x-bkl-worker-token")===token;
    const scheduled=req.headers.get("x-bkl-scheduled-request");
    if(req.method!=="POST"||(!manual&&!/^[a-f0-9]{64}$/.test(scheduled||"")))
      return response({error:"unauthorized"},401);
    if(env("BKL_EVENT_CHANGE_MAIL_ENABLED")!=="true")
      return response({error:"event_change_dispatch_disabled"},503);
    const testRecipient=env("BKL_EVENT_CHANGE_TEST_RECIPIENT");
    if(!testRecipient&&env("BKL_EVENT_CHANGE_MAIL_REAL_ENABLED")!=="true")
      return response({error:"event_change_real_dispatch_disabled"},503);
    const base=env("SUPABASE_URL"), role=env("SUPABASE_SERVICE_ROLE_KEY"),
      password=env("BKL_GMX_SMTP_PASSWORD");
    if(!base||!role||!password) return response({error:"mail_not_configured"},503);
    let eventId;
    try {
      if(!req.headers.get("content-type")?.startsWith("application/json")) throw Error();
      const raw=await req.text();
      if(raw.length>150) throw Error();
      const body=JSON.parse(raw);
      if(!body || Object.keys(body).length!==1 || typeof body.event_id!=="string" ||
        !/^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i.test(body.event_id)) throw Error();
      eventId=body.event_id.toLowerCase();
    } catch { return response({error:"invalid_event"},400); }
    // Hosted Edge Functions cannot use 587. GMX also provides implicit TLS on 465.
    let transport;
    const transportOptions={host:"mail.gmx.net",port:465,secure:true,
      auth:{user:GMX_FROM,pass:password},tls:{minVersion:"TLSv1.2",rejectUnauthorized:true},
      connectionTimeout:6500,greetingTimeout:6500,socketTimeout:10000};
    const rpc=async(name,body)=>{
      const res=await fetchRpc(base+"/rest/v1/rpc/"+name,{method:"POST",
        headers:{authorization:"Bearer "+role,apikey:role,"content-type":"application/json"},
        body:JSON.stringify(body),signal:AbortSignal.timeout(6000)});
      if(!res.ok)throw Error("database_not_available");
      return res.json();
    };
    let sent=0,failed=0,rows;
    try {
      if(!manual){
        const valid=await rpc("bkl_redeem_event_change_scheduled_request",{p_event:eventId,p_token:scheduled});
        if(valid!==true)return response({error:"invalid_scheduled_request"},401);
      }
      rows=await rpc("bkl_claim_event_change_mail_v2",{p_event_id:eventId,p_test_recipient:testRecipient||null});
      const uuid=v=>typeof v==="string"&&/^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(v);
      if(!Array.isArray(rows)||rows.length>5 || rows.some(row=>!row||row.event_id!==eventId||
         !uuid(row.id)||!uuid(row.claim))) throw Error("unexpected_queue_response");
      if(rows.length)transport=createTransport(transportOptions);
    } catch {
      transport?.close?.();
      return response({error:"queue_not_available",sent,failed},503);
    }
      for(const row of rows){
        let providerId=null,error=null;
        try{
          if(!/^[^\s@<>(),;]+@[^\s@<>(),;]+$/.test(row.recipient)||/[\r\n]/.test(row.recipient))
            error="hold_invalid_recipient";
          else if(testRecipient&&row.recipient!==testRecipient)error="hold_recipient_not_authorized";
          else {
            const messageId="<bkl-event-change-"+row.id+"@gmx.de>";
            const rendered=renderAppMail({event_name:row.event_name,changes:row.changes,kind:"event_changed",reaccept_rules:row.reaccept_rules===true,active_participant:row.active_participant===true});
            if(testRecipient)rendered.subject="[TEST] "+rendered.subject;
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
          const ok=await rpc("bkl_finish_event_change_mail",{p_id:row.id,p_claim:row.claim,p_provider_id:providerId,p_error:error});
          if(ok===true&&providerId)sent++;else failed++;
        }catch{failed++;}
      }
    transport?.close?.();
    return response({sent,failed});
  };
}
