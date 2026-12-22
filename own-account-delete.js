;(()=>{
const id=x=>document.getElementById(x);
const section=id('selfDeleteAccount'),open=id('selfDeleteOpen'),preview=id('selfDeletePreviewStatus');
const dialog=id('selfDeleteDialog'),form=id('selfDeleteForm'),password=id('selfDeletePassword'),accepted=id('selfDeleteAccepted'),status=id('selfDeleteStatus'),cancel=id('selfDeleteCancel'),confirm=id('selfDeleteConfirm');
if(!section||!dialog||!form)return;
const origin='https://pewwmmkxzpzdidszijmm.supabase.co',pendingKey='bkl-own-delete-pending-v1',idLike=v=>typeof v==='string'&&/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(v);
const me=()=>currentAuthUser?.id||null;
const config=()=>{const c=window.BKL_SUPABASE_CONFIG;if(!c||c.url.replace(/\/$/,'')!==origin||typeof c.anonKey!=='string')throw Error('unavailable');return c;};
const message=r=>({
 admin_history:'Dieses Konto hat Orga-/Master-Bezüge. Bitte wende dich für die Löschung an die Orga.',
 storage_history:'Zu diesem Konto gehören Dateien oder Bilder. Bitte wende dich für die sichere Löschung an die Orga.',
 linked_history:'Dieses Konto ist mit Teams, Teilnahme- oder historischen Daten verbunden. Bitte wende dich für die sichere Löschung an die Orga.',
 mfa_unavailable:'Dieses Konto verwendet eine zusätzliche Sicherheitsprüfung. Bitte wende dich für die sichere Löschung an die Orga.',
 signin:'Bitte melde dich erneut an.',
 reauth:'Das Passwort konnte nicht bestätigt werden. Dein Konto wurde nicht gelöscht.',
 impact_changed:'Die Zuordnung hat sich geändert. Dein Konto wurde nicht gelöscht. Bitte lass die Löschung erneut prüfen.',
 unavailable:'Die Kontolöschung ist derzeit nicht verfügbar. Bitte versuche es später erneut.',
 not_deleted:'Dein Konto wurde nicht gelöscht.'
}[r]||'Dein Konto wurde nicht gelöscht.');
let generation=0,subject=null,ticket=null,busy=false,previewBusy=false,checkedPending=null,finishing=false;
function pending(){
 try{const x=JSON.parse(sessionStorage.getItem(pendingKey)||'null');
 if(!x||!idLike(x.uid)||!idLike(x.requestId)||!Number.isFinite(x.at)||Date.now()-x.at>7*864e5){sessionStorage.removeItem(pendingKey);return null;}return x;
 }catch{return null;}
}
function persist(x){sessionStorage.setItem(pendingKey,JSON.stringify(x));if(pending()?.requestId!==x.requestId)throw Error('storage');}
function clear(x){if(pending()?.requestId===x.requestId)sessionStorage.removeItem(pendingKey);}
async function currentSession(uid){
 if(!window.bklSupabase||me()!==uid)throw Error('signin');
 const {data,error}=await window.bklSupabase.auth.getSession();
 if(error||data?.session?.user?.id!==uid||!data?.session?.access_token||me()!==uid)throw Error('signin');
 return data.session;
}
async function request(body,token){
 const c=config();
 const res=await fetch(origin+'/functions/v1/bkl-own-delete',{method:'POST',headers:{apikey:c.anonKey,authorization:'Bearer '+(token||c.anonKey),'content-type':'application/json'},body:JSON.stringify(body),cache:'no-store',credentials:'omit',referrerPolicy:'no-referrer'});
 let data;try{data=await res.json();}catch{return {status:'unknown'};}
 return data&&typeof data==='object'&&!Array.isArray(data)?data:{status:'unknown'};
}
async function newPasswordSession(uid,secret){
 const current=await currentSession(uid),c=config();
 if(typeof current.user.email!=='string'||!current.user.email)throw Error('signin');
 const res=await fetch(origin+'/auth/v1/token?grant_type=password',{method:'POST',headers:{apikey:c.anonKey,'content-type':'application/json'},body:JSON.stringify({email:current.user.email,password:secret}),cache:'no-store',credentials:'omit',referrerPolicy:'no-referrer'});
 let out=await res.json();if(!res.ok||out?.user?.id!==uid||typeof out?.access_token!=='string'||me()!==uid)throw Error('reauth');
 const access=out.access_token;out=null;return access; // Do not store the fresh session (and never send password to the Edge function).
}
async function finish(x,result){
 if(finishing)return;
 if(me()&&me()!==x.uid)return; // Don't disturb a different account.
 finishing=true;
 clear(x);
 if(dialog.open)dialog.close();
 // The database has already deleted the user and cascaded all auth sessions.
 // Avoid waiting on the SDK signOut/auth-state callback (which can itself call getSession).
 // Clear only the deleted subject's project-scoped SDK storage, then reload after confirmation.
 try{
  const key='sb-pewwmmkxzpzdidszijmm-auth-token',saved=JSON.parse(localStorage.getItem(key)||'null');
  if(saved?.user?.id===x.uid)localStorage.removeItem(key);
  else if(saved?.user?.id&&saved.user.id!==x.uid){finishing=false;return;}
 }catch{}
 if(me()&&me()!==x.uid){finishing=false;return;}
 if(me()===x.uid){
  currentAuthUser=null;currentProfile=null;demoLoggedIn=false;demoRole='user';demoHasTeam=false;
  window.bklRegularConsent?.invalidate();window.bklMyRegistration?.sessionChanged();
  renderAccountState();renderTeamState();renderRoleState();renderAdminRole();renderBklTeamNotices();
 }
 const text=result.confirmationMail==='sent'
  ?'Dein Konto wurde endgültig gelöscht. Der Versanddienst hat die Bestätigungsmail angenommen.'
  :result.confirmationMail==='queued'
  ?'Dein Konto wurde endgültig gelöscht. Die Bestätigungsmail ist vorgemerkt; ihre Zustellung ist noch nicht bestätigt.'
  :'Dein Konto wurde endgültig gelöscht. Die Zustellung der Bestätigungsmail ist nicht bestätigt.';
 if(me()&&me()!==x.uid){finishing=false;return;}
 showPage('account');
 showModal('Konto gelöscht',text,[{label:'OK',action:()=>{modal.close();window.location.reload();}}]);
 finishing=false;
}
async function checkPending(x){
 if(!x||finishing||me()&&me()!==x.uid)return false;
 try{
  const r=await request({action:'status',requestId:x.requestId});
  if(r.status==='deleted'&&(!me()||me()===x.uid)){await finish(x,r);return true;}
 }catch{}
 return false;
}
function resetDialog(){
 ticket=null;password.value='';accepted.checked=false;status.textContent='';
 if(dialog.open&&!busy)dialog.close();
}
function refresh(){
 const uid=me();
 const configured=!!window.bklSupabase;
 const visible=!!uid&&configured&&demoLoggedIn;
 section.hidden=!visible;section.classList.toggle('hidden',!visible);
 if(uid!==subject){subject=uid;++generation;resetDialog();preview.textContent='';checkedPending=null;}
 open.disabled=busy||previewBusy||demoRole==='master'||demoRole==='orga';
 if(visible&&(demoRole==='master'||demoRole==='orga'))preview.textContent=message('admin_history');
 const x=pending();
 if(x&&(!uid||uid===x.uid)&&!busy&&!previewBusy&&checkedPending!==x.requestId){
  checkedPending=x.requestId;void checkPending(x);
 }
}
open.addEventListener('click',async()=>{
 if(!me()||open.disabled||busy||previewBusy)return;
 const uid=me(),gen=++generation;previewBusy=true;refresh();preview.textContent='Kontostatus wird geprüft …';
 try{
  const previous=pending();if(previous?.uid===uid&&await checkPending(previous))return;
  const ss=await currentSession(uid),result=await request({action:'preview'},ss.access_token);
  if(gen!==generation||me()!==uid||!id('profileDataPage')?.classList.contains('active-page'))return;
  if(result.allowed!==true||result.subject!==uid){preview.textContent=message(result.reason||'unavailable');return;}
  if(result.activeTeams===true){preview.textContent=message('linked_history');return;}
  ticket={uid,gen};form.reset();status.textContent='';preview.textContent='';
  if(previous?.uid===uid)status.textContent='Eine frühere Löschanfrage konnte nicht bestätigt werden. Bei erneuter Bestätigung wird dieselbe Anfrage geprüft.';
  dialog.showModal();
 }catch{if(gen===generation&&me()===uid)preview.textContent=message('unavailable');}
 finally{previewBusy=false;refresh();}
});
cancel.addEventListener('click',()=>{if(!busy){++generation;resetDialog();}});
dialog.addEventListener('cancel',e=>{if(busy)e.preventDefault();else{++generation;ticket=null;password.value='';}});
dialog.addEventListener('close',()=>{ticket=null;form.reset();});
form.addEventListener('submit',async e=>{
 e.preventDefault();
 if(busy||!dialog.open||!ticket||!accepted.checked||!password.value)return;
 const t=ticket,uid=t.uid;let secret=password.value;password.value='';
 busy=true;confirm.disabled=true;cancel.disabled=true;status.textContent='Dein Passwort wird geprüft …';
 let record=null;
 try{
  let fresh;
  try{fresh=await newPasswordSession(uid,secret);}catch{if(me()===uid)status.textContent=message('reauth');return;}finally{secret='';}
  if(me()!==uid||generation!==t.gen||ticket!==t)return;
  const ss=await currentSession(uid);
  const x=pending();
  if(x&&x.uid!==uid){status.textContent='Eine andere Anfrage ist in diesem Tab noch offen. Öffne dein Konto bitte in einem neuen Tab.';return;}
  record=x||{uid,requestId:crypto.randomUUID(),at:Date.now()};
  try{persist(record);}catch{status.textContent='Die Löschanfrage konnte nicht sicher gespeichert werden. Es wurde nichts gelöscht.';return;}
  status.textContent='Kontolöschung wird sicher verarbeitet …';
  let result;
  try{result=await request({action:'commit',accepted:true,allowActiveTeamImpact:false,requestId:record.requestId,reauthToken:fresh},ss.access_token);}
  catch{result={status:'unknown'};}
  fresh=null;
  if(result.status==='deleted'){await finish(record,result);return;}
  if(result.status==='not_deleted'){
   clear(record);if(me()===uid)status.textContent=message(result.reason||'not_deleted');return;
  }
  if(await checkPending(record))return;
  if(me()===uid){status.textContent='Das Ergebnis ist noch unklar. Es wird keine neue Löschanfrage erzeugt. Bitte prüfe den Kontostatus erneut.';}
 }catch{if(me()===uid)status.textContent=record?'Das Ergebnis ist unklar. Bitte prüfe den Kontostatus erneut.':'Die Verbindung konnte nicht bestätigt werden.';}
 finally{busy=false;confirm.disabled=false;cancel.disabled=false;refresh();}
});
window.bklOwnDeletion={refresh};
window.addEventListener('load',refresh);
refresh();
})();
