import nodemailer from "nodemailer";
import { renderAppMail } from "./templates.mjs";
const FROM="bkl-polch@gmx.de";
const TO="test-inbox@example.invalid";
const uid=/^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i;
const allowedOrigin="https://s44sfh9hr7-wq.github.io";
const cors={"Access-Control-Allow-Origin":allowedOrigin,"Access-Control-Allow-Methods":"POST, OPTIONS","Access-Control-Allow-Headers":"authorization, apikey, content-type, x-client-info","Vary":"Origin"};
const response=(body:unknown,status=200)=>Response.json(body,{status,headers:cors});
Deno.serve(async req=>{
 if(req.method==="OPTIONS")return new Response(null,{status:204,headers:cors});
 if(req.method!=="POST")return response({error:"method_not_allowed"},405);
 if(req.headers.get("origin")&&req.headers.get("origin")!==allowedOrigin)return response({error:"forbidden"},403);
 const bearer=req.headers.get("authorization")||"";
 if(!/^Bearer [A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$/.test(bearer))return response({error:"unauthorized"},401);
 if(Number(req.headers.get("content-length")||0)>2048)return response({error:"invalid_request"},400);
 let data;try{const input=await req.text();if(input.length>2048)return response({error:"invalid_request"},400);data=JSON.parse(input);}catch{return response({error:"invalid_request"},400);}
 const event=data?.eventId,team=data?.teamId;
 if(typeof event!=="string"||typeof team!=="string"||!uid.test(event)||!uid.test(team))return response({error:"invalid_scope"},400);
 const base=Deno.env.get("SUPABASE_URL"),anon=Deno.env.get("SUPABASE_ANON_KEY"),role=Deno.env.get("SUPABASE_SERVICE_ROLE_KEY"),pass=Deno.env.get("BKL_GMX_SMTP_PASSWORD");
 if(!base||!anon||!role||!pass)return response({error:"mail_not_configured"},503);
 const rpc=async(name:string,args:unknown,service=false)=>{
  const r=await fetch(base+"/rest/v1/rpc/"+name,{method:"POST",
   headers:{authorization:service?"Bearer "+role:bearer,apikey:service?role:anon,"content-type":"application/json"},
   body:JSON.stringify(args),signal:AbortSignal.timeout(6000)});
  if(!r.ok)throw Error("rpc_not_available");
  return r.json();
 };
 try{if(await rpc("bkl_authorize_rehearsal_mail",{p_event_id:event,p_team_id:team})!==true)return response({error:"forbidden"},403);}
 catch{return response({error:"forbidden"},403);}
 let rows;
 try{rows=await rpc("bkl_claim_confirmation_mail",{p_test_recipient:TO,p_rehearsal_event:event,p_rehearsal_team:team},true);if(!Array.isArray(rows))throw Error("invalid_queue");}
 catch{return response({error:"queue_not_available"},503);}
 if(!rows.length)return response({sent:0,held:0});
 const tr=nodemailer.createTransport({host:"mail.gmx.net",port:465,secure:true,
   auth:{user:FROM,pass},tls:{minVersion:"TLSv1.2",rejectUnauthorized:true},
   connectionTimeout:6500,greetingTimeout:6500,socketTimeout:10000});
 let sent=0,held=0;
 try{
  for(const row of rows){
   let providerId=null,error=null;
   if(row.recipient!==TO||!uid.test(row.id)){error="hold_test_scope";}
   else {
    try{
     const messageId="<bkl-"+row.id+"@gmx.de>";
     const mail=renderAppMail({...row,kind:"participation_confirmed"});
     const info=await tr.sendMail({envelope:{from:FROM,to:[TO]},
      from:{name:"Bierkistenlauf Polch",address:FROM},replyTo:FROM,to:TO,messageId,
      ...mail,subject:"[TEST] "+mail.subject,disableFileAccess:true,disableUrlAccess:true});
     if(info.accepted?.length===1&&info.accepted[0]===TO&&!info.rejected?.length)providerId=messageId;
     else error="hold_smtp_result_unclear";
    }catch(e){const code=Number(e?.responseCode);error=code>=400&&code<500?"smtp_retry_"+code:code>=500&&code<600?"hold_smtp_"+code:"hold_smtp_result_unclear";}
   }
   try{
    if(await rpc("bkl_finish_confirmation_mail",{p_id:row.id,p_claim:row.claim,p_provider_id:providerId,p_error:error},true)&&providerId)sent++;
    else held++;
   }catch{held++;}
  }
 }finally{tr.close();}
 return response({sent,held});
});
