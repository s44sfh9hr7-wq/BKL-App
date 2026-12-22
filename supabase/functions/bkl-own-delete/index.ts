import {makeDeleteHandler} from './handler.mjs';
const base=(Deno.env.get('SUPABASE_URL')||'').replace(/\/$/,'');
const anon=Deno.env.get('SUPABASE_ANON_KEY')||'';
const service=Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')||'';
const enabled=base==='https://pewwmmkxzpzdidszijmm.supabase.co'&&anon.length>0&&service.length>0&&Deno.env.get('BKL_OWN_DELETE_ENABLED')==='true';
async function verifyUser(token:string){
 const r=await fetch(base+'/auth/v1/user',{headers:{authorization:'Bearer '+token,apikey:anon},signal:AbortSignal.timeout(6000)});
 if(r.status===401||r.status===403)return null;
 if(!r.ok)throw Error('auth unavailable');
 return await r.json();
}
async function rpc(name:string,body:object){
 if(!['bkl_own_delete_preview','bkl_own_delete_commit','bkl_own_delete_receipt_status'].includes(name))throw Error('not available');
 const r=await fetch(base+'/rest/v1/rpc/'+name,{method:'POST',headers:{authorization:'Bearer '+service,apikey:service,'content-type':'application/json'},body:JSON.stringify(body),signal:AbortSignal.timeout(15000)});
 if(!r.ok)throw Error('database unavailable');
 const data=await r.json();if(!data||typeof data!=='object'||Array.isArray(data))throw Error('invalid response');
 return data;
}
Deno.serve(makeDeleteHandler({enabled,verifyUser,rpc}));
