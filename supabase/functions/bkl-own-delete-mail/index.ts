import nodemailer from 'nodemailer';
import {createWorker} from './worker.mjs';
const base=(Deno.env.get('SUPABASE_URL')||'').replace(/\/$/,'');
const service=Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')||'';
const password=Deno.env.get('BKL_GMX_SMTP_PASSWORD')||'';
const enabled=base==='https://pewwmmkxzpzdidszijmm.supabase.co'&&service.length>0&&Deno.env.get('BKL_ACCOUNT_DELETE_MAIL_ENABLED')==='true';
async function rpc(name:string,body:object){
 if(!['bkl_claim_account_delete_mail','bkl_finish_account_delete_mail'].includes(name))throw Error('not available');
 const r=await fetch(base+'/rest/v1/rpc/'+name,{method:'POST',headers:{authorization:'Bearer '+service,apikey:service,'content-type':'application/json'},body:JSON.stringify(body),signal:AbortSignal.timeout(6000)});
 if(!r.ok)throw Error('database unavailable');
 return await r.json();
}
Deno.serve(createWorker({enabled,password,rpc,createTransport:options=>nodemailer.createTransport(options)}));
