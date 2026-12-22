/* Persönliche BKL-Anmeldung: nur servergelesene Status, keine Änderungen. */
(()=>{
"use strict";
const el=id=>document.getElementById(id);
const permitted=new Set(["published","registration-open","registration-closed","running"]);
let detailVersion=0,tileVersion=0,lastUser=null;
const buttonText={
 "participation":"ZU TEILNAHME UND TEAM",
 "team":"MEIN TEAM ÖFFNEN",
 "participant-registration":"BESTÄTIGUNGEN AUSFÜLLEN",
 "profile-data":"PERSÖNLICHE DATEN ÖFFNEN",
 "account":"ZUM KONTO"
};
function events(){
 const test=isOrganizerRole();
 return (window.BKL_EVENT_CACHE||[]).filter(e=>e?._dbId&&(e.type==="test")===test&&
   (permitted.has(e.status)||(test&&e.status==="completed"))).sort((a,b)=>{
    const aClosed=a.status==="completed",bClosed=b.status==="completed";
    return Number(aClosed)-Number(bClosed)||String(a.date||"").localeCompare(String(b.date||""));
   });
}
function defaultEvent(list){
 const current=isOrganizerRole()?null:publicEvent()?._dbId;
 return list.find(e=>e._dbId===current)||list[0]||null;
}
function state(label,detail,tone="info",action=null){return {label,detail,tone,action};}
function interpret(data){
 switch(data?.access){
  case "profile_missing":return state("Persönliche Daten fehlen","Ergänze deine persönlichen Daten, damit deine Teilnahme geprüft werden kann.","pending","profile-data");
  case "disabled":return state("Konto gesperrt","Mit diesem Konto ist derzeit keine Teilnahme möglich.","alert");
  case "underage":return state("Nicht teilnahmeberechtigt","Du erreichst das Mindestalter von "+data.min_age+" Jahren am Veranstaltungstag nicht.","alert");
  case "role_ineligible":return state("Teilnahme nicht verfügbar","Orga-Konten nehmen nur an privaten Probeläufen teil.","info");
  case "ok":break;
  default:return state("Status nicht verfügbar","Für diese Veranstaltung kann gerade kein persönlicher Teilnahmestatus angezeigt werden.");
 }
 const next=data.registration_open?"participation":null;
 const confirmedCopy=data.accepted_previous_rules===true?"Dein Team bleibt bestätigt. Informative Regeländerungen benötigen keine erneute Zustimmung; dein bisheriger Nachweis bleibt erhalten.":"Deine persönlichen Bestätigungen sind vollständig und die Teilnahme deines Teams ist bestätigt.";
 if(data.membership==="removed")return state("Nicht mehr im Team","Deine bisherige Teamzuordnung wurde beendet.","alert",next);
 if(data.team_status==="withdrawn")return state("Zurückgezogen","Dieses Team nimmt mit dieser Anmeldung nicht teil.","alert",next);
 if(data.membership==="invited")return state("Teameinladung offen","Nimm die Einladung unter „Konto“ an, wenn du dem Team beitreten möchtest.","pending","account");
 if(data.membership==="requested")return state("Beitrittsanfrage offen","Der Teamkapitän hat deine Anfrage noch nicht bestätigt.","pending");
 if(data.membership!=="active")return state("Noch keinem Team zugeordnet","Für deine Teilnahme brauchst du ein Team."+(!data.registration_open?" Die Anmeldung ist derzeit nicht geöffnet.":""),"pending",next);
 if(data.documents_state==="outdated"&&['forming','submitted','payment_open','participation_confirmed'].includes(data.team_status)){
  return state("Unterlagen erneut bestätigen","Mindestens eine Fassung hat sich geändert. Prüfe bitte die aktuellen Teilnahmeunterlagen.","pending",
   data.renewal_allowed===true?"renew-participant-registration":data.registration_open?"participant-registration":null);
 }
 if(data.documents_state==="documents_unavailable"&&['forming','submitted','payment_open','participation_confirmed'].includes(data.team_status))
  return state("Teilnahmeunterlagen noch nicht vollständig","Deine Bestätigungen können geprüft werden, sobald alle Unterlagen hinterlegt sind.","pending");
 if(data.team_status==="review_required")return state("Erneute Prüfung erforderlich","Die Orga muss eure Anmeldung erneut prüfen.","pending","team");
 if(!data.consents_complete)return state("Bestätigungen fehlen","Deine persönlichen Pflichtbestätigungen sind noch nicht vollständig.","pending",data.registration_open?"participant-registration":null);
 switch(data.team_status){
  case "forming":return state("Team noch nicht eingereicht","Der Teamkapitän reicht die Anmeldung für das Team ein.","pending","team");
  case "submitted":return state("In Prüfung","Eure Teamanmeldung ist eingereicht. Die Teilnahme ist noch nicht bestätigt.","pending","team");
  case "payment_open":return state("Startgeld offen","Die Teilnahme ist noch nicht bestätigt.","pending","team");
  case "payment_confirmed":return state("Startgeld eingegangen","Die Zahlung ist verbucht. Die Teilnahme ist noch nicht als bestätigt gespeichert.","pending","team");
  case "participation_confirmed":return state("Anmeldung bestätigt",confirmedCopy,"ok","team");
  default:return state("Status nicht verfügbar","Der Teilnahmestatus ist momentan nicht eindeutig.");
 }
}
const missing=()=>state("Kein BKL verfügbar",isOrganizerRole()?"Derzeit ist kein Probelauf verfügbar.":"Derzeit gibt es keinen aktuellen BKL, für den du einen Anmeldestatus abrufen kannst.");
const couldNotLoad=()=>state("Status nicht abrufbar","Deine Daten konnten gerade nicht geladen werden. Versuch es mit „Status aktualisieren“ erneut.","alert");
function render(view,data=null,onRenew=null){
 el("bklRegistrationHeadline").textContent=view.label;
 el("bklRegistrationDetail").textContent=view.detail;
 el("bklRegistrationResult").dataset.tone=view.tone;
 const valid=data?.access==="ok";
 el("bklRegistrationFacts").hidden=!valid;
 el("bklRegistrationTeam").textContent=valid?(data.team_name||"Kein Team"):"";
 el("bklRegistrationConsents").textContent=valid?(data.consents_complete?"Vollständig":"Noch offen"):"";
 const next=el("bklRegistrationNext");
 next.hidden=!view.action||isOrganizerRole()&&view.action!=="account"&&view.action!=="profile-data";
 next.onclick=null;
 if(view.action==="renew-participant-registration"&&!next.hidden){
   delete next.dataset.page;
   next.textContent="UNTERLAGEN ERNEUT BESTÄTIGEN";
   next.hidden=!onRenew||!window.bklRegularConsent?.openRenewal;
   next.onclick=next.hidden?null:()=>void onRenew();
 }else if(!next.hidden){
   next.dataset.page=view.action;
   next.textContent=buttonText[view.action]||"WEITER";
 }else {delete next.dataset.page;next.textContent="";}
}
function read(ev){
 if(!window.bklSupabase)throw Error("Nicht verbunden");
 return window.bklSupabase.rpc("bkl_my_registration_status",{p_event_id:ev._dbId}).then(({data,error})=>{
  if(error||!data)throw error||Error("Status fehlt");
  return data;
 });
}
function sessionChanged(){
 const user=currentAuthUser?.id||null;
 if(user===lastUser)return;
 lastUser=user;detailVersion++;tileVersion++;
 el("bklRegistrationTileStatus").textContent="Teilnahmestatus ansehen";
 if(el("bklMyRegistrationPage").classList.contains("active-page")){
  render(state("Status wird geladen …",""));
  if(!user)showPage("account");
 }
}
async function refreshTile(){
 sessionChanged();
 const user=currentAuthUser?.id;
 if(!demoLoggedIn||!user)return;
 const request=++tileVersion, ev=defaultEvent(events());
 const current=()=>request===tileVersion&&currentAuthUser?.id===user&&defaultEvent(events())?._dbId===ev?._dbId;
 if(!ev){el("bklRegistrationTileStatus").textContent=missing().label;return;}
 try{const data=await read(ev);if(current())el("bklRegistrationTileStatus").textContent=interpret(data).label;}
 catch{if(current())el("bklRegistrationTileStatus").textContent=couldNotLoad().label;}
}
async function open(keepSelection=false){
 sessionChanged();
 const user=currentAuthUser?.id;
 const request=++detailVersion;
 if(!demoLoggedIn||!user){showPage("account");return;}
 const list=events(), select=el("bklRegistrationEvent"), previous=select.value;
 const ev=(keepSelection?list.find(e=>e._dbId===previous):null)||defaultEvent(list);
 select.replaceChildren(...list.map(e=>new Option(e.name||"BKL",e._dbId)));
 if(ev)select.value=ev._dbId;
 el("bklRegistrationEventChoice").hidden=!list.length;
 select.disabled=list.length<2;
 if(!ev){render(missing());return;}
 render(state("Status wird geladen …",""));
 const current=()=>request===detailVersion&&currentAuthUser?.id===user&&select.value===ev._dbId&&events().some(e=>e._dbId===ev._dbId);
 try{
  const data=await read(ev);
  if(current()){
   const view=interpret(data);
   render(view,data,async()=>{
     if(!current()||!el("bklMyRegistrationPage").classList.contains("active-page"))return;
     await window.bklRegularConsent?.openRenewal(ev._dbId,user,()=>current()&&el("bklMyRegistrationPage").classList.contains("active-page"));
   });
   if(defaultEvent(events())?._dbId===ev._dbId)el("bklRegistrationTileStatus").textContent=view.label;
  }
 }catch{if(current())render(couldNotLoad());}
}
el("bklRegistrationEvent").onchange=()=>void open(true);
el("bklRegistrationReload").onclick=()=>void open(true);
document.addEventListener("visibilitychange",()=>{
 if(document.hidden)return;
 if(el("bklMyRegistrationPage").classList.contains("active-page"))void open(true);
 else if(el("accountPage").classList.contains("active-page"))void refreshTile();
});
window.bklMyRegistration={open,refreshTile,sessionChanged};
})();
