import {renderAppMail} from './templates.mjs';
export const FROM='bkl-polch@gmx.de';
const reply=(obj,status=200)=>new Response(JSON.stringify(obj),{status,headers:{'content-type':'application/json','cache-control':'no-store'}});
const id=x=>typeof x==='string'&&/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(x);
export function createWorker({enabled=false,rpc,createTransport,password}){
 return async request=>{
  if(request.method!=='POST'||!enabled)return reply({error:'dispatch_unavailable'},503);
  const nonce=request.headers.get('x-bkl-scheduled-request');
  if(!nonce||!/^[a-f0-9]{64}$/.test(nonce))return reply({error:'unauthorized'},401);
  if(!password)return reply({error:'mail_not_configured'},503);
  try{
   if(!request.headers.get('content-type')?.startsWith('application/json'))return reply({error:'invalid_request'},400);
   const raw=await request.text();if(raw.length>100)return reply({error:'invalid_request'},400);
   const b=JSON.parse(raw);if(!b||Object.keys(b).length!==1||b.kind!=='account_deleted')return reply({error:'invalid_request'},400);
  }catch{return reply({error:'invalid_request'},400);}
  let batch;
  try{
   const claimed=await rpc('bkl_claim_account_delete_mail',{p_nonce:nonce});
   if(claimed?.authorized!==true)return reply({error:'invalid_scheduled_request'},401);
   if(!Array.isArray(claimed.rows)||claimed.rows.length>3)return reply({error:'queue_not_available'},503);
   batch=claimed.rows;
  }catch{return reply({error:'queue_not_available'},503);}
  if(!batch.length)return reply({sent:0,failed:0});
  let transport;
  try{transport=createTransport({host:'mail.gmx.net',port:465,secure:true,auth:{user:FROM,pass:password},tls:{minVersion:'TLSv1.2',rejectUnauthorized:true},connectionTimeout:6500,greetingTimeout:6500,socketTimeout:10000});}
  catch{return reply({error:'transport_unavailable'},503);}
  let sent=0,failed=0;
  try{
   for(const row of batch){
    if(!id(row.id)||!id(row.claim)){failed++;continue;}
    let result='hold',error='hold_invalid_recipient';
    try{
     if(typeof row.recipient==='string'&&/^[^\s@<>(),;]+@[^\s@<>(),;]+$/.test(row.recipient)&&!/[\r\n]/.test(row.recipient)){
      const rendered=renderAppMail({kind:'account_deleted'});
      const info=await transport.sendMail({from:{name:'Bierkistenlauf Polch',address:FROM},replyTo:FROM,to:row.recipient,messageId:'<bkl-delete-'+row.id+'@gmx.de>',...rendered});
      if(Array.isArray(info.accepted)&&info.accepted.includes(row.recipient)&&!info.rejected?.length){result='sent';error=null;}
      else error='hold_smtp_result_unclear';
     }
    }catch(e){
     const code=Number(e?.responseCode);
     if(code>=400&&code<500&&Number.isInteger(code)){result='retry';error='smtp_retry_'+code;}
     else error=code>=500&&code<600&&Number.isInteger(code)?'hold_smtp_'+code:'hold_smtp_result_unclear';
    }
    try{
      const ok=await rpc('bkl_finish_account_delete_mail',{p_id:row.id,p_claim:row.claim,p_result:result,p_error:error});
      if(ok===true&&result==='sent')sent++;else failed++;
    }catch{failed++;} // Ambiguous finish never reclaims the still-inflight row.
   }
  }finally{transport.close?.();}
  return reply({sent,failed});
 };
}
