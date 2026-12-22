const BKL_ORIGIN='https://s44sfh9hr7-wq.github.io';
const isId=v=>typeof v==='string'&&/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(v);
const claims=jwt=>JSON.parse(atob(jwt.split('.')[1].replace(/-/g,'+').replace(/_/g,'/')));
export function makeDeleteHandler({enabled=false, verifyUser, rpc, now=()=>Date.now(),origin=BKL_ORIGIN}){
 async function proof(token){
  if(typeof token!=='string'||token.length>12000||token.split('.').length!==3)return null;
  let j;try{j=claims(token);}catch{return null;}
  if(j.role!=='authenticated'||!isId(j.sub)||!isId(j.session_id)||typeof j.exp!=='number'||j.exp*1000<=now())return null;
  const u=await verifyUser(token);
  if(!u||!isId(u.id)||u.id!==j.sub||u.is_anonymous===true)return null;
  return {uid:u.id,session:j.session_id,aal:j.aal,password:Array.isArray(j.amr)&&j.amr.some(a=>a?.method==='password'&&typeof a.timestamp==='number'&&a.timestamp*1000<=now()&&now()-a.timestamp*1000<120000)};
 }
 return async request=>{
  const src=request.headers.get('origin');
  const headers={'cache-control':'no-store','content-type':'application/json','vary':'Origin'};
  if(src===origin){headers['access-control-allow-origin']=origin;headers['access-control-allow-methods']='POST,OPTIONS';headers['access-control-allow-headers']='authorization,apikey,content-type';}
  const reply=(value,status=200)=>new Response(JSON.stringify(value),{status,headers});
  if(src&&src!==origin)return reply({status:'unavailable'},403);
  if(request.method==='OPTIONS')return new Response(null,{status:204,headers});
  if(request.method!=='POST')return reply({status:'unavailable'},405);
  if(!enabled)return reply({status:'unavailable'},503);
  try{
   if(!request.headers.get('content-type')?.startsWith('application/json'))return reply({status:'not_deleted'},400);
   const length=Number(request.headers.get('content-length'));if(length>14000)return reply({status:'unavailable'},413);
   const raw=await request.text();if(raw.length>14000)return reply({status:'unavailable'},413);
   const body=JSON.parse(raw);
   if(body?.action==='status'){
    // High-entropy request UUID only; no address, account ID, or personal details returned.
    if(!isId(body.requestId)||Object.keys(body).some(k=>!['action','requestId'].includes(k)))return reply({status:'unknown'},400);
    return reply(await rpc('bkl_own_delete_receipt_status',{p_request:body.requestId}));
   }
   const auth=request.headers.get('authorization')||'';
   const current=await proof(auth.startsWith('Bearer ')?auth.slice(7):null);
   if(!current)return reply({status:'not_deleted',reason:'signin'},401);
   if(body?.action==='preview'&&Object.keys(body).length===1)return reply(await rpc('bkl_own_delete_preview',{p_uid:current.uid,p_session:current.session}));
   if(body?.action!=='commit'||body.accepted!==true||body.allowActiveTeamImpact!==false||!isId(body.requestId)||Object.keys(body).some(k=>!['action','accepted','allowActiveTeamImpact','requestId','reauthToken'].includes(k)))return reply({status:'not_deleted'},400);
   const fresh=await proof(body.reauthToken);
   if(!fresh||fresh.uid!==current.uid||fresh.session===current.session||!fresh.password||(current.aal==='aal2'&&fresh.aal!=='aal2'))return reply({status:'not_deleted',reason:'reauth'},403);
   return reply(await rpc('bkl_own_delete_commit',{p_uid:current.uid,p_session:current.session,p_fresh_session:fresh.session,p_request:body.requestId}));
  }catch{return reply({status:'unknown'},503);}
 };
}
