
// V0.9.5.1 – Sync-, Streckenkarten- und Modal-Korrekturen.
let countdownTimer=null;
// V0.9.9.6b: Veranstaltungszustand vor sämtlichen Initialisierungsaufrufen deklarieren.
const EVENT_STORAGE_KEY="bkl-v081-event";
// The old client persisted complete event and bonus JSON on shared devices.
// Stop storing event secrets in browser storage, including for Orga.
for(const key of [EVENT_STORAGE_KEY,"bkl-v086-bonus"]){try{localStorage.removeItem(key);}catch(_){}}
let eventAccessGeneration=0;
function clearPrivilegedEventMemory(){
 window.bklTeamPhoto?.clear();
 window.bklMasterPhotos?.clear();
 ++eventAccessGeneration;
 window.BKL_EVENT_CACHE=[];
 adminEventList=[];galleryEvents=[];eventData=null;
 routeDraft=null;routeData={checkpoints:[],target:null};mapData=defaultMapData();
 bonusData={stations:[],noBonus:false};privateLiveEvent=null;
 ++routeQrViewGeneration;
 for(const id of ["qrContent","bonusQrContent","bonusList","cpList","setupMapMarkers","setupMapCpEditor","mapMarkers","mapCpEditor","adminEventCards","adminSelectedEventBar","adminTestEventCards"]){
   $(id)?.replaceChildren();
 }
 $("qrView")?.classList.add("hidden");$("bonusQrView")?.classList.add("hidden");
 try{localStorage.removeItem(EVENT_STORAGE_KEY);localStorage.removeItem("bkl-v086-bonus");}catch(_){}
}
function bklPublicEventMetadata(eventId=null){
 return window.bklSupabase.rpc("bkl_public_event_metadata",{p_event_id:eventId});
}
const defaultEventData={
  type:"regular", status:"draft", name:"", shortName:"",
  date:"", startTime:"14:00", location:"", navTarget:"", distance:"5.0",
  regOpen:"", regClose:"", teamLimit:50, minAge:18,
  fee:10, feeMode:"person", paypal:"", payCash:true, payPaypal:true,
  description:""
};
let eventData=null;


const $ = (id) => document.getElementById(id);
const pad = (n, len=2) => String(n).padStart(len, "0");

// Safely escape dynamic text before inserting it into HTML templates.
function escapeHtml(value){
  return String(value ?? "")
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&#039;");
}

function eventDateObject(ev){
  if(!ev?.date || !ev?.startTime) return null;
  const d=new Date(`${ev.date}T${ev.startTime}:00`);
  return Number.isNaN(d.getTime()) ? null : d;
}
function formatEventDate(ev,withTime=true){
  const d=eventDateObject(ev);
  if(!d) return "––";
  const date=d.toLocaleDateString("de-DE",{day:"2-digit",month:"2-digit",year:"numeric"});
  return withTime ? `${date} · ${ev.startTime} Uhr` : date;
}
function publicEvent(){
  const all=Array.isArray(window.BKL_EVENT_CACHE)?window.BKL_EVENT_CACHE:[];
  const active=["published","registration-open","registration-closed","running"];
  const regular=all.filter(e=>e&&e.type!=="test"&&active.includes(e.status));
  const running=regular.find(e=>e.status==="running");
  if(running)return running;
  const now=new Date();
  // A missed/admin-delayed start must not make today's BKL disappear.
  const polchDay=new Intl.DateTimeFormat("sv-SE",{timeZone:"Europe/Berlin",year:"numeric",month:"2-digit",day:"2-digit"}).format(now);
  return regular.filter(e=>{const d=eventDateObject(e);return d&&(e.date===polchDay||e.date>polchDay);})
    .sort((a,b)=>eventDateObject(a)-eventDateObject(b))[0]||null;
}
function clearCountdown(){
  if($("eventDate")) $("eventDate").textContent="––";
  if($("days")) $("days").textContent="---";
  if($("hours")) $("hours").textContent="--";
  if($("minutes")) $("minutes").textContent="--";
  if($("seconds")) $("seconds").textContent="--";
  if($("eventState")) $("eventState").textContent="DERZEIT KEIN BKL ANGELEGT";
}
function updateCountdown(){
  const ev=publicEvent();
  const eventDate=eventDateObject(ev);
  if(!ev || !eventDate){ clearCountdown(); return; }

  const now=new Date(), diff=eventDate-now;
  if($("eventDate")) $("eventDate").textContent=formatEventDate(ev).toUpperCase();

  if(diff>0){
    const totalSec=Math.floor(diff/1000);
    $("days").textContent=pad(Math.floor(totalSec/86400),3);
    $("hours").textContent=pad(Math.floor((totalSec%86400)/3600));
    $("minutes").textContent=pad(Math.floor((totalSec%3600)/60));
    $("seconds").textContent=pad(totalSec%60);
    const prefix=ev.type==="test" ? "🧪 TESTVERANSTALTUNG" : ev.name;
    $("eventState").textContent=diff<86400000 ? `${prefix} – HEUTE!` :
      diff<604800000 ? `${prefix} – ENDSPURT` : `${prefix} – DER COUNTDOWN LÄUFT`;
  }else if(ev.status==="running"){
    $("days").textContent="BKL"; $("hours").textContent="LÄ"; $("minutes").textContent="UF"; $("seconds").textContent="T";
    $("eventState").textContent=`${ev.name} – LIVE VERFOLGEN`;
  }else{
    $("days").textContent="000"; $("hours").textContent="00"; $("minutes").textContent="00"; $("seconds").textContent="00";
    $("eventState").textContent=`${ev.name} – STARTZEIT ERREICHT`;
  }
}
const drawer = $("drawer");
const scrim = $("scrim");
function openMenu(){ drawer.classList.add("open"); scrim.classList.add("show"); drawer.setAttribute("aria-hidden","false"); }
function closeMenu(){ drawer.classList.remove("open"); scrim.classList.remove("show"); drawer.setAttribute("aria-hidden","true"); }
$("menuBtn").addEventListener("click",openMenu);
$("closeMenuBtn").addEventListener("click",closeMenu);
scrim.addEventListener("click",closeMenu);

const modal = $("modal");
let bklApprovedMapKey="";

function showPage(page){
  if(window.bklPasswordRecovery?.pending())page="password-recovery";
  if(page!=="team")window.bklTeamPhoto?.clear(false);
  if(page!=="admin")window.bklMasterPhotos?.clear();
  if(page!=="current-event"&&bklApprovedMapKey){bklApprovedMapKey="";bklRenderStartMap(publicEvent());}
  if(page!=="participant-registration")window.bklRegularConsent?.invalidate();
  if(page!=="admin"){window.bklAuditAdmin?.hide();window.bklOrgaTeams?.hide();}
  document.querySelectorAll(".page").forEach(el=>el.classList.remove("active-page"));
  let target = $("homePage");
  if(page === "events") target = $("eventsPage");
  if(page === "current-event") target = $("eventDetailPage");
  if(page === "account") target = $("accountPage");
  if(page === "live") target = $("publicLivePage");
  if(page === "profile-data") target = $("profileDataPage");
  if(page === "my-registration") target = $("bklMyRegistrationPage");
  if(page === "participation") target = $("participationPage");
  if(page === "team") target = $("teamPage");
  if(page === "register") target = $("registerPage");
  if(page === "forgot-password") target = $("forgotPasswordPage");
  if(page === "password-recovery") target = $("passwordRecoveryPage");
  if(page === "participant-registration") target = $("participantRegistrationPage");
  if(page === "admin") target = $("adminPage");
  if(page === "admin") setTimeout(loadAdminEventManager,0);
  if(page === "admin-approval") target = $("adminApprovalPage");
  if(page === "gallery") target = $("galleryPage");
  if(page === "scanner") target = $("scannerPage");
  if(page === "gallery-moderation") target = $("galleryModerationPage");
  target.classList.add("active-page");
  if(page==="participation")void updatePublicRegistration();
  if(page==="account"||page==="profile-data")void window.bklProfilePhoto?.refresh(true);
  if(page==="current-event")bklRenderStartMap(publicEvent());
  window.scrollTo({top:0, behavior:"smooth"});
  document.querySelectorAll(".bottom-nav button").forEach(b=>b.classList.remove("active"));
  if(page === "home"){ const b=document.querySelector('.bottom-nav [data-page="home"]'); if(b)b.classList.add("active"); }
  if(page === "account"){ const b=document.querySelector('.bottom-nav [data-page="account"]'); if(b)b.classList.add("active"); }
}

const pageNames = {
  home:"Startseite",
  events:"Veranstaltungen",
  "current-event":"BKL 2027 – Veranstaltungsseite",
  signup:"Anmeldung",
  team:"Mein Team",
  live:"Live-Karte",
  scanner:"QR-Scanner",
  results:"Ergebnisse & Rangliste",
  gallery:"Galerie",
  news:"News",
  sponsors:"Sponsoren",
  legal:"Rechtliches & Dokumente",
  contact:"Kontakt",
  account:"Mein Konto",
  impressum:"Impressum",
  privacy:"Datenschutz",
  agb:"AGB",
  terms:"Teilnahmebedingungen",
  "past-event":"BKL 2026 – Archiv",
  "share-event":"Veranstaltung teilen",
  "route-to-start":"Route zum Startpunkt",
  "forgot-password":"Passwort vergessen",
  "my-registration":"Meine Anmeldung",
  "profile-data":"Persönliche Daten",
  "create-team":"Neues Team gründen",
  "join-team-code":"Team per Code beitreten",
  "team-search":"Team suchen",
  "share-team-code":"Einladung teilen",
  "participant-submit":"Teilnehmeranmeldung abschließen"
};


const BKL_SHARE_ROOT="https://s44sfh9hr7-wq.github.io/BKL-App/";
const bklPublicEventId=v=>typeof v==="string"&&/^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i.test(v);
function bklPublicShareUrl(ev){
 if(!ev||ev.type!=="regular"||!["published","registration-open","registration-closed","running"].includes(ev.status)||!bklPublicEventId(ev._dbId))return null;
 const url=new URL(BKL_SHARE_ROOT);url.searchParams.set("veranstaltung",ev._dbId);return url.href;
}
async function shareBklEvent(){
 const ev=publicEvent(),url=bklPublicShareUrl(ev);
 if(!url){showModal("Keine Veranstaltung","Es ist kein aktueller öffentlicher BKL zum Teilen verfügbar.",[{label:"OK"}]);return;}
 const title=String(ev.name||"Bierkistenlauf Polch");
 const text=[title,formatEventDate(ev),ev.location].filter(x=>x&&x!=="––").join(" · ");
 if(typeof navigator.share==="function"){
  try{await navigator.share({title,text,url});return;}catch(e){if(e?.name==="AbortError")return;}
 }
 showModal("Veranstaltung teilen",text+"\n"+url,[{label:"LINK KOPIEREN",action:async()=>{
   try{await navigator.clipboard.writeText(url);modal.close();showModal("Link kopiert","Der Veranstaltungslink wurde kopiert.",[{label:"OK"}]);}
   catch{modal.close();showModal("Veranstaltungslink",url,[{label:"SCHLIESSEN"}]);}
 }},{label:"SCHLIESSEN"}]);
}
function handleIncomingSharedEvent(){
 const url=new URL(location.href),id=url.searchParams.get("veranstaltung");
 if(!id||url.searchParams.has("scan")||url.searchParams.has("code")||url.hash.includes("access_token")||url.hash.includes("type=recovery")||modal.open)return;
 url.searchParams.delete("veranstaltung");
 history.replaceState({},document.title,url.pathname+url.search+url.hash);
 const current=publicEvent();
 if(bklPublicEventId(id)&&bklPublicShareUrl(current)&&current._dbId.toLowerCase()===id.toLowerCase()){showPage("current-event");return;}
 showPage("events");
 showModal("Veranstaltung nicht aktuell","Dieser BKL ist derzeit nicht als aktuelle öffentliche Veranstaltung verfügbar. In der Veranstaltungsübersicht findest du den aktuellen BKL und die bisherigen Veranstaltungen.",[{label:"OK"}]);
}

function showModal(title,text,actions=[]){
  $("modalTitle").textContent=title;
  $("modalText").textContent=text;
  const holder=$("modalActions");
  holder.innerHTML="";
  actions.forEach((a,i)=>{
    const b=document.createElement("button");
    b.textContent=a.label;
    b.className=i===0?"primary":"secondary";
    b.onclick=()=>{ if(a.action) a.action(); else modal.close(); };
    holder.appendChild(b);
  });
  modal.showModal();
}
$("modalClose").addEventListener("click",()=>modal.close());

document.addEventListener("click",(e)=>{
  const target=e.target.closest("[data-page]");
  if(!target) return;
  closeMenu();
  const page=target.dataset.page;

  // Real prototype pages
  if(page==="home"){ showPage("home"); return; }
  if(page==="events"){ showPage("events"); if(isOrganizerRole())void loadAdminEventManager(); return; }
  if(page==="current-event"){ showPage("current-event"); return; }
  if(page==="share-event"){ void shareBklEvent(); return; }
  if(page==="account"){ showPage("account"); void refreshBklTeamNotices(); void window.bklMyRegistration?.refreshTile(); return; }
  if(page==="register"){ showPage("register"); return; }
  if(page==="forgot-password"){ $("recoveryEmail").value=$("loginEmail")?.value?.trim()||""; showPage("forgot-password"); return; }
  if(page==="admin"){
    if(!demoLoggedIn || !["orga","master"].includes(demoRole)){
      showModal("Keine Berechtigung","Der BKL-Administrationsbereich ist ausschließlich für Orga-Team-Mitglieder und Master-Admins sichtbar.",[{label:"OK"}]);
      return;
    }
    // Navigation darf niemals von der nachgelagerten Aufbaumatrix blockiert werden.
    showPage("admin");
    try{
      renderAdminRole();
    }catch(err){
      console.error("Admin-Aufbaumatrix:",err);
    }
    return;
  }
  if(page==="admin-approval"){
    if(!demoLoggedIn || !["orga","master"].includes(demoRole)){
      showModal("Keine Berechtigung","Diese Funktion ist nur für das BKL-Orga-Team verfügbar.",[{label:"OK"}]);
      return;
    }
    if(eventData?.type==="test"&&eventData?._dbId){void openBklRehearsalTeams(eventData._dbId);return;}
    if(!$("adminPage")?.classList.contains("active-page"))showPage("admin");
    closeAdminPanels();
    void openPaymentAdmin();
    return;
  }
  if(page==="gallery"){ if(!window.BKLArchiveOpening)window.BKLArchiveGalleryEventId=null; showPage("gallery"); setTimeout(renderGallery,0); return; }
  if(page==="gallery-moderation"){
    if(!demoLoggedIn || !["orga","master"].includes(demoRole)){
      showModal("Keine Berechtigung","Die Galerie-Freigabe ist nur für das BKL-Orga-Team verfügbar.",[{label:"OK"}]);
      return;
    }
    openGalleryModeration(); return;
  }

  // "Jetzt anmelden": first account/login, then participation.
  if(page==="signup"){
    startBklHymn();
    if(!demoLoggedIn){
      showPage("account");
      showModal("Zuerst BKL-Konto",
        "Für die aktive Anmeldung brauchst du zunächst ein BKL-Konto. Erstelle ein Konto oder melde dich an. Danach kannst du ein Team gründen, beitreten oder suchen.",
        [{label:"ZU MEINEM KONTO"}]);
    } else if(!publicParticipantAgeEligible()){
      showPage("account");
      showModal("Teilnahme nicht freigeschaltet",
        "Dein Konto kann die Zuschauerfunktionen nutzen. Die aktive Teilnahme ist aufgrund der Altersgrenze für diesen BKL nicht freigeschaltet.",
        [{label:"OK"}]);
    } else {
      showPage("participation");
      void refreshBklTeamNotices();
    }
    return;
  }

  if(page==="participation"){
    if(demoLoggedIn && isOrganizerRole()){
      showModal("Teilnahme nicht möglich",
        "Als Mitglied des BKL-Orga-Teams sind Sie nicht berechtigt, aktiv am Bierkistenlauf teilzunehmen. Um als Teilnehmer anzutreten, muss Ihrem Konto zuvor die Orga-Team-Berechtigung entzogen werden.",
        [{label:"OK"}]);
      return;
    }
    if(!demoLoggedIn){ showPage("account"); return; }
    if(!publicParticipantAgeEligible()){
      showModal("Teilnahme nicht möglich",
        "Für dieses Konto sind Team- und Teilnehmerfunktionen aufgrund der Altersprüfung gesperrt.",
        [{label:"OK"}]);
      return;
    }
    showPage("participation");
    void refreshBklTeamNotices();
    return;
  }

  if(page==="team"){
    if(demoLoggedIn && isOrganizerRole()){
      showModal("Teilnahme nicht möglich",
        "Als Mitglied des BKL-Orga-Teams sind Sie nicht berechtigt, aktiv am Bierkistenlauf teilzunehmen. Um als Teilnehmer anzutreten, muss Ihrem Konto zuvor die Orga-Team-Berechtigung entzogen werden.",
        [{label:"OK"}]);
      return;
    }
    if(!demoLoggedIn){ showPage("account"); return; }
    if(!publicParticipantAgeEligible()){
      showModal("Teamfunktion gesperrt",
        "Für dieses Konto sind Teamfunktionen aufgrund der Altersprüfung nicht verfügbar.",
        [{label:"OK"}]);
      return;
    }
    showPage("team");
    refreshRealTeam();
    return;
  }

  if(page==="participant-registration"){
    if(demoLoggedIn && isOrganizerRole()){
      showModal("Teilnahme nicht möglich",
        "Als Mitglied des BKL-Orga-Teams sind Sie nicht berechtigt, aktiv am Bierkistenlauf teilzunehmen. Um als Teilnehmer anzutreten, muss Ihrem Konto zuvor die Orga-Team-Berechtigung entzogen werden.",
        [{label:"OK"}]);
      return;
    }
    if(!demoLoggedIn){ showPage("account"); return; }
    if(!publicParticipantAgeEligible()){
      showModal("Teilnehmeranmeldung gesperrt",
        "Das für diese Veranstaltung eingestellte Mindestalter wird am Veranstaltungstag nicht erreicht.",
        [{label:"OK"}]);
      return;
    }
    showPage("participant-registration");
    fillParticipantProfile();
    window.bklRegularConsent?.refresh(true);
    return;
  }

  if(page==="my-registration") {
    if(!demoLoggedIn||!currentAuthUser){showPage("account");return;}
    showPage("my-registration");
    void window.bklMyRegistration?.open();
    return;
  }
  if(page==="live"){ openPublicLive(); return; }
  if(page==="profile-data"){ openPersonalProfile(); return; }
  // Protected future functions
  const protection=target.dataset.protected;
  if(protection==="registered"){
    if(demoLoggedIn){
      showModal("Live-Karte",
        "Die Live-Karte steht während eines laufenden BKL zur Verfügung.",
        [{label:"OK"}]);
    } else {
      showModal("Anmeldung erforderlich",
        "Erstelle ein kostenloses BKL-Konto oder melde dich an, um die Live-Karte zu nutzen.",
        [{label:"ZU MEINEM KONTO", action:()=>{ modal.close(); showPage("account"); }},{label:"ABBRECHEN"}]);
    }
  } else if(protection==="participant"){
    if(!demoLoggedIn){showModal("Anmeldung erforderlich","Bitte melde dich an, um den QR-Scanner zu benutzen.",[{label:"OK"}]);return;}
    showPage("scanner");
    openBklScanner();
  } else {
    showModal(pageNames[page] || "BKL",
      "Diese Funktion ist hier nicht verfügbar.",
      [{label:"OK"}]);
  }
});


function publicParticipantAgeEligible(){
  const ev=publicEvent(),birth=currentProfile?.date_of_birth,day=ev?.date;
  if(!/^\d{4}-\d{2}-\d{2}$/.test(birth||"")||!/^\d{4}-\d{2}-\d{2}$/.test(day||""))return true;
  const min=Number(ev.minAge||18),age=ageOnDate(new Date(birth+"T12:00:00"),new Date(day+"T12:00:00"));
  return !Number.isFinite(age)||!Number.isFinite(min)||age>=min;
}
let demoLoggedIn=false,demoHasTeam=false,demoRole="user";
let currentAuthUser=null,currentProfile=null;

async function loadOwnProfile(){

  if(!window.bklSupabase || !currentAuthUser){
    currentProfile=null;
    return;
  }

  const {data,error}=await window.bklSupabase.from("profiles").select("*").eq("id",currentAuthUser.id).maybeSingle();
  if(error){
    console.error("Profil konnte nicht geladen werden:",error);
    currentProfile=null;
  }else{
    currentProfile=data||null;
  }

  demoRole="user";

  const {data:masterResult,error:masterError}=await window.bklSupabase.rpc("is_master");

  const masterValue=Array.isArray(masterResult) ? masterResult[0] : masterResult;
  const isMaster =
    masterValue === true || masterValue === "true" ||
    masterValue === 1 || masterValue === "1" ||
    (masterValue && typeof masterValue==="object" &&
      Object.values(masterValue).some(v=>v===true || v==="true" || v===1 || v==="1"));

  if(masterError) console.error("Masterstatus konnte nicht geladen werden:",masterError);

  if(isMaster){
    demoRole="master";
  }else{
    const {data:adminResult,error:adminError}=await window.bklSupabase.rpc("is_admin");
    if(adminError) console.error("Orgastatus konnte nicht geladen werden:",adminError);
    const isAdmin=adminResult===true||adminResult==="true"||adminResult===1||adminResult==="1"||
      (adminResult&&typeof adminResult==="object"&&Object.values(adminResult).some(v=>v===true||v==="true"));
    if(isAdmin) demoRole="orga";
  }


}
async function syncAuthState(){
  if(!window.bklSupabase) return;
  const {data:{session}}=await window.bklSupabase.auth.getSession();
  if(currentAuthUser?.id!==session?.user?.id){
    clearPrivilegedEventMemory();
    demoRole="user";
    window.bklRegularConsent?.invalidate();
  }
  const wasOrganizer=isOrganizerRole();
  currentAuthUser=session?.user||null;
  demoLoggedIn=!!currentAuthUser;
  window.bklProfilePhoto?.sessionChanged();
  renderBklTeamNotices();
  window.bklMyRegistration?.sessionChanged();
  if(demoLoggedIn) await loadOwnProfile(); else {currentProfile=null;demoRole="user";demoHasTeam=false;}
  if(wasOrganizer&&!isOrganizerRole())clearPrivilegedEventMemory();
  if(demoLoggedIn && currentProfile?.account_locked){
    const reason=currentProfile?.lock_reason||"Dieses Konto wurde durch einen Master-Admin gesperrt.";
    await window.bklSupabase.auth.signOut();
    clearPrivilegedEventMemory();
    currentAuthUser=null; currentProfile=null; demoLoggedIn=false; demoRole="user";
    window.bklProfilePhoto?.sessionChanged();
    renderBklTeamNotices();
    showModal("Konto gesperrt",reason,[{label:"OK"}]);
  }
  await loadSharedEventData();
  if(typeof loadMap==="function") loadMap();
  const identity=$("accountIdentity");
  if(identity) identity.textContent=currentProfile?.alias ? `${currentProfile.alias} · ${currentAuthUser.email||""}` : (currentAuthUser?.email||"");
  renderAccountState(); renderTeamState(); renderRoleState(); renderAdminRole(); renderPublicEventUI(); if(demoLoggedIn&&!isOrganizerRole())void refreshRealTeam();else void refreshBklTeamNotices(); void window.bklMyRegistration?.refreshTile(); handleIncomingSharedEvent(); await handleIncomingQr(); await resumePendingBklScan();
}

function renderAccountState(){
  window.bklOwnDeletion?.refresh();
  void window.bklProfilePhoto?.refresh();
  const a=$("accountLoggedOut"),b=$("accountLoggedIn");
  if(!a||!b)return;
  a.classList.toggle("hidden",demoLoggedIn);
  b.classList.toggle("hidden",!demoLoggedIn);

  const p=$("participateAccountBtn"), t=$("myTeamAccountBtn"), hint=$("participateAccountHint");
  if(p){
    p.disabled = demoLoggedIn && !publicParticipantAgeEligible();
    if(hint) hint.textContent = publicParticipantAgeEligible() ? "Team gründen oder beitreten" : "Aufgrund der Altersprüfung gesperrt";
  }
  if(t) t.disabled = demoLoggedIn && !publicParticipantAgeEligible();


}
function renderTeamState(){
  const a=$("teamEmptyState"),b=$("teamDemoState");
  if(!a||!b)return;
  a.classList.toggle("hidden",demoHasTeam);
  b.classList.toggle("hidden",!demoHasTeam);
}

function isOrganizerRole(){ return demoRole==="orga" || demoRole==="master"; }

// Self-resignation controls; role is resolved by database membership, never client assertions.
let bklOrgaReleaseBusy=false;
function bklOwnOrgaIsCurrent(user){return !!user&&currentAuthUser?.id===user&&demoLoggedIn&&demoRole==="orga";}
function renderBklOrgaRelease(){
  const entry=$("accountAdminEntry");if(!entry)return;
  let btn=$("bklOwnOrgaReleaseBtn");
  if(!btn){
    btn=document.createElement("button");btn.type="button";btn.id="bklOwnOrgaReleaseBtn";btn.className="btn btn-outline full-btn";
    btn.textContent="ORGA-ROLLE FREIWILLIG ABGEBEN";entry.append(btn);btn.addEventListener("click",bklOwnOrgaRelease);
  }
  btn.hidden=!demoLoggedIn||demoRole!=="orga";btn.disabled=bklOrgaReleaseBusy||btn.hidden;
  if(currentAuthUser?.id&&sessionStorage.getItem("bkl-orga-release-complete")===currentAuthUser.id&&demoRole==="user"){
    sessionStorage.removeItem("bkl-orga-release-complete");
    showModal("Orga-Rolle abgegeben","Dein BKL-Konto bleibt bestehen. Du bist jetzt ein normales Mitglied.",[{label:"OK"}]);
  }
}
function bklOwnOrgaReleaseReload(user,complete){
  if(currentAuthUser?.id!==user)return;
  // Don't leave previously downloaded privileged event configuration in this browser.
  [EVENT_STORAGE_KEY,ADMIN_SELECTED_EVENT_KEY,RULES_KEY,BONUS_KEY,RACE_KEY].forEach(k=>{try{localStorage.removeItem(k);}catch(_){}});
  try{sessionStorage.removeItem("bklPendingScan");}catch(_){}
  demoRole="user";eventData=null;adminEventList=[];window.BKL_EVENT_CACHE=[];
  renderRoleState();showPage("account");
  if(complete)sessionStorage.setItem("bkl-orga-release-complete",user);
  location.reload();
}
async function bklOwnOrgaRelease(){
  const user=currentAuthUser?.id;if(bklOrgaReleaseBusy||!bklOwnOrgaIsCurrent(user)||!window.bklSupabase)return;
  bklOrgaReleaseBusy=true;renderBklOrgaRelease();
  let membership=null;
  try{
    const {data,error}=await window.bklSupabase.rpc("bkl_orga_self_release");if(error)throw error;
    if(!bklOwnOrgaIsCurrent(user))return;
    if(data?.subject!==user||!data?.allowed||!data.membership)throw new Error("Keine aktive Orga-Rolle");
    membership=data.membership;
    showModal("Orga-Rolle wirklich abgeben?","Du verlierst in allen Geräten den Zugriff auf den Orga-Bereich und private Test-BKL. Dein normales BKL-Konto und die bisherigen historischen Daten bleiben unverändert. Nur Master-Admins können dich erneut ins Orga-Team berufen.",[
      {label:"ABBRECHEN"}, {label:"ORGA-ROLLE ABGEBEN",action:async()=>{
        if(bklOrgaReleaseBusy||!bklOwnOrgaIsCurrent(user))return;
        bklOrgaReleaseBusy=true;renderBklOrgaRelease();modal.close();
        try{
          const {data:result,error}=await window.bklSupabase.rpc("bkl_orga_self_release",{p_membership:membership});if(error)throw error;
          if(currentAuthUser?.id!==user)return;
          if(result?.subject!==user||result?.released!==true)throw new Error("Keine bestätigte Rückmeldung.");
          bklOwnOrgaReleaseReload(user,true);
        }catch(e){if(currentAuthUser?.id===user){showModal("Orga-Status bitte prüfen","Die Abgabe konnte nicht bestätigt werden. Bitte lade deinen Kontostatus erneut. "+e.message,[{label:"KONTOSTATUS NEU LADEN",action:()=>bklOwnOrgaReleaseReload(user,false)}]);}}
        finally{bklOrgaReleaseBusy=false;renderBklOrgaRelease();}
      }}
    ]);
  }catch(e){if(currentAuthUser?.id===user)showModal("Orga-Rolle nicht abgabefähig",e.message,[{label:"OK"}]);}
  finally{bklOrgaReleaseBusy=false;renderBklOrgaRelease();}
}
// Other existing sessions cannot perform privileged DB actions after membership changes.
// Refresh a foreground stale Orga view, without refreshing Auth inside an Auth callback.
let bklOrgaRoleCheck=false;
async function bklRefreshOrgaRole(){
  const user=currentAuthUser?.id;
  if(bklOrgaRoleCheck||!bklOwnOrgaIsCurrent(user)||document.hidden||!window.bklSupabase)return;
  bklOrgaRoleCheck=true;
  try{
    const {data,error}=await window.bklSupabase.rpc("is_admin");
    if(!error&&bklOwnOrgaIsCurrent(user)&&data===false)bklOwnOrgaReleaseReload(user,false);
  }catch(_){}finally{bklOrgaRoleCheck=false;}
}
window.addEventListener("focus",()=>void bklRefreshOrgaRole());
document.addEventListener("visibilitychange",()=>{if(!document.hidden)void bklRefreshOrgaRole();});
setInterval(()=>void bklRefreshOrgaRole(),30000);

function renderRoleState(){
  renderBklOrgaRelease();
  const adminEntry=$("accountAdminEntry"), drawerEntry=$("drawerAdminEntry");
  const allowed=demoLoggedIn && isOrganizerRole();
  if(adminEntry) adminEntry.classList.toggle("hidden",!allowed);
  if(drawerEntry) drawerEntry.classList.toggle("hidden",!allowed);

  document.querySelectorAll(".role-switch").forEach(btn=>{
    btn.classList.toggle("active",btn.dataset.demoRole===demoRole);
  });

  const p=$("participateAccountBtn"), t=$("myTeamAccountBtn"), hint=$("participateAccountHint");
  if(demoLoggedIn && isOrganizerRole()){
    if(p) p.disabled=true;
    if(t) t.disabled=true;
    if(hint) hint.textContent="Als Orga-Team-Mitglied nicht möglich";
  } else {
    renderAccountState();
  }
}


const ADMIN_SELECTED_EVENT_KEY="bkl-v0985-admin-selected-event";
let adminEventList=[];
async function loadAdminEventManager(){
 const host=$("adminEventCards"),viewer=currentAuthUser?.id,generation=eventAccessGeneration; if(!host||!viewer||!window.bklSupabase||!isOrganizerRole())return;
 const {data,error}=await window.bklSupabase.from("bkl_event_state").select("id,app_data,created_at,updated_at").order("created_at",{ascending:false});
 if(viewer!==currentAuthUser?.id||generation!==eventAccessGeneration||!isOrganizerRole())return;
 if(error){host.innerHTML=`<div class="empty-state"><p>${escapeHtml(error.message)}</p></div>`;return;}
 adminEventList=(data||[]).map(dbEventToApp).filter(Boolean).sort((a,b)=>String(b.date||"").localeCompare(String(a.date||"")));
 const selectedId=localStorage.getItem(ADMIN_SELECTED_EVENT_KEY);
 host.innerHTML=adminEventList.length?adminEventList.map(e=>`<article class="admin-event-choice ${e._dbId===selectedId?"selected":""}"><div><small>${e.type==="test"?"🧪 TESTVERANSTALTUNG":"REGULÄRER BKL"} · ${escapeHtml(statusLabel(e.status))}</small><h3>${escapeHtml(e.name||"Unbenannter BKL")}</h3><p>${e.date?new Date(e.date+"T12:00:00").toLocaleDateString("de-DE"):"Datum offen"}</p></div><button class="btn btn-outline" data-admin-select-event="${e._dbId}">${e._dbId===selectedId?"AKTIV VERWALTET":"VERWALTEN"}</button></article>`).join(""):'<div class="empty-state"><h3>NOCH KEIN BKL</h3><p>Lege die erste Veranstaltung an.</p></div>';
 host.querySelectorAll("[data-admin-select-event]").forEach(b=>b.addEventListener("click",()=>selectAdminEvent(b.dataset.adminSelectEvent)));
 renderAdminSelectedEventBar();
 renderPrivateRehearsalCards(adminEventList);
}
function selectAdminEvent(id){
 if(!currentAuthUser||!isOrganizerRole())return;
 const selected=adminEventList.find(e=>e._dbId===id);if(!selected)return;
 eventData={...selected};localStorage.setItem(ADMIN_SELECTED_EVENT_KEY,id);
 loadEventCheckpointConfig();
 try{loadEventBonusConfig();}catch(e){console.warn("Bonusstationen konnten nicht geladen werden:",e);bonusData={stations:[],noBonus:false};}
 closeAdminPanels();fillEventForm();syncEventOverview();syncAdminModuleVisibility();renderAdminSelectedEventBar();loadAdminEventManager();
}
function renderAdminSelectedEventBar(){
 const bar=$("adminSelectedEventBar"); if(!bar)return;
 const id=localStorage.getItem(ADMIN_SELECTED_EVENT_KEY), e=adminEventList.find(x=>x._dbId===id);
 if(!e){bar.classList.add("hidden");bar.innerHTML="";return;}
 bar.classList.remove("hidden");bar.innerHTML=`<div><small>AKTIV VERWALTET</small><strong>${escapeHtml(e.name||"BKL")}</strong></div><button id="adminChangeEvent" class="mini-action">BKL WECHSELN</button>`;
 $("adminChangeEvent")?.addEventListener("click",()=>{$("adminEventManager")?.scrollIntoView({behavior:"smooth",block:"start"});});
 if(e.type==="test"&&isOrganizerRole()){
  const b=document.createElement("button");b.type="button";b.className="mini-action";b.textContent="PROBELAUF: TEAMS";
  b.onclick=()=>openBklRehearsalTeams(e._dbId);bar.append(b);
 }
}

function mountBklRehearsalClock(host,isOpen,readTime,caption="Test-Stoppuhr"){
 let clock=null,elapsed=null,busy=false,nextRead=0,stale=false;
 const tick=()=>{
  if(!isOpen()){clearInterval(timer);return;}
  if(!clock)return;
  host.textContent=clock.finish===null
    ?caption+": "+fmtDur(clock.server+performance.now()-clock.local-clock.start)+(stale?" (Verbindung unterbrochen)":"")
    :caption+" beendet: "+fmtDur(elapsed);
 };
 const refresh=async()=>{
  if(busy||!isOpen())return;
  busy=true;
  try{
   const r=(await readTime())?.[0];if(!isOpen())return;
   const start=r?.started_at?Date.parse(r.started_at):NaN;
   const finish=r?.finished_at?Date.parse(r.finished_at):null;
   const server=Date.parse(r?.server_now);
   stale=false;
   if(!Number.isFinite(start)||!Number.isFinite(server)||(finish!==null&&!Number.isFinite(finish))){
    clock=null;host.textContent=caption+": Noch nicht gestartet";return;
   }
   clock={start,finish,server,local:performance.now()};
   elapsed=finish===null?null:finish-start;
   tick();
  }catch{
   if(!isOpen())return;
   stale=true;
   if(clock)tick();else host.textContent=caption+": Zeit nicht verfügbar. Neuer Versuch folgt.";
  }finally{busy=false;nextRead=performance.now()+8000;}
 };
 const timer=setInterval(()=>{
  tick();
  if(performance.now()>=nextRead&&clock?.finish==null)void refresh();
 },1000);
 void refresh();
}

async function openBklRehearsalTeams(id){
 const viewer=currentAuthUser?.id;
 const current=()=>!!viewer&&currentAuthUser?.id===viewer&&isOrganizerRole()&&adminEventList.some(e=>e._dbId===id&&e.type==="test")&&localStorage.getItem(ADMIN_SELECTED_EVENT_KEY)===id;
 if(!current())return;
 const rpc=async(name,args={})=>{
  if(!current())throw new Error("Bitte den privaten Test-BKL erneut auswählen.");
  const {data,error}=await window.bklSupabase.rpc(name,{p_event_id:id,...args});
  if(error)throw error;
  return data;
 };
 const act=(action,args={})=>rpc("bkl_team_action",{p_action:action,...args});
 const manage=(action,team)=>rpc("bkl_rehearsal_manage",{p_action:action,p_team_id:team||null});
 try{
  const [mine,teams,payments]=await Promise.all([rpc("bkl_my_team_overview"),manage("list"),rpc("bkl_payment_admin").catch(()=>null)]);if(!current())return;
  const paymentByTeam=new Map((payments||[]).map(t=>[String(t.id),t]));
  const euros=value=>Number(value).toLocaleString("de-DE",{style:"currency",currency:"EUR"});
  const dispatch=async team=>{
   if(!current())throw new Error("Bitte den privaten Test-BKL erneut auswählen.");
   const {data,error}=await window.bklSupabase.functions.invoke("bkl-rehearsal-payment-mail",{body:{eventId:id,teamId:team}});
   if(error)throw new Error("Testbuchung ist gespeichert, aber der Mailversand konnte nicht bestätigt werden.");
   if(data?.held)throw new Error("GMX hat nicht alle Testmails bestätigt. Bitte Versandstand prüfen.");
   if(data?.sent)alert(data.sent+" Testmail"+(data.sent===1?" wurde":"s wurden")+" von GMX angenommen.");
  };
  showModal("Probelauf: Teams","Nur für Orga und Master. Zahlungen sind simuliert. Testmails gehen ausschließlich an das hinterlegte Testpostfach, nicht an Teamadressen.",[{label:"SCHLIESSEN"}]);
  const host=$("modalText");if(!host)return;
  const panel=document.createElement("section");host.append(panel);
  const el=(tag,copy)=>{
   const n=document.createElement(tag);n.textContent=copy;panel.append(n);return n;
  };
  let busy=false;
  const button=(label,fn)=>{
   const b=el("button",label);b.type="button";b.className="btn btn-outline full-btn";
   b.onclick=async()=>{
    if(busy||!current())return;busy=true;b.disabled=true;
    try{if(await fn()!==false && panel.isConnected)await openBklRehearsalTeams(id);}
    catch(err){if(panel.isConnected)el("p",err.message||"Aktion nicht möglich.");}
    finally{busy=false;b.disabled=false;}
   };
  };
  const testName=adminEventList.find(e=>e._dbId===id)?.name;
  if(testName)el("h3",testName);
  const eventTiming=el("p","Probelauf-Uhr: Lade …");
  mountBklRehearsalClock(eventTiming,()=>modal.open&&panel.isConnected&&current(),()=>manage("clock"),"Probelauf-Uhr");
  button("PRIVATE LIVE-KARTE",async()=>{if(modal.open)modal.close();await openPublicLive(id);return false;});
  const t=mine?.team;
  el("h3",t?"Mein Testteam: "+t.name:"Mein Testteam");
  if(t?.membership_status==="active"){
   const timing=el("p","Test-Stoppuhr: Lade …");
   mountBklRehearsalClock(timing,()=>modal.open&&panel.isConnected&&current(),()=>rpc("bkl_race_my_time"));
  }
  if(t?.membership_status==="active")button("TEST-QR SCANNEN",async()=>{
    if(modal.open)modal.close();
    showPage("scanner");
    await openBklScanner(id);
    return false;
  });
  if(t){el("p",bklTeamStatusLabels[t.status]||t.status);if(t.members?.length)el("p",t.members.map(m=>m.alias).join(" · "));}
  const fields=["Teilnahmebedingungen","Regelwerk","Risiken","Angaben"];
  const checks=fields.map(text=>{
   const row=el("label",""),ch=document.createElement("input");ch.type="checkbox";
   row.style.display="block";row.append(ch,document.createTextNode(" "+text+": Bestätigung im Probelauf simulieren"));return ch;
  });
  button("TESTBESTÄTIGUNGEN SPEICHERN",async()=>{
   if(checks.some(el=>!el.checked))throw new Error("Bitte alle vier Testbestätigungen auswählen.");
   await rpc("bkl_participant_register",{p_terms:true,p_rules:true,p_risks:true,p_accuracy:true,p_photo:false});
   el("p","Testbestätigungen gespeichert.");return false;
  });
  if(!t){
   button("TESTTEAM GRÜNDEN",async()=>{
    const name=prompt("Name des Testteams (3–80 Zeichen):");if(!name?.trim())return false;
    await act("create",{p_team_name:name.trim()});
   });
  }else if(t.membership_status==="invited"){
   button("EINLADUNG ANNEHMEN",()=>act("accept_invitation",{p_team_id:t.id}));
  }else if(t.captain_id===currentAuthUser?.id&&t.status==="forming"){
   button("ORGA-MITGLIED EINLADEN",async()=>{
    const alias=prompt("Alias des Orga-Mitglieds:");if(!alias?.trim())return false;
    await act("invite",{p_team_id:t.id,p_team_name:alias.trim()});
   });
   button("TESTTEAM EINREICHEN",()=>bklSubmitWithTeamSize({team:t,event:{_dbId:id},scope:current,read:()=>rpc("bkl_my_team_overview"),perform:()=>act("submit",{p_team_id:t.id}),returnToTest:true}));
  }
  window.bklTeamPhoto?.mount(panel,{team:t,event:adminEventList.find(e=>e._dbId===id),scope:()=>modal.open&&panel.isConnected&&current(),rehearsal:true});
  mountBklCaptainControls(panel,{team:t,event:adminEventList.find(e=>e._dbId===id),scope:current,returnToTest:true});
  mountBklOwnTeamExit(panel,{team:t,event:adminEventList.find(e=>e._dbId===id),returnToTest:true});
  el("h3","Testteams verwalten");
  if(!teams?.length)el("p","Noch keine Testteams.");
  for(const team of teams||[]){
   el("p",team.name+" · "+(bklTeamStatusLabels[team.status]||team.status));
   if(team.status==="submitted")button(team.name+": OHNE ZAHLUNG FREIGEBEN",()=>manage("confirm",team.id));
   const payment=paymentByTeam.get(String(team.id));
   if(payment){
    el("p","Simuliertes Startgeld: "+euros(payment.paid)+" von "+euros(payment.expected)+" · Testmails angenommen: "+Number(payment.sent||0));
    if(["submitted","payment_open"].includes(payment.status)){
     button(team.name+": TESTZAHLUNG BUCHEN",async()=>{
      const open=Math.max(0,Number(payment.expected)-Number(payment.paid));
      const raw=prompt("Simulierten Zahlungseingang in Euro eintragen. Testmails gehen nur an das Testpostfach.",open.toFixed(2).replace(".",","));
      if(raw===null)return false;
      const normalized=raw.trim().replace(",",".");
      if(!/^\d{1,6}(?:\.\d{1,2})?$/.test(normalized))throw new Error("Bitte einen gültigen Eurobetrag angeben.");
      const key="bkl-test-payment:"+id+":"+team.id+":"+Number(normalized);
      let request=sessionStorage.getItem(key);
      if(!request){request=crypto.randomUUID();sessionStorage.setItem(key,request);}
      const result=await rpc("bkl_payment_admin",{p_team_id:team.id,p_method:"cash",p_amount:Number(normalized),p_request_id:request});
      sessionStorage.removeItem(key);
      const booked=result?.[0];
      if(booked?.status==="participation_confirmed"&&Number(booked.pending)>0)await dispatch(team.id);
     });
    }
    if(payment.status==="participation_confirmed"&&Number(payment.pending)>0){
     button(team.name+": VERSANDSTAND PRÜFEN",()=>dispatch(team.id));
    }
   }
   if(demoRole==="master"&&["published","registration-open","registration-closed"].includes(adminEventList.find(e=>e._dbId===id)?.status)){
    button(team.name+": TESTTEAM LÖSCHEN",async()=>{
     if(!confirm("Testteam „"+team.name+"“ endgültig löschen? Die Konten und andere Veranstaltungen bleiben erhalten."))return false;
     await manage("delete",team.id);
    });
   }
  }
 }catch(err){
  if(current())showModal("Probelauf nicht verfügbar",err.message||"Die Testteams konnten nicht geladen werden.",[{label:"OK"}]);
 }
}

const BKL_SETUP_STEPS=[
  {key:"event",module:"event",label:"1 · GRUND-BKL"},
  {key:"route",module:"route-map",label:"2 · STRECKE"},
  {key:"checkpoints",module:"route",label:"3 · CHECKPOINTS & ZIEL"},
  {key:"bonus",module:"bonus",label:"4 · BONUSSTATIONEN"},
  {key:"rules",module:"rules",label:"5 · REGELWERK"},
  {key:"penalties",module:"penalties",label:"6 · STRAFENKATALOG"}
];
function bklSetupProgress(){
  if(!(eventData&&eventData._dbId)) return 0;
  const p=eventData.setupProgress||{};
  let n=0;
  for(let i=0;i<BKL_SETUP_STEPS.length;i++){
    if(p[BKL_SETUP_STEPS[i].key] && !(BKL_SETUP_STEPS[i].key==="checkpoints"&&hasUnsavedRoute())) n++; else break;
  }
  return n;
}
function bklSetupComplete(){
  return !!(eventData&&eventData._dbId) && bklSetupProgress()===BKL_SETUP_STEPS.length;
}
function syncAdminModuleVisibility(){
  const hasEvent=!!(eventData&&eventData._dbId);
  const progress=bklSetupProgress();
  const requiredModules=["event","route-map","route","bonus","rules","penalties"];
  document.querySelectorAll(".admin-module-grid .admin-module").forEach(btn=>{
    const key=btn.dataset.adminModule||"";
    const steps=BKL_SETUP_STEPS.map((s,i)=>({...s,i})).filter(s=>s.module===key);
    const firstStep=steps.length?steps[0].i:-1;
    const lastStep=steps.length?steps[steps.length-1].i:-1;
    let visible=false;
    const permanentModules=["gallery","audit","accounts","system","results991","news991"];
    if(permanentModules.includes(key)) visible=true;
    else if(!hasEvent) visible=key==="event";
    else if(steps.length) visible=firstStep<=progress;
    else visible=bklSetupComplete();
    btn.classList.toggle("bkl-dependent-hidden",!visible);
    btn.classList.toggle("setup-required",requiredModules.includes(key));
    btn.classList.toggle("setup-step-done",steps.length>0 && lastStep<progress);
    btn.classList.toggle("setup-step-current",steps.some(s=>s.i===progress) && !bklSetupComplete());
  });
  document.querySelectorAll("[data-admin-operational]").forEach(btn=>{
    const op=btn.dataset.adminOperational||"";
    const visible=op==="gallery" ? true : (bklSetupComplete() && (op!=="individual-penalties" || eventData?.status==="running"));
    btn.classList.toggle("bkl-dependent-hidden",!visible);
  });
  $("adminNoEventHint")?.classList.toggle("hidden",hasEvent);
  try{ renderBklSetupGuide(); }catch(err){ console.error("BKL-Aufbauanzeige:",err); }
}
function renderBklSetupGuide(){
  const host=$("bklSetupGuide");
  if(!host) return;
  if(!(eventData&&eventData._dbId)){host.classList.add("hidden");host.innerHTML="";return;}
  host.classList.remove("hidden");
  const progress=bklSetupProgress();
  host.innerHTML=`<div class="setup-guide-title">GEFÜHRTER BKL-AUFBAU</div>
    <div class="setup-guide-event">${escapeHtml(eventData.name||"Unbenannter BKL")} · ${bklSetupComplete()?"KONFIGURATION VOLLSTÄNDIG":"ENTWURF"}</div>
    <div class="setup-guide-steps">${BKL_SETUP_STEPS.map((s,i)=>{
      const state=i<progress?"done":i===progress?"current":"locked";
      const mark=state==="done"?"✓":state==="current"?"→":"○";
      return `<button type="button" class="setup-guide-step ${state}" data-setup-open="${escapeHtml(s.key)}"><b>${mark}</b><span>${escapeHtml(s.label)}</span><small>${state==="done"?"VOLLSTÄNDIG":state==="current"?"NOCH OFFEN":"NOCH GESPERRT"}</small></button>`;
    }).join("")}</div>
    ${bklSetupComplete() && eventData.status==="draft"
      ? `<button id="guidedPublishBtn" class="admin-primary-btn">BKL VERÖFFENTLICHEN</button>`
      : !bklSetupComplete()
        ? `<div class="setup-next-note">Schließe den markierten Schritt ab. Erst danach wird der nächste freigeschaltet.</div>`
        : `<div class="setup-next-note">Der geführte Aufbau ist abgeschlossen.</div>`}`;
  $("guidedPublishBtn")?.addEventListener("click",openGuidedPublish);
  host.querySelectorAll("[data-setup-open]").forEach(btn=>btn.addEventListener("click",()=>openSetupStep(btn.dataset.setupOpen)));
}
function openSetupStep(key){
  const step=BKL_SETUP_STEPS.find(x=>x.key===key); if(!step)return;
  const idx=BKL_SETUP_STEPS.findIndex(x=>x.key===key);
  if(idx>bklSetupProgress()){showModal("Schritt noch gesperrt","Bitte zuerst den vorherigen Pflichtschritt abschließen.",[{label:"OK"}]);return;}
  handleAdminModule(step.module);
  setTimeout(()=>{const el=document.querySelector(`[data-setup-complete="${key}"]`);el?.scrollIntoView({behavior:"smooth",block:"center"});},180);
}
function setupStepDone(key){return !!(eventData?.setupProgress||{})[key]&&!(key==="checkpoints"&&hasUnsavedRoute())}
function refreshSetupButtons(){
 document.querySelectorAll("[data-setup-complete]").forEach(btn=>{const key=btn.dataset.setupComplete,done=setupStepDone(key);btn.disabled=done||(key==="checkpoints"&&(!routeSetupMayEdit()||bklSetupInFlight.has(eventData?._dbId)));btn.textContent=done?"✓ SCHRITT ABGESCHLOSSEN":"SCHRITT SPEICHERN & ABSCHLIESSEN";});
}
function invalidateSetupStep(key,also=[]){
 if(!eventData?._dbId)return; eventData.setupProgress={...(eventData.setupProgress||{}),[key]:false}; also.forEach(k=>eventData.setupProgress[k]=false);
 refreshSetupButtons(); syncAdminModuleVisibility();
}
document.querySelectorAll("[data-setup-complete]").forEach(btn=>btn.addEventListener("click",()=>completeBklSetupStep(btn.dataset.setupComplete)));
function validateSetupStep(key){
  if(key==="route" && !eventData?.routeMap?.url) return "Bitte zuerst eine Streckenkarte hochladen oder aus der Bibliothek auswählen.";
  if(key==="checkpoints"){
    if(!routeData?.checkpoints?.length) return "Bitte mindestens einen Checkpoint und das Ziel vollständig anlegen.";
    const placed=(mapData?.checkpoints||[]).filter(x=>x.routeId);
    const linked=new Set(placed.map(x=>x.routeId));
    const missing=routeData.checkpoints.filter(c=>!linked.has(c.id));
    const duplicates=placed.map(x=>x.routeId).filter((id,i,arr)=>arr.indexOf(id)!==i);
    if(missing.length) return "Bitte jeden Checkpoint direkt auf der Streckenkarte positionieren. Noch offen: "+missing.map(x=>x.name).join(", ");
    if(duplicates.length) return "Mindestens ein QR-Checkpoint ist mehrfach mit Kartenpunkten verknüpft. Jeder Checkpoint darf genau eine Kartenposition besitzen.";
    if(!mapData?.target || mapData.target.x==null || mapData.target.y==null) return "Bitte zusätzlich das ZIEL auf der Streckenkarte positionieren und speichern.";
  }
  if(key==="bonus"){
    if(bonusData?.noBonus===true) return "";
    const active=(bonusData?.stations||[]).filter(s=>s.active);
    if(!active.length) return "Lege mindestens eine aktive Bonusstation an oder wähle ausdrücklich ‚Keine Bonusstationen‘.";
    if(active.some(s=>!s.name?.trim() || !s.token)) return "Bitte alle aktiven Bonusstationen vollständig konfigurieren.";
  }
  if(key==="rules" && !(rulesData?.rules||[]).some(r=>String(r).trim())) return "Bitte mindestens eine Regel anlegen und speichern.";
  if(key==="penalties" && !(rulesData?.penalties||[]).some(p=>String(p.name||"").trim() && Number(p.minutes)>=0)) return "Bitte mindestens eine Strafe im Strafenkatalog anlegen und speichern.";
  return "";
}
function returnToBklSetupGuide(eventId){
  const guide=$("bklSetupGuide");
  if(!eventId||eventData?._dbId!==eventId||!$("adminPage")?.classList.contains("active-page")||
     !guide||guide.classList.contains("hidden"))return;
  guide.style.scrollMarginTop="72px";
  guide.scrollIntoView({behavior:"instant",block:"start"});
}
const bklSetupInFlight=new Set();
async function completeBklSetupStep(key){
  const ev=eventData,id=ev?._dbId;
  if(!id||bklSetupInFlight.has(id))return;
  const problem=validateSetupStep(key); if(problem){showModal("Schritt noch nicht vollständig",problem,[{label:"OK"}]);return;}
  bklSetupInFlight.add(id);
  try{
    if(key==="checkpoints"){await saveCheckpointSetup(ev);return;}
    if(key==="bonus"){writeBonusConfigToEvent();await syncBonusQrTokens();}
    if(eventData?._dbId!==id)return;
    await saveSharedEventData({...ev,setupProgress:{...(ev.setupProgress||{}),[key]:true}});
    if(eventData?._dbId!==id)return;
    syncEventOverview();
    refreshSetupButtons();
    returnToBklSetupGuide(id);
  }catch(e){
    if(eventData===ev&&(key!=="checkpoints"||routeQrAdminCurrent(ev)))
      showModal("Speichern nicht möglich","Der Fortschritt konnte nicht gespeichert werden: "+e.message,[{label:"OK"}]);
  }finally{bklSetupInFlight.delete(id);if(key==="checkpoints"&&eventData?._dbId===id)refreshSetupButtons();}
}
function addSetupCompleteButton(panel,key){
  if(!panel || (eventData?.setupProgress||{})[key]) return;
  panel.querySelector(".setup-complete-wrap")?.remove();
  const wrap=document.createElement("div");
  wrap.className="setup-complete-wrap";
  const btn=document.createElement("button");
  btn.className="admin-primary-btn";
  btn.textContent="SCHRITT SPEICHERN & ABSCHLIESSEN";
  btn.addEventListener("click",()=>completeBklSetupStep(key));
  wrap.appendChild(btn);
  panel.appendChild(wrap);
}
function addNextSetupButtonForModule(panel,module){
  if(!panel||!eventData)return;
  const progress=bklSetupProgress();
  const step=BKL_SETUP_STEPS[progress];
  if(step && step.module===module) addSetupCompleteButton(panel,step.key);
}
function openGuidedPublish(){
  if(!bklSetupComplete() || eventData.status!=="draft") return;
  showModal("Sicherheitsabfrage · BKL veröffentlichen?",
    eventData.type==="test"?"Die Testveranstaltung wird freigegeben, bleibt aber nur für Orga und Master sichtbar.":`Alle Einrichtungsschritte für „${eventData.name||"Unbenannt"}“ sind abgeschlossen. Wirklich für die öffentlichen Bereiche veröffentlichen?`,
    [{label:"ABBRECHEN"},{label:"BKL VERÖFFENTLICHEN",action:async()=>{
      try{
        eventData.status="published";
        await saveSharedEventData(eventData);
        fillEventForm(); syncEventOverview();
        showModal("BKL veröffentlicht","Die Veranstaltung wurde veröffentlicht.",[{label:"OK"}]);
      }catch(e){
        showModal("Veröffentlichung nicht möglich",e.message,[{label:"OK"}]);
      }
    }}]);
}
function renderAdminRole(){
  if(demoRole!=="master")window.bklMasterPhotos?.clear();
  window.bklAuditAdmin?.checkContext();
  window.bklOrgaTeams?.check();
  const roleLine=$("adminRoleLine"), system=$("systemAdminModule"), accounts=$("accountsAdminModule"), badge=$("globalRoleBadge");
  if(roleLine) roleLine.textContent = demoRole==="master" ? "Angemeldet als Master-Admin" : "Angemeldet als Orga-Team-Mitglied";
  if(badge){
    badge.classList.toggle("hidden",!demoLoggedIn || !isOrganizerRole());
    badge.classList.toggle("master",demoRole==="master");
    badge.textContent=demoRole==="master" ? "MASTER-ADMIN" : "ORGA-TEAM";
  }
  if(system) system.classList.toggle("hidden",demoRole!=="master");
  if(accounts) accounts.classList.toggle("hidden",demoRole!=="master");
  const drawerAdmin=$("drawerAdminLink"); if(drawerAdmin) drawerAdmin.classList.toggle("hidden",!(demoRole==="master"||demoRole==="orga"));
  syncAdminModuleVisibility();
}

document.querySelectorAll("[data-admin-module]").forEach(btn=>btn.addEventListener("click",()=>{
  const key=btn.dataset.adminModule;
  const eventOnlyModules={teams:"Teams & Teilnehmer",payment:"Zahlung & Freigabe",rules:"Regelwerk",penalties:"Strafenkatalog",route:"QR-Codes & Checkpoints",bonus:"Bonusstationen",race:"Rennsteuerung",live:"Live-Karte",map:"Live-Karte","individual-penalties":"Individuelle Strafen"};
  if(eventOnlyModules[key] && !(eventData && eventData._dbId)){
    showModal("Zuerst einen BKL anlegen",`${eventOnlyModules[key]} gehört zu einer konkreten Veranstaltung. Lege zuerst unter „Veranstaltung“ einen BKL an und speichere ihn.`,[{label:"OK"}]);
    return;
  }
  if((key==="system"||key==="accounts") && demoRole!=="master"){
    showModal("Master-Rechte erforderlich","Dieser Bereich ist ausschließlich für Master-Admins verfügbar.",[{label:"OK"}]);
    return;
  }
  if(key==="sponsors"){ closeAdminPanels(); window.bklOpenSponsorAdmin(); return; }
  if(key==="results991" || key==="news991") return;
  if(key==="accounts"){ closeAdminPanels(); openAccountsAdmin(); return; }
  if(key==="audit"){ closeAdminPanels(); window.bklAuditAdmin?.open(); return; }
  if(key==="system"){ closeAdminPanels(); openLegalDocumentAdmin(); return; }
  if(key==="event"){
    closeAdminPanels();
    openEventAdmin();
    return;
  }
  if(key==="teams"){ closeAdminPanels(); openTeamAdmin(); return; }
  if(key==="payment"){ closeAdminPanels(); openPaymentAdmin(); return; }
  if(key==="rules"||key==="penalties"){ closeAdminPanels(); openRulesAdmin(key); return; }
  if(key==="route-map"){ closeAdminPanels(); openRouteMapAdmin(); return; }
  if(key==="route"){ closeAdminPanels(); openRouteAdmin(); return; }
  if(key==="bonus"){ closeAdminPanels(); openBonusAdmin(); return; }
  if(key==="race"){ closeAdminPanels(); openRaceAdmin(); return; }
  if(key==="individual-penalties"){
    closeAdminPanels(); openRulesAdmin("individual");
    return;
  }
  if(key==="live"||key==="map"){ closeAdminPanels(); openLiveMapAdmin(); return; }
  closeAdminPanels();
  const names={
    teams:"Teams & Teilnehmer",rules:"Regelwerk & Strafenkatalog",
    route:"QR & Checkpoints",bonus:"Bonusstationen",race:"Rennsteuerung",live:"Live-Karte intern",
    sponsors:"Sponsoren & Inhalte",audit:"Änderungsprotokoll",system:"System & Administration"
  };
  const ws=$("adminWorkspace");
  if(ws){
    ws.classList.remove("hidden");
    ws.innerHTML=`<span class="eyebrow">V1.0 · ${demoRole==="master"?"MASTER":"ORGA"}</span><h2>${names[key]||"ADMIN-MODUL"}</h2><p>Dieses Modul ist hier nicht verfügbar.</p>`;
    if(key==="sponsors") addSetupCompleteButton(ws,"sponsors");
    jumpToPanel(ws);
  }
}));




// V0.9.9.9: Zentrale öffentliche PDF-Dokumente. Schreibrechte werden zusätzlich in Supabase erzwungen.
const BKL_LEGAL_BUCKET="bkl-legal-documents";
const BKL_LEGAL_TYPES=[
  ["impressum","Impressum"],["privacy","Datenschutz"],["agb","AGB"],
  ["terms","Teilnahmebedingungen"],["contact","Kontakt"],["other","Weitere rechtliche Dokumente"]
];
async function bklLegalList(){
  if(!window.bklSupabase)throw new Error("Supabase ist nicht verbunden.");
  const {data,error}=await window.bklSupabase.from("bkl_legal_documents")
    .select("document_type,title,storage_path,original_filename,version,updated_at")
    .order("document_type");
  if(error)throw error;
  return data||[];
}
function bklLegalUrl(row){
  return window.bklSupabase.storage.from(BKL_LEGAL_BUCKET).getPublicUrl(row.storage_path).data.publicUrl;
}
async function bklOpenLegalDocument(type){
  // Fenster sofort öffnen, damit iOS/Safari das spätere PDF nicht als Pop-up blockiert.
  const tab=window.open("","_blank");
  try{
    const rows=await bklLegalList();
    const row=rows.find(x=>x.document_type===type);
    if(!row){if(tab)tab.close();showModal("Dokument noch nicht hinterlegt","Für diesen Menüpunkt wurde noch kein PDF veröffentlicht.",[{label:"OK"}]);return;}
    const url=bklLegalUrl(row);
    if(tab){tab.location.replace(url);}else{window.location.href=url;}
  }catch(err){if(tab)tab.close();showModal("Dokument nicht verfügbar","Supabase: "+err.message,[{label:"OK"}]);}
}
// Nur Footer-Links abfangen; das veranstaltungsbezogene Regelwerk bleibt separat bestehen.
document.querySelectorAll("footer.footer [data-page], footer.footer [data-public-rules]").forEach(btn=>{
  btn.addEventListener("click",e=>{
    const type=btn.hasAttribute("data-public-rules")?"terms":btn.dataset.page;
    if(!BKL_LEGAL_TYPES.some(x=>x[0]===type))return;
    e.preventDefault();e.stopImmediatePropagation();
    bklOpenLegalDocument(type);
  },true);
});
async function openLegalDocumentAdmin(){
  if(demoRole!=="master")return;
  const ws=$("adminWorkspace");if(!ws)return;
  ws.classList.remove("hidden");
  ws.innerHTML=`<span class="eyebrow">NUR MASTER-ADMIN · V1.0</span>
    <h2>SYSTEM & ADMINISTRATION</h2><h3>📁 Rechtliches & Dokumentenverwaltung</h3>
    <p>PDFs zentral in Supabase veröffentlichen. Die Links im Footer öffnen automatisch die aktuelle Fassung.</p>
    <div id="bklLegalAdminList" class="bkl-legal-list"><p>Dokumente werden geladen …</p></div><section id="bklConsentApproval"></section>
    <p class="payment-meta">Nur die beiden berechtigten Master-Admins dürfen Dateien verändern. Maximal 10 MB pro PDF.</p>`;
  jumpToPanel(ws);
  await bklRenderLegalAdmin();
}
async function bklRenderLegalAdmin(){
  const host=$("bklLegalAdminList");if(!host)return;
  try{
    const rows=await bklLegalList();
    host.innerHTML=BKL_LEGAL_TYPES.map(([type,title])=>{
      const row=rows.find(x=>x.document_type===type);
      return `<div class="bkl-legal-row"><div><strong>${esc(title)}</strong><small>${row?`PDF hinterlegt · Version ${Number(row.version)||1} · ${esc(row.original_filename||"")}`:"Noch kein PDF hinterlegt"}</small></div>
        <div class="bkl-legal-actions">${row?`<button type="button" data-legal-view="${type}">ANSEHEN</button>`:""}
        <label class="bkl-legal-upload">${row?"ERSETZEN":"HOCHLADEN"}<input type="file" accept=".pdf,application/pdf" data-legal-upload="${type}" hidden></label>
        ${row?`<button type="button" data-legal-remove="${type}">ENTFERNEN</button>`:""}</div></div>`;
    }).join("");
    host.querySelectorAll("[data-legal-view]").forEach(b=>b.onclick=()=>bklOpenLegalDocument(b.dataset.legalView));
    host.querySelectorAll("[data-legal-upload]").forEach(input=>input.onchange=()=>bklUploadLegalDocument(input.dataset.legalUpload,input.files?.[0]));
    host.querySelectorAll("[data-legal-remove]").forEach(b=>b.onclick=()=>bklRemoveLegalDocument(b.dataset.legalRemove));
    await bklRenderConsentApproval();
  }catch(err){host.innerHTML=`<div class="empty-state"><p>Dokumente konnten nicht geladen werden: ${esc(err.message)}</p><p>Bitte lade die Seite erneut oder wende dich an die Administration.</p></div>`;}
}
async function bklAssertMaster(){
  if(demoRole!=="master")throw new Error("Nur Master-Admins dürfen Dokumente bearbeiten.");
  const {data,error}=await window.bklSupabase.rpc("is_master");
  if(error||data!==true)throw new Error("Master-Berechtigung konnte nicht bestätigt werden.");
}
async function bklUploadLegalDocument(type,file){
  if(!file)return;
  try{
    await bklAssertMaster();
    if(!BKL_LEGAL_TYPES.some(x=>x[0]===type))throw new Error("Ungültiger Dokumententyp.");
    if(file.size===0||file.size>10*1024*1024)throw new Error("PDF muss zwischen 1 Byte und 10 MB groß sein.");
    if(!/\.pdf$/i.test(file.name)||file.type&&file.type!=="application/pdf")throw new Error("Nur PDF-Dateien sind erlaubt.");
    const header=new Uint8Array(await file.slice(0,5).arrayBuffer());
    if(String.fromCharCode(...header)!=="%PDF-")throw new Error("Die Datei ist kein gültiges PDF.");
    const path=`${type}/${crypto.randomUUID()}.pdf`;
    const {error:uploadError}=await window.bklSupabase.storage.from(BKL_LEGAL_BUCKET).upload(path,file,{contentType:"application/pdf",cacheControl:"3600",upsert:false});
    if(uploadError)throw uploadError;
    const title=BKL_LEGAL_TYPES.find(x=>x[0]===type)[1];
    const {error:dbError}=await window.bklSupabase.from("bkl_legal_documents").upsert({document_type:type,title,storage_path:path,original_filename:file.name,updated_by:currentAuthUser.id},{onConflict:"document_type"});
    if(dbError){await window.bklSupabase.storage.from(BKL_LEGAL_BUCKET).remove([path]);throw dbError;}
    await bklRenderLegalAdmin();
    showModal("Dokument veröffentlicht",`${title} ist jetzt als PDF abrufbar.`,[{label:"OK"}]);
  }catch(err){showModal("PDF nicht gespeichert",err.message,[{label:"OK"}]);}
}
async function bklRemoveLegalDocument(type){
  if(!confirm("Soll das PDF aus dem öffentlichen Menü entfernt werden?"))return;
  try{
    await bklAssertMaster();
    const {error}=await window.bklSupabase.from("bkl_legal_documents").delete().eq("document_type",type);
    if(error)throw error;
    await bklRenderLegalAdmin();
    showModal("Veröffentlichung entfernt","Der Footer-Link zeigt jetzt an, dass kein PDF hinterlegt ist.",[{label:"OK"}]);
  }catch(err){showModal("Entfernen fehlgeschlagen",err.message,[{label:"OK"}]);}
}

function esc(v){return String(v??"").replace(/[&<>"']/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;","\"":"&quot;","'":"&#39;"}[c]));}
let masterAccountRows=[], masterSuccessionRows=null,masterAccountGeneration=0;
function masterSuccessionControls(x){
 const protectedNote='<small class="account-protected">Master-Entzug nur im Vier-Augen-Verfahren</small>';
 if(x.id===currentAuthUser?.id)return protectedNote;
 if(!Array.isArray(masterSuccessionRows))return protectedNote+'<small>Vier-Augen-Funktion derzeit nicht abrufbar.</small>';
 const request=masterSuccessionRows.find(r=>r.target===x.id);
 if(request){
   if(request.requested_by===currentAuthUser?.id)return protectedNote+'<small>Wartet auf Bestätigung eines anderen Masters.</small>';
   return protectedNote+'<button class="mini-action danger-lite" data-master-approve="'+esc(request.id)+'" data-master-target="'+esc(x.id)+'">MASTER-ENTZUG BESTÄTIGEN</button>';
 }
 const count=masterAccountRows.filter(a=>a.effective_role==="master"&&!a.account_locked).length;
 if(count<3)return protectedNote+'<small>Zuerst einen weiteren Master ernennen.</small>';
 return protectedNote+'<button class="mini-action danger-lite" data-master-request="'+esc(x.id)+'">MASTER-ENTZUG BEANTRAGEN</button>';
}
function confirmMasterSuccession(target,request){
 const account=masterAccountRows.find(x=>x.id===target);if(!account||demoRole!=="master")return;
 const label=account.alias||account.email||"dieses Konto";
 showModal(request?"Master-Rechte entziehen?":"Master-Entzug beantragen?",
  request?('Das Konto „'+label+'“ verliert die Master-Rechte. Das Konto und vorhandene Orga-Rechte bleiben bestehen.'):
  ('Ein anderer aktiver Master muss den Antrag für „'+label+'“ bestätigen. Bis dahin ändert sich nichts.'),
  [{label:"ABBRECHEN"},{label:request?"MASTER-ENTZUG BESTÄTIGEN":"ANTRAG STELLEN",action:async()=>{
   try{
    const {data,error}=await window.bklSupabase.rpc("bkl_master_succession",request?
      {p_action:"approve",p_request:request}:{p_action:"request",p_target:target});
    if(error)throw error;
    if(!data?.ok)throw new Error("Die Änderung wurde nicht bestätigt.");
    await loadMasterAccounts();
    showModal(request?"Master-Rechte entzogen":data.already_open?"Antrag bereits offen":"Antrag gestellt",
     request?"Das Konto wurde nicht gelöscht.":"Ein anderer aktiver Master kann den Antrag in der Kontenverwaltung bestätigen.",[{label:"OK"}]);
   }catch(e){showModal("Nicht möglich",e.message,[{label:"OK"}]);}
  }}]);
}
function accountRoleLabel(r){return r==="master"?"MASTER-ADMIN":r==="orga"?"ORGA-TEAM":"BENUTZER";}
async function openAccountsAdmin(){
  if(demoRole!=="master")return;
  $("adminWorkspace")?.classList.add("hidden"); $("accountsAdminPanel")?.classList.remove("hidden");
  jumpToPanel($("accountsAdminPanel")); await loadMasterAccounts();
}
async function loadMasterAccounts(){
  const list=$("accountAdminList"),viewer=currentAuthUser?.id,version=++masterAccountGeneration; if(!list||!window.bklSupabase||demoRole!=="master"||!viewer)return;
  window.bklMasterPhotos?.clear();
  list.innerHTML='<div class="empty-state"><h3>KONTEN WERDEN GELADEN</h3></div>';
  const [{data,error},pending]=await Promise.all([
   window.bklSupabase.rpc("bkl_master_list_accounts"),
   window.bklSupabase.rpc("bkl_master_succession",{p_action:"list"})
  ]);
  if(version!==masterAccountGeneration||currentAuthUser?.id!==viewer||!demoLoggedIn||demoRole!=="master"||$("accountsAdminPanel")?.classList.contains("hidden")||!$("adminPage")?.classList.contains("active-page"))return;
  masterSuccessionRows=pending.error?null:pending.data;
  if(error){list.innerHTML=`<div class="empty-state"><h3>KONTEN NICHT VERFÜGBAR</h3><p>${esc(error.message)}</p><p>Bitte zuerst supabase-v0969.sql ausführen.</p></div>`;return;}
  masterAccountRows=Array.isArray(data)?data:[]; renderMasterAccounts();
}
function renderMasterAccounts(){
  const list=$("accountAdminList");if(!list||demoRole!=="master"||!demoLoggedIn||!currentAuthUser?.id||$("accountsAdminPanel")?.classList.contains("hidden")||!$("adminPage")?.classList.contains("active-page"))return;
  window.bklMasterPhotos?.clear();
  const q=($("accountAdminSearch")?.value||"").trim().toLowerCase();
  const rows=masterAccountRows.filter(x=>[x.alias,x.first_name,x.last_name,x.email].join(" ").toLowerCase().includes(q));
  $("accountCountBadge").textContent=`${rows.length} KONTO${rows.length===1?"":"EN"}`;
  if(!rows.length){list.innerHTML='<div class="empty-state"><h3>KEINE KONTEN GEFUNDEN</h3><p>Es sind keine passenden registrierten Konten vorhanden.</p></div>';return;}
  list.innerHTML=rows.map(x=>{
    const role=x.effective_role||"user",name=[x.first_name,x.last_name].filter(Boolean).join(" ")||"–";
    const dob=x.date_of_birth?new Date(x.date_of_birth+"T12:00:00").toLocaleDateString("de-DE"):"–";
    let action="";
    if(role==="master") action=masterSuccessionControls(x);
    else {
      action += role==="user"?`<button class="mini-action" data-grant-orga="${esc(x.id)}">ZUM ORGA-TEAM ERNENNEN</button>`:`<button class="mini-action" data-grant-master="${esc(x.id)}">ZUM MASTER-ADMIN ERNENNEN</button><button class="mini-action danger-lite" data-revoke-orga="${esc(x.id)}">ORGA-RECHTE ENTZIEHEN</button>`;
      action += `<button class="mini-action" data-toggle-lock="${esc(x.id)}">${x.account_locked?"KONTO ENTSPERREN":"KONTO SPERREN"}</button><button class="mini-action danger-lite" data-delete-account="${esc(x.id)}">KONTO LÖSCHEN</button>`;
    }
    return `<div class="account-admin-card"><div class="bkl-admin-photo-header"><button type="button" class="profile-avatar bkl-photo-avatar bkl-admin-avatar" data-bkl-master-photo-id="${esc(x.id)}" disabled aria-label="Profilbild vergrößern"><span aria-hidden="true">👤</span><img hidden alt=""></button><div class="account-admin-main"><strong>${esc(x.alias||"Ohne Alias")}</strong><span>${esc(name)}</span><small>${esc(x.email||"–")} · Geburtsdatum ${dob}</small></div></div><div class="account-admin-side"><span class="team-status ${role==="master"?"team-status-confirmed":role==="orga"?"team-status-submitted":""}">${accountRoleLabel(role)}</span><small>${x.account_locked?"KONTO GESPERRT":"Konto aktiv"}</small>${action}</div></div>`;
  }).join("");
  list.querySelectorAll("[data-grant-orga]").forEach(b=>b.onclick=()=>confirmRoleGrant(b.dataset.grantOrga,"orga"));
  list.querySelectorAll("[data-grant-master]").forEach(b=>b.onclick=()=>confirmRoleGrant(b.dataset.grantMaster,"master"));
  list.querySelectorAll("[data-revoke-orga]").forEach(b=>b.onclick=()=>confirmOrgaRevoke(b.dataset.revokeOrga));
  list.querySelectorAll("[data-toggle-lock]").forEach(b=>b.onclick=()=>confirmAccountLock(b.dataset.toggleLock));
  list.querySelectorAll("[data-delete-account]").forEach(b=>b.onclick=()=>confirmAccountDelete(b.dataset.deleteAccount));
  list.querySelectorAll("[data-master-request]").forEach(b=>b.onclick=()=>confirmMasterSuccession(b.dataset.masterRequest,null));
  list.querySelectorAll("[data-master-approve]").forEach(b=>b.onclick=()=>confirmMasterSuccession(b.dataset.masterTarget,b.dataset.masterApprove));
  void window.bklMasterPhotos?.load(list);
}
async function confirmOrgaRevoke(userId){
 const x=masterAccountRows.find(a=>a.id===userId); if(!x)return;
 showModal("Orga-Rechte entziehen?",`„${x.alias||x.email}“ wird wieder zu einem normalen Benutzerkonto.`,[{label:"ABBRECHEN"},{label:"RECHTE ENTZIEHEN",action:async()=>{const {error}=await window.bklSupabase.rpc("bkl_master_revoke_orga",{p_user_id:userId});if(error){showModal("Nicht möglich",error.message,[{label:"OK"}]);return;}await loadMasterAccounts();showModal("Orga-Rechte entzogen","Das Konto ist jetzt wieder ein normales Benutzerkonto.",[{label:"OK"}]);}}]);
}
async function confirmAccountLock(userId){
 const x=masterAccountRows.find(a=>a.id===userId); if(!x)return;
 if(x.account_locked){showModal("Konto entsperren?",`„${x.alias||x.email}“ darf sich danach wieder anmelden.`,[{label:"ABBRECHEN"},{label:"ENTSPERREN",action:async()=>{const {error}=await window.bklSupabase.rpc("bkl_master_set_account_lock",{p_user_id:userId,p_locked:false,p_reason:null});if(error){showModal("Nicht möglich",error.message,[{label:"OK"}]);return;}await loadMasterAccounts();}}]);return;}
 showModal("Konto sperren",`Gib einen Sperrgrund für „${x.alias||x.email}“ ein.`,[{label:"ABBRECHEN"},{label:"KONTO SPERREN",action:async()=>{const reason=($('accountLockReason')?.value||'').trim();if(!reason){showModal("Sperrgrund fehlt","Zum Sperren ist ein Grund erforderlich.",[{label:"OK"}]);return;}const {error}=await window.bklSupabase.rpc("bkl_master_set_account_lock",{p_user_id:userId,p_locked:true,p_reason:reason});if(error){showModal("Nicht möglich",error.message,[{label:"OK"}]);return;}await loadMasterAccounts();}}]);
 setTimeout(()=>{const body=$('modalText');if(body)body.innerHTML+=`<label class="modal-field">SPERRGRUND<textarea id="accountLockReason" rows="3" placeholder="Grund der Kontosperre"></textarea></label>`;},0);
}
async function confirmAccountDelete(userId){
 const x=masterAccountRows.find(a=>a.id===userId); if(!x)return;
 showModal("Konto endgültig löschen?",`Das Benutzerkonto „${x.alias||x.email}“ wird dauerhaft gelöscht. Diese Aktion kann nicht rückgängig gemacht werden.`,[{label:"ABBRECHEN"},{label:"ENDGÜLTIG LÖSCHEN",action:async()=>{const {error}=await window.bklSupabase.rpc("bkl_master_delete_account",{p_user_id:userId});if(error){showModal("Löschen nicht möglich",error.message,[{label:"OK"}]);return;}await loadMasterAccounts();showModal("Konto gelöscht","Das Benutzerkonto wurde gelöscht.",[{label:"OK"}]);}}]);
}
async function confirmRoleGrant(userId,role){
  const x=masterAccountRows.find(a=>a.id===userId);if(!x)return;
  const target=role==="master"?"MASTER-ADMIN":"ORGA-TEAM";
  showModal(`${target} ernennen?`,`Das Konto „${x.alias||x.email||userId}“ erhält die Rolle ${target}.${role==="master"?" Ein späterer Entzug der Master-Rechte ist ausschließlich im Vier-Augen-Verfahren möglich.":""}`,[
    {label:"ABBRECHEN"},{label:"ERNENNEN",action:async()=>{
      const {error}=await window.bklSupabase.rpc("bkl_master_grant_role",{p_user_id:userId,p_role:role});
      if(error){showModal("Ernennung nicht möglich",error.message,[{label:"OK"}]);return;}
      await loadMasterAccounts(); showModal("Berechtigung vergeben",`Das Konto wurde zum ${target} ernannt.`,[{label:"OK"}]);
    }}
  ]);
}
$("accountAdminSearch")?.addEventListener("input",renderMasterAccounts);

const loginBtn=$("realLoginBtn");
if(loginBtn) loginBtn.addEventListener("click",async()=>{
  if(!window.bklSupabase){showModal("Verbindung fehlt","Supabase ist nicht verfügbar.",[{label:"OK"}]);return;}
  const email=$("loginEmail")?.value.trim(), password=$("loginPassword")?.value||"";
  if(!email||!password){showModal("Angaben fehlen","Bitte E-Mail-Adresse und Passwort eingeben.",[{label:"OK"}]);return;}
  loginBtn.disabled=true;
  const {error}=await window.bklSupabase.auth.signInWithPassword({email,password});
  loginBtn.disabled=false;
  if(error){showModal("Anmeldung fehlgeschlagen",error.message,[{label:"OK"}]);return;}
  await syncAuthState(); startBklHymn();
  showModal("Angemeldet","Du bist jetzt mit deinem BKL-Konto angemeldet.",[{label:"WEITER"}]);
});

const sendRecoveryBtn=$("sendRecoveryBtn");
if(sendRecoveryBtn) sendRecoveryBtn.addEventListener("click",async()=>{
  if(!window.bklSupabase){showModal("Verbindung fehlt","Supabase ist nicht verfügbar.",[{label:"OK"}]);return;}
  const email=$("recoveryEmail")?.value.trim()||"";
  if(!email){showModal("E-Mail fehlt","Bitte gib die E-Mail-Adresse deines BKL-Kontos ein.",[{label:"OK"}]);return;}
  sendRecoveryBtn.disabled=true;
  const redirectTo=signupConfirmationRedirect;
  let error;
  try{({error}=await window.bklSupabase.auth.resetPasswordForEmail(email,{redirectTo}));}
  catch{error={message:"Die Verbindung ist fehlgeschlagen. Bitte versuche es erneut."};}
  finally{sendRecoveryBtn.disabled=false;}
  if(error){showModal("Reset nicht möglich",error.message,[{label:"OK"}]);return;}
  showModal("E-Mail versendet","Wenn zu dieser Adresse ein BKL-Konto besteht, wurde ein Link zum Zurücksetzen des Passworts versendet.",[{label:"OK"}]);
});
const saveRecoveryPasswordBtn=$("saveRecoveryPasswordBtn");
if(saveRecoveryPasswordBtn) saveRecoveryPasswordBtn.addEventListener("click",async()=>{
  const a=$("newRecoveryPassword")?.value||"", b=$("repeatRecoveryPassword")?.value||"";
  if(a.length<8){showModal("Passwort zu kurz","Das neue Passwort muss mindestens 8 Zeichen lang sein.",[{label:"OK"}]);return;}
  if(a!==b){showModal("Passwörter stimmen nicht überein","Bitte gib in beiden Feldern dasselbe neue Passwort ein.",[{label:"OK"}]);return;}
  saveRecoveryPasswordBtn.disabled=true;
  let error;
  try{
    const {data:{session},error:sessionError}=await window.bklSupabase.auth.getSession();
    if(sessionError||!window.bklPasswordRecovery?.matches(session)){
      window.bklPasswordRecovery?.clear();
      showModal("Reset-Link ungültig","Bitte fordere einen neuen Passwort-Link an und öffne diesen aus deinem Posteingang.",[{label:"NEUEN LINK ANFORDERN",action:()=>{modal.close();showPage("forgot-password");}}]);
      return;
    }
    ({error}=await window.bklSupabase.auth.updateUser({password:a}));
    if(!error)window.bklPasswordRecovery.clear();
  }catch{error={message:"Die Verbindung ist fehlgeschlagen. Bitte versuche es erneut."};}
  finally{saveRecoveryPasswordBtn.disabled=false;}
  if(error){showModal("Passwort nicht geändert",error.message,[{label:"OK"}]);return;}
  $("newRecoveryPassword").value=""; $("repeatRecoveryPassword").value="";
  showModal("Passwort geändert","Dein neues Passwort wurde gespeichert. Dein bestehendes Konto und deine Berechtigungen bleiben erhalten.",[{label:"ZUM KONTO",action:()=>{modal.close();showPage("account");}}]);
});

$("cancelRecoveryPasswordBtn")?.addEventListener("click",async()=>{
  if(!window.bklSupabase)return;
  try{
    const {error}=await window.bklSupabase.auth.signOut();
    if(error){showModal("Abbruch fehlgeschlagen","Bitte versuche es erneut.",[{label:"OK"}]);return;}
    window.bklPasswordRecovery?.clear();
    $("newRecoveryPassword").value="";$("repeatRecoveryPassword").value="";
    await syncAuthState();showPage("account");
  }catch{showModal("Abbruch fehlgeschlagen","Bitte versuche es erneut.",[{label:"OK"}]);}
});

const logoutBtn=$("realLogoutBtn");
if(logoutBtn) logoutBtn.addEventListener("click",async()=>{
  clearPrivilegedEventMemory();
  if(window.bklSupabase) await window.bklSupabase.auth.signOut();
  await syncAuthState();
  showPage("account");
});

// The previous browser-local demo is not a real roster.
const adminTeams=[];
function openTeamAdmin(){window.bklOrgaTeams?.open();}
function eur(v){return Number(v||0).toLocaleString("de-DE",{minimumFractionDigits:2,maximumFractionDigits:2})+" €";}
let openBklPaymentPanel;
function openPaymentAdmin(){return openBklPaymentPanel();}
{
let paymentRequestSequence=0;
let paymentTeams=[],paymentSearchState=null,paymentSearchActor=null;
function paymentContext(eventId,actor){
 return demoLoggedIn&&currentAuthUser?.id===actor&&isOrganizerRole()&&!currentProfile?.account_locked&&eventData?._dbId===eventId&&eventData?.type!=="test"&&$("adminPage")?.classList.contains("active-page")&&!$("paymentAdminPanel")?.classList.contains("hidden");
}
const paymentPendingKey=(actor,event,team)=>"bkl-payment-pending-v1:"+JSON.stringify([actor,event,team]);
function pendingPayment(actor,event,team){
 const item=sessionStorage.getItem(paymentPendingKey(actor,event,team));
 if(!item)return null;
 const p=JSON.parse(item);
 if(!p||!["cash","paypal"].includes(p.method)||!Number.isFinite(p.amount)||p.amount<0||typeof p.key!=="string")throw new Error("Unklarer Buchungsstand; bitte prüfen.");
 return p;
}
const uuidBooking=()=>crypto.randomUUID();
async function bklPaymentRpc(eventId, details={}){
 if(!window.bklSupabase||!eventId)throw new Error("Bitte zuerst eine gespeicherte BKL-Veranstaltung auswählen.");
 const {data,error}=await window.bklSupabase.rpc("bkl_regular_payment_admin",{p_event_id:eventId,...details});
 if(error)throw new Error(error.message);
 return Array.isArray(data)?data:[];
}
async function loadPaymentReleaseState(eventId,actor,seq,box){
 if(!box||!paymentContext(eventId,actor))return;
 box.textContent="Versandfreigabe wird geprüft …";
 const read=async enable=>{
  const {data,error}=await window.bklSupabase.rpc("bkl_regular_payment_release_state",{p_event:eventId,p_enable:enable});
  if(error)throw new Error(error.message);
  if(!data||data.event_id!==eventId||typeof data.enabled!=="boolean")throw new Error("Unklare Versandfreigabe.");
  return data;
 };
 const current=()=>seq===paymentRequestSequence&&paymentContext(eventId,actor)&&box.isConnected;
 try{
  const state=await read(false);if(!current())return;
  box.innerHTML='<h3>ZAHLUNG & AUTOMATISCHER MAILVERSAND</h3><p role="status">'+
    (state.enabled?"Für diesen BKL freigeschaltet. Bei vollständigem Startgeld wird die Teilnahme bestätigt und die Bestätigung pro aktivem Mitglied eingeplant.":state.scheduler_ready?"Noch nicht freigeschaltet.":"Automatischer Versanddienst noch nicht bereit.")+'</p>';
  if(demoRole==="master"&&state.can_enable===true){
    const button=document.createElement("button");button.className="btn btn-orange";
    button.textContent="ZAHLUNGSBUCHUNG UND BESTÄTIGUNGSMAILS FREIGEBEN";box.appendChild(button);
    button.onclick=()=>{
      if(!current()||button.disabled||demoRole!=="master")return;
      showModal("Zahlung und Bestätigungsmails aktivieren?", "Für "+String(state.event_name||"diesen BKL")+" werden bei vollständigem Startgeld automatisch Bestätigungsmails an alle aktiven Teammitglieder eingeplant.",[
        {label:"ABBRECHEN"},{label:"FREIGEBEN",action:async()=>{
          modal.close();if(!current()||!button.isConnected||button.disabled||demoRole!=="master")return;
          button.disabled=true;
          try{const updated=await read(true);if(!updated.enabled)throw new Error("Freigabe nicht bestätigt.");if(current())await openServerPaymentAdmin();}
          catch(e){if(current()){box.querySelector("[role=status]").textContent="Freigabe nicht erteilt: "+e.message;button.disabled=false;}}
        }}]);
    };
  }
 }catch(e){if(current())box.textContent="Versandfreigabe nicht verfügbar: "+e.message;}
}
async function openServerPaymentAdmin(){setTimeout(jumpToOpenAdminModule,0);
 $("adminWorkspace")?.classList.add("hidden");$("eventAdminPanel")?.classList.add("hidden");$("teamAdminPanel")?.classList.add("hidden");
 $("paymentAdminPanel")?.classList.remove("hidden");$("paymentAdminDetail")?.classList.add("hidden");
 const list=$("paymentAdminList");list?.classList.remove("hidden");
 $("paymentReleaseControls")?.remove();const releaseBox=document.createElement("section");releaseBox.id="paymentReleaseControls";releaseBox.className="payment-card";releaseBox.setAttribute("aria-live","polite");list?.before(releaseBox);
 if(list)list.textContent="Lade die eingereichten Teams …";
 const seq=++paymentRequestSequence, id=eventData?._dbId,actor=currentAuthUser?.id;
 paymentTeams=[];paymentSearchState=null;paymentSearchActor=null;
 try{
  if(!paymentContext(id,actor)){if(list)list.textContent="Wähle zuerst einen regulären BKL aus. Testzahlungen findest du im privaten Probelauf.";return;}
  await loadPaymentReleaseState(id,actor,seq,releaseBox);
  const rows=await bklPaymentRpc(id);
  if(seq!==paymentRequestSequence||!paymentContext(id,actor))return;
  paymentTeams=rows;paymentSearchState=id;paymentSearchActor=actor;renderPaymentTeams();
 }catch(e){if(list&&seq===paymentRequestSequence&&paymentContext(id,actor))list.textContent="Zahlungen nicht verfügbar: "+e.message;}
}
function renderPaymentTeams(){
 if(!paymentContext(paymentSearchState,paymentSearchActor))return;
 const q=($("paymentAdminSearch")?.value||"").toLowerCase(),f=$("paymentAdminFilter")?.value||"all";
 const confirmed=t=>t.status==="participation_confirmed";
 const paid=t=>confirmed(t)||t.status==="payment_confirmed";
 const match=t=>f==="all"||(f==="payment-open"&&!paid(t))||(f==="payment-confirmed"&&paid(t))||
    (f==="participation-open"&&paid(t)&&!confirmed(t))||(f==="participation-confirmed"&&confirmed(t));
 const rows=paymentTeams.filter(t=>match(t)&&t.name.toLowerCase().includes(q));
 $("paymentOpenBadge").textContent=paymentTeams.filter(t=>!confirmed(t)).length+" OFFEN";
 $("paymentAdminList").innerHTML=rows.map(t=>'<button class="team-admin-card" data-pay-team="'+escapeHtml(t.id)+'"><div><strong>'+escapeHtml(t.name)+'</strong><small>'+Number(t.members)+' Teilnehmer · Soll: '+eur(t.expected)+'</small></div><div class="team-card-right"><small>'+eur(t.paid)+' verbucht</small><small>'+(confirmed(t)?"Teilnahme bestätigt":"Teilnahme offen")+'</small></div></button>').join("")||'<div class="empty-state"><h3>KEINE TEAMS</h3></div>';
 $("paymentAdminList").querySelectorAll("[data-pay-team]").forEach(b=>b.onclick=()=>openPaymentDetail(b.dataset.payTeam));
}
function openPaymentDetail(id){
 const t=paymentTeams.find(x=>x.id===id), eventId=paymentSearchState,actor=paymentSearchActor;if(!t||!eventId||!paymentContext(eventId,actor))return;
 const confirmed=t.status==="participation_confirmed";
 let unresolved=null,invalidPending=false;
 try{unresolved=pendingPayment(actor,eventId,id);}catch(e){invalidPending=true;}
 const bookable=t.booking_enabled===true&&!invalidPending&&(["submitted","payment_open"].includes(t.status)||!!unresolved);
 $("paymentAdminList").classList.add("hidden");$("paymentAdminDetail").classList.remove("hidden");
 const remaining=Math.max(0,Number(t.expected)-Number(t.paid));
 const entry=bookable?'<div class="payment-entry"><label>Zahlungsart<select id="bklPayMethod"><option value="">Bitte wählen</option><option value="cash">Bar</option><option value="paypal">PayPal</option></select></label><label>Eingegangener Betrag<input id="bklPayAmount" type="number" min="0" step="0.01" value="'+remaining.toFixed(2)+'"></label></div><button id="bklBookPayment" class="btn btn-orange">ZAHLUNG VERBUCHEN</button><p class="payment-meta">Erst bei vollständiger Zahlung werden die Teilnahme bestätigt und die E-Mails eingeplant.</p>':(invalidPending||unresolved?"<p>Unklarer Buchungsstand. Bitte vor einer neuen Zahlung prüfen.</p>":confirmed?"<p>Teilnahme bestätigt.</p>":t.booking_enabled!==true?"<p>Zahlungsbuchung für diesen BKL noch nicht freigegeben.</p>":"<p>Dieses Team kann hier noch nicht bestätigt werden.</p>");
 $("paymentDetailContent").innerHTML='<div class="team-detail-head"><h2>'+escapeHtml(t.name)+'</h2></div><div class="payment-card"><h3>Zahlung</h3><p>Soll: <b>'+eur(t.expected)+'</b> · Verbucht: <b>'+eur(t.paid)+'</b> · Offen: <b>'+eur(remaining)+'</b></p>'+entry+'<p id="bklPaymentFeedback" role="status"></p></div><div class="payment-card"><h3>E-Mail-Protokoll</h3><p>'+Number(t.sent)+' vom Maildienst angenommen · '+Number(t.pending)+' ausstehend ('+Number(t.mail_errors)+' mit Versandfehler)</p></div>';
 const button=$("bklBookPayment");
 if(!button)return;
 if(unresolved){
  $("bklPayMethod").value=unresolved.method;$("bklPayAmount").value=unresolved.amount.toFixed(2);
  $("bklPaymentFeedback").textContent="Eine Buchung ist noch ungeklärt. Nur dieselbe Buchung erneut versuchen.";
 }
 button.addEventListener("click",()=>{
  if(button.disabled||!paymentContext(eventId,actor)||paymentSearchState!==eventId||paymentSearchActor!==actor)return;
  const method=$("bklPayMethod").value,raw=$("bklPayAmount").value,amount=Number(raw);
  if(!method||!raw||!Number.isFinite(amount)||amount<0||amount>999999||!$("bklPayAmount").checkValidity()){
    $("bklPaymentFeedback").textContent="Bitte trage Zahlungsart und einen gültigen Betrag ein.";return;
  }
  showModal("Zahlung verbuchen?",eur(amount)+" für "+t.name+".",[{label:"ABBRECHEN"},{label:"VERBUCHEN",action:async()=>{
   modal.close();
   if(button.disabled||!button.isConnected||!paymentContext(eventId,actor)||paymentSearchState!==eventId||paymentSearchActor!==actor)return;
   button.disabled=true;
   try{
    const previous=pendingPayment(actor,eventId,id);
    if(previous&&(previous.method!==method||previous.amount!==amount))
      throw new Error("Zuerst die ungeklärte Buchung mit denselben Daten abgleichen.");
    const booking=previous||{method,amount,key:uuidBooking()};
    const storageKey=paymentPendingKey(actor,eventId,id);
    sessionStorage.setItem(storageKey,JSON.stringify(booking));
    const rows=await bklPaymentRpc(eventId,{p_team_id:id,p_method:method,p_amount:amount,p_request_id:booking.key});
    const updated=rows.find(x=>x.id===id);
    if(updated?.request_receipt!==booking.key||!["booked","already_confirmed_no_booking"].includes(updated.request_outcome))throw new Error("Der Buchungsstatus konnte nicht eindeutig abgerufen werden.");
    sessionStorage.removeItem(storageKey);
    if(!paymentContext(eventId,actor)||paymentSearchState!==eventId||paymentSearchActor!==actor||!button.isConnected)return;
    paymentTeams=paymentTeams.map(x=>x.id===id?updated:x);openPaymentDetail(id);
    $("bklPaymentFeedback").textContent=updated.request_outcome==="already_confirmed_no_booking"?"Das Team war bereits bestätigt. Diese Buchung wurde nicht durchgeführt. Bitte den Zahlungseingang prüfen.":updated.status==="participation_confirmed"?"Teilnahme bestätigt. Versandstatus siehe unten.":"Teilzahlung verbucht. Es wurde keine E-Mail ausgelöst.";
   }catch(e){if(button.isConnected&&paymentContext(eventId,actor)){button.disabled=false;$("bklPaymentFeedback").textContent="Buchung nicht eindeutig bestätigt. Dieselbe Buchung erneut versuchen: "+e.message;}}
  }}]);
 });
}
$("paymentAdminSearch")?.addEventListener("input",renderPaymentTeams);
$("paymentAdminFilter")?.addEventListener("change",renderPaymentTeams);
$("paymentDetailBack")?.addEventListener("click",openServerPaymentAdmin);


openBklPaymentPanel=openServerPaymentAdmin;
}

const RULES_KEY="bkl-v084-rules";
const defaultRulesData={
 version:1, changed:"Noch nicht geändert",
 rules:[
  "Kiste: 20 × 0,5 l.",
  "Mindestalkoholgehalt: 4,7 % vol.",
  "Teamgröße: 2–4 Personen; empfohlen werden 4.",
  "Die Bierkiste darf während des Laufs nicht abgesetzt werden.",
  "Hilfsmittel zum Tragen der Kiste sind nicht erlaubt.",
  "Beim Zieleinlauf müssen alle Flaschen leer sein.",
  "Alle Kronkorken sind mitzuführen und im Ziel vorzuzeigen.",
  "Das Team muss gemeinsam ins Ziel einlaufen."
 ],
 penalties:[
  {id:"p1",name:"Kiste abgesetzt",minutes:5},
  {id:"p2",name:"Hilfsmittel verwendet",minutes:10},
  {id:"p3",name:"Kronkorken fehlen",minutes:2},
  {id:"p4",name:"Checkpoint fehlt",minutes:5}
 ],
 actions:[]
};
let rulesData;
function bklSafeRulesData(raw){
 const fallback=JSON.parse(JSON.stringify(defaultRulesData)),v=raw&&typeof raw==="object"?raw:{};
 return {
   version:typeof v.version==="number"||typeof v.version==="string"?v.version:fallback.version,
   changed:typeof v.changed==="string"?v.changed:fallback.changed,
   rules:Array.isArray(v.rules)?v.rules.filter(x=>typeof x==="string"):fallback.rules,
   penalties:Array.isArray(v.penalties)?v.penalties.filter(x=>x&&typeof x.name==="string").map(x=>({
    id:typeof x.id==="string"?x.id:"",name:x.name,minutes:Number.isFinite(Number(x.minutes))?Number(x.minutes):0
   })):fallback.penalties,
   changeMode:["inform","renew"].includes(v.changeMode)?v.changeMode:null,actions:[]
 };
}
function loadRulesData(){try{rulesData=bklSafeRulesData(JSON.parse(localStorage.getItem(RULES_KEY)));}catch(e){rulesData=bklSafeRulesData(null);}}
function saveRulesData(){localStorage.setItem(RULES_KEY,JSON.stringify(bklSafeRulesData(rulesData)));}
function rulesMaster(){return demoRole==="master";}
let rulesEditor=null, rulesOpenSeq=0, rulesSaving=false;
function rulesCanEdit(){
 return rulesMaster() && !!rulesEditor && rulesEditor.id===eventData?._dbId &&
   rulesEditor.status!=="running" && (rulesEditor.explicit || !["completed","archived"].includes(rulesEditor.status));
}
async function openRulesAdmin(section="rules"){
 const id=eventData?._dbId, seq=++rulesOpenSeq;
 if(!id||!window.bklSupabase)return;
 try{
  const {data,error}=await window.bklSupabase.from("bkl_event_state").select("id,app_data").eq("id",id).single();
  if(seq!==rulesOpenSeq||id!==eventData?._dbId)return;
  if(error)throw error;
  const ev=dbEventToApp(data);
  if(!ev||ev._dbId!==id)throw new Error("Veranstaltung nicht gefunden.");
  const central=ev.rulesDocument;
  rulesData=bklSafeRulesData(central);
  rulesEditor={id,section,status:ev.status,explicit:localStorage.getItem(ADMIN_SELECTED_EVENT_KEY)===id,
    expectedRule:Array.isArray(central?.rules)?{version:central.version,entries:[...central.rules]}:null};
  document.querySelectorAll('input[name="ruleChangeMode"]').forEach(r=>{r.checked=false;});
  const heading={rules:"REGELWERK",penalties:"STRAFENKATALOG",individual:"INDIVIDUELLE STRAFEN"}[section];
  $("rulesPanelTitle").textContent=heading;
  $("rulesFields").classList.toggle("hidden",section!=="rules");
  $("penaltyCatalogFields").classList.toggle("hidden",section!=="penalties");
  $("individualPenaltyArea").classList.toggle("hidden",section!=="individual");
  $("rulesEventName").textContent=(ev.name||"BKL")+" · "+statusLabel(ev.status);
  $("rulesEditNote").textContent=ev.status==="running"?"Regelwerk und Strafenkatalog sind bis zum Rennabschluss gesperrt.":
    !rulesEditor.explicit&&["completed","archived"].includes(ev.status)?"Historischer BKL. Wähle die Veranstaltung unter „BKL wechseln“ ausdrücklich aus, wenn du ihren Katalog bearbeiten willst.":"";
  $("rulesAdminPanel").classList.remove("hidden");$("rulesRoleBadge").textContent=rulesMaster()?"MASTER":"ORGA";
  refreshSetupButtons();renderRulesAdmin();$("rulesAdminPanel").scrollIntoView({behavior:"smooth",block:"start"});
 }catch(e){if(seq===rulesOpenSeq&&id===eventData?._dbId)showModal("Regelwerk nicht geladen",e.message,[{label:"OK"}]);}
}
function captureRulesEditorDraft(){
  document.querySelectorAll("[data-rule-index]").forEach(el=>{const i=Number(el.dataset.ruleIndex);if(rulesData.rules[i]!==undefined)rulesData.rules[i]=el.value;});
  document.querySelectorAll("[data-penalty-name]").forEach(el=>{const i=Number(el.dataset.penaltyName);if(rulesData.penalties[i])rulesData.penalties[i].name=el.value;});
  document.querySelectorAll("[data-penalty-min]").forEach(el=>{const i=Number(el.dataset.penaltyMin);if(rulesData.penalties[i])rulesData.penalties[i].minutes=el.value;});
}
function renderRulesAdmin(){
 $("rulesVersionLabel").textContent="V"+Number(rulesData.version).toFixed(1);$("rulesChangedLabel").textContent=rulesData.changed;
 const master=rulesCanEdit();
 $("rulesEditorList").innerHTML=rulesData.rules.map((r,i)=>`<div class="rule-edit-row"><span>${i+1}</span><textarea data-rule-index="${i}" rows="2" ${master?"":"disabled"}>${escapeHtml(r)}</textarea>${master?`<button data-remove-rule="${i}" class="mini-action">ENTFERNEN</button>`:""}</div>`).join("");
 $("penaltyCatalogList").innerHTML=rulesData.penalties.map((p,i)=>`<div class="penalty-edit-row"><input data-penalty-name="${i}" value="${escapeHtml(p.name)}" ${master?"":"disabled"}><label><input data-penalty-min="${i}" type="number" min="0" step=".5" value="${escapeHtml(p.minutes)}" ${master?"":"disabled"}> Min.</label>${master?`<button data-remove-penalty="${i}" class="mini-action">ENTFERNEN</button>`:""}</div>`).join("");
 $("addRuleBtn").disabled=!master;$("saveRulesBtn").disabled=!master||rulesSaving;$("addPenaltyBtn").disabled=!master;$("savePenaltiesBtn").disabled=!master||rulesSaving;
 document.querySelectorAll('input[name="ruleChangeMode"]').forEach(r=>{
   r.disabled=!master||rulesSaving||(r.value==="reaccept"&&["completed","archived"].includes(rulesEditor?.status));
   if(r.disabled&&r.checked)r.checked=false;
 });
 document.querySelectorAll("[data-remove-rule]").forEach(b=>b.onclick=()=>{if(!rulesCanEdit()||rulesSaving)return;captureRulesEditorDraft();rulesData.rules.splice(Number(b.dataset.removeRule),1);renderRulesAdmin();});
 document.querySelectorAll("[data-remove-penalty]").forEach(b=>b.onclick=()=>{if(!rulesCanEdit()||rulesSaving)return;captureRulesEditorDraft();rulesData.penalties.splice(Number(b.dataset.removePenalty),1);renderRulesAdmin();});
 $("saveRulesBtn").textContent=setupStepDone("rules")?"REGELWERK ALS NEUE VERSION SPEICHERN":"REGELWERK SPEICHERN & ABSCHLIESSEN";
 $("savePenaltiesBtn").textContent=setupStepDone("penalties")?"STRAFENKATALOG SPEICHERN":"STRAFENKATALOG SPEICHERN & ABSCHLIESSEN";
 if(rulesEditor?.section==="individual")renderPenaltyLog().catch(()=>{});
}
$("addRuleBtn")?.addEventListener("click",()=>{if(!rulesCanEdit()||rulesSaving)return;captureRulesEditorDraft();rulesData.rules.push("");renderRulesAdmin();});
$("saveRulesBtn")?.addEventListener("click",async()=>{
 if(!rulesCanEdit()||rulesSaving||rulesEditor.section!=="rules")return;
 const editor=rulesEditor;
 captureRulesEditorDraft();
 const next={...rulesData,rules:rulesData.rules.map(x=>String(x).trim()).filter(Boolean)};
 const modeInput=document.querySelector('input[name="ruleChangeMode"]:checked:not(:disabled)');
 if(!modeInput){showModal("Änderungsart wählen","Bitte ausdrücklich festlegen, ob die neue Fassung nur informiert oder erneute Zustimmung erfordert.",[{label:"OK"}]);return; }
 const mode=modeInput.value==="reaccept"?"renew":"inform";
 if(!next.rules.length){showModal("Regelwerk leer","Bitte mindestens eine Regel eintragen.",[{label:"OK"}]);return;}
 const btn=$("saveRulesBtn");rulesSaving=true;btn.disabled=true;$("savePenaltiesBtn").disabled=true;btn.textContent="SPEICHERT …";
 try{
  if(!window.bklSupabase)throw new Error("Supabase ist nicht verbunden.");
  const {data:published,error}=await window.bklSupabase.rpc("bkl_rules_publish",{p_event:editor.id,p_expected:editor.expectedRule,p_entries:next.rules,p_mode:mode});
  if(error)throw error;
  if(rulesEditor!==editor||eventData?._dbId!==editor.id)return;
  if(!published||!Array.isArray(published.rules))throw new Error("Keine bestätigte neue Regelversion zurückgegeben.");
  rulesData=bklSafeRulesData(published);editor.expectedRule={version:published.version,entries:[...published.rules]};
  document.querySelectorAll('input[name="ruleChangeMode"]').forEach(r=>{r.checked=false;});
  saveRulesData();
  if(!setupStepDone("rules")){await completeBklSetupStep("rules");return;}
  renderRulesAdmin();
  showModal("Regelwerk gespeichert",eventData?.type==="test"?"Das Testregelwerk ist für Orga und Master abrufbar.":`Regelwerk V${Number(published.version).toFixed(1)} gespeichert. ${published.changeMode==="renew"?"Betroffene Teilnehmer müssen die neuen Regeln bestätigen.":"Vorhandene Zustimmungsnachweise bleiben unverändert gültig."}`,[{label:"OK"}]);
 }catch(e){if(rulesEditor===editor&&eventData?._dbId===editor.id)showModal("Speichern fehlgeschlagen",e.message,[{label:"OK"}]);}
 finally{
  rulesSaving=false;
  if(rulesEditor===editor)renderRulesAdmin();
  else if(rulesEditor){$("saveRulesBtn").disabled=$("savePenaltiesBtn").disabled=!rulesCanEdit();}
 }
});
$("addPenaltyBtn")?.addEventListener("click",()=>{if(!rulesCanEdit()||rulesSaving)return;captureRulesEditorDraft();rulesData.penalties.push({id:"p"+Date.now(),name:"",minutes:0});renderRulesAdmin();});

$("savePenaltiesBtn")?.addEventListener("click",async()=>{
 if(!rulesCanEdit()||rulesSaving||rulesEditor.section!=="penalties")return;
 const editor=rulesEditor;
 captureRulesEditorDraft();
 const id=editor.id,catalog=rulesData.penalties.map(p=>({id:p.id,name:String(p.name||"").trim(),minutes:Number(p.minutes)})).filter(p=>p.name);
 const btn=$("savePenaltiesBtn");rulesSaving=true;btn.disabled=true;$("saveRulesBtn").disabled=true;
 try{
  const {error}=await window.bklSupabase.rpc("bkl_penalty_catalog_save",{p_event_id:id,p_catalog:catalog});
  if(error)throw error;
  if(rulesEditor!==editor||eventData?._dbId!==id)return;
  rulesData.penalties=catalog;saveRulesData();
  if(!setupStepDone("penalties")){await completeBklSetupStep("penalties");return;}
  renderRulesAdmin();
  showModal("Strafenkatalog gespeichert","Die Katalogstrafen sind für diesen BKL zentral gespeichert.",[{label:"OK"}]);
 }catch(e){if(rulesEditor===editor&&eventData?._dbId===id)showModal("Speichern nicht möglich",e.message,[{label:"OK"}]);}
 finally{
  rulesSaving=false;
  if(rulesEditor===editor)renderRulesAdmin();
  else if(rulesEditor){$("saveRulesBtn").disabled=$("savePenaltiesBtn").disabled=!rulesCanEdit();}
 }
});
async function bklPenaltyRpc(eventId,action,args={}){
 const {data,error}=await window.bklSupabase.rpc("bkl_race_penalties",{p_event_id:eventId,p_action:action,...args});
 if(error)throw error;return data;
}
let bklPenaltyRead=0;
$("applyPenaltyBtn")?.addEventListener("click",async()=>{
 const id=eventData?._dbId,btn=$("applyPenaltyBtn"),tid=$("penaltyTeamSelect").value;
 if(!id||!tid||btn.disabled)return;
 const catalog=$("penaltySelect").value||null,text=$("customPenaltyMinutes").value.trim().replace(",",".");
 if(catalog&&text){showModal("Strafzeit wählen","Bitte entweder Katalogstrafe oder individuelle Zeit angeben.",[{label:"OK"}]);return;}
 const minutes=Number(text),reason=$("penaltyReason").value.trim();
 if(!catalog&&(!Number.isFinite(minutes)||minutes<=0||!reason)){showModal("Strafzeit unvollständig","Bitte positive Minuten und eine Begründung angeben.",[{label:"OK"}]);return;}
 const seconds=catalog?null:Math.round(minutes*60),key="bkl-penalty:"+JSON.stringify([id,tid,catalog,seconds,reason]);
 let request=sessionStorage.getItem(key);if(!request){request=crypto.randomUUID();sessionStorage.setItem(key,request);}
 btn.disabled=true;
 try{
  await bklPenaltyRpc(id,"apply",{p_team_id:tid,p_penalty_id:request,p_catalog:catalog,p_seconds:seconds,p_reason:reason||null});
  sessionStorage.removeItem(key);
  if(eventData?._dbId!==id)return;
  $("customPenaltyMinutes").value="";$("penaltyReason").value="";
  showModal("Strafzeit gespeichert","Die Strafzeit wird beim Rennabschluss berücksichtigt.",[{label:"OK"}]);
 }catch(e){if(eventData?._dbId===id)showModal("Buchen nicht möglich",e.message,[{label:"OK"}]);}
 finally{if(eventData?._dbId===id)await renderPenaltyLog().catch(()=>{});}
});
async function renderPenaltyLog(){
 const seq=++bklPenaltyRead,id=eventData?._dbId,log=$("penaltyActionLog"),team=$("penaltyTeamSelect"),cat=$("penaltySelect"),btn=$("applyPenaltyBtn");
 if(!log||!team||!cat||!btn)return;
 btn.disabled=true;
 if(!id||!window.bklSupabase){team.replaceChildren();cat.replaceChildren();log.textContent="Kein BKL ausgewählt.";return;}
 const priorTeam=team.value,priorCat=cat.value;
 try{
  const state=await bklPenaltyRpc(id,"list");if(seq!==bklPenaltyRead||id!==eventData?._dbId)return;
  team.innerHTML=(state.teams||[]).map(t=>'<option value="'+esc(t.id)+'">'+esc(t.name)+'</option>').join("");
  cat.innerHTML='<option value="">Individuelle Strafe</option>'+(state.catalog||[]).map(p=>'<option value="'+esc(p.id)+'">'+esc(p.name)+' · +'+esc(p.minutes)+' Min.</option>').join("");
  if([...team.options].some(o=>o.value===priorTeam))team.value=priorTeam;
  if([...cat.options].some(o=>o.value===priorCat))cat.value=priorCat;
  btn.disabled=!state.running||!team.options.length;
  log.innerHTML='<h3 class="admin-section-title">STRAFENPROTOKOLL</h3>'+((state.penalties||[]).map(p=>'<div class="penalty-log-row"><strong>'+esc(p.team)+' · +'+esc(p.seconds)+' Sek.'+(p.removed?' (zurückgenommen)':'')+'</strong><small>'+esc(p.title)+' · '+esc(p.reason)+'</small>'+(state.running&&!p.removed?'<button type="button" class="mini-action" data-correct-penalty="'+esc(p.id)+'">STRAFZEIT ZURÜCKNEHMEN</button>':'')+'</div>').join("")||'<p class="payment-meta">Noch keine Strafzeit gespeichert.</p>');
  log.querySelectorAll("[data-correct-penalty]").forEach(b=>b.onclick=async()=>{
   if(id!==eventData?._dbId||b.disabled)return;
   const reason=prompt("Warum wird die Strafzeit zurückgenommen?");if(!reason?.trim())return;
   b.disabled=true;
   try{await bklPenaltyRpc(id,"remove",{p_penalty_id:b.dataset.correctPenalty,p_reason:reason.trim()});await renderPenaltyLog();}
   catch(e){b.disabled=false;showModal("Korrektur nicht möglich",e.message,[{label:"OK"}]);}
  });
 }catch(e){if(seq===bklPenaltyRead&&id===eventData?._dbId){team.replaceChildren();cat.replaceChildren();log.textContent="Strafzeiten nicht verfügbar: "+e.message;}}
}

loadRulesData();
// V0.9.9.4: Veranstaltungsbezogene Regelwerke werden zentral aus Supabase geladen.
async function fetchRulesFromSupabase(eventId, forAdmin=false){
 if(!eventId||!window.bklSupabase){if(forAdmin)showModal("Keine Veranstaltung","Bitte zuerst einen BKL auswählen.",[{label:"OK"}]);return null;}
 const {data,error}=await window.bklSupabase.rpc("bkl_rules_get",{p_event_id:eventId});
 if(error){if(forAdmin)showModal("Regelwerk nicht geladen","Supabase: "+error.message,[{label:"OK"}]);throw error;}
 if(data && typeof data==="object" && Array.isArray(data.rules)){
  if(forAdmin){rulesData=bklSafeRulesData(data);renderRulesAdmin();}
  return data;
 }
 // Noch kein Regelwerk für diesen BKL zentral hinterlegt: kein lokales Regelwerk als veröffentlicht ausgeben.
 if(forAdmin){
  loadRulesData();renderRulesAdmin();
  showModal("Noch kein Regelwerk in Supabase","Für diesen BKL wurde noch kein Regelwerk zentral gespeichert. Die im Browser vorhandenen Regeln wurden als Entwurf geladen. Prüfe sie und klicke auf REGELWERK ALS NEUE VERSION SPEICHERN.",[{label:"OK"}]);
 }
 return null;
}
document.querySelectorAll("#publicRulesOpen, [data-public-rules]").forEach(button=>button.addEventListener("click",async()=>{
 const ev=publicEvent()||eventData;
 try{
  const data=await fetchRulesFromSupabase(ev?._dbId);
  const entries=Array.isArray(data?.rules)?data.rules.filter(r=>String(r).trim()):[];
  showModal("Vollständiges Regelwerk"+(data?.version?" · V"+Number(data.version).toFixed(1):""),entries.length?entries.map((r,i)=>`${i+1}. ${r}`).join("\n\n"):"Für diese Veranstaltung ist noch kein Regelwerk veröffentlicht.",[{label:"SCHLIESSEN"}]);
  const body=document.getElementById("modalText");if(body)body.style.whiteSpace="pre-line";
 }catch(e){showModal("Regelwerk nicht verfügbar","Das Regelwerk konnte nicht aus Supabase geladen werden: "+e.message,[{label:"OK"}]);}
}));

const ROUTE_MAP_BUCKET="bkl-route-maps";
function safeRouteFileName(name){return String(name||"strecke.jpg").toLowerCase().replace(/[^a-z0-9._-]+/g,"-").replace(/^-+|-+$/g,"")||"strecke.jpg"}
async function openRouteMapAdmin(){
  $("routeMapAdminPanel").classList.remove("hidden"); renderCurrentRouteMap(); await loadRouteMapLibrary(); refreshSetupButtons(); jumpToPanel($("routeMapAdminPanel"));
}
function renderCurrentRouteMap(){
 const h=$("routeMapCurrent"); if(!h)return; const m=eventData?.routeMap;
 h.innerHTML=m?.url?`<div class="route-map-preview"><img src="${escapeHtml(m.url)}" alt="Aktuelle Streckenkarte"><div><strong>AKTUELLE STRECKENKARTE</strong><small>${escapeHtml(m.name||"Streckenkarte")}</small></div></div>`:'<div class="empty-state"><h3>NOCH KEINE STRECKENKARTE</h3><p>Lade eine Karte hoch oder wähle unten eine vorhandene Karte.</p></div>';
}
async function selectRouteMap(map){
 if(!eventData?._dbId)return;
 const prev=eventData.routeMap;
 if(prev?.url===map.url&&prev?.path===map.path)return;
 eventData.routeMap=map; eventData.setupProgress={...(eventData.setupProgress||{}),route:false,checkpoints:false,bonus:false};
 await saveSharedEventData(eventData); renderCurrentRouteMap(); syncEventOverview(); applyEventRouteMap();
 showModal("Streckenkarte übernommen","Die Karte wurde diesem BKL zugeordnet. Checkpoint- und Bonuspositionen müssen anschließend geprüft und erneut abgeschlossen werden.",[{label:"OK"}]);
}
async function uploadRouteMap(){
 const f=$("routeMapFile")?.files?.[0]; if(!f){showModal("Datei fehlt","Bitte zuerst eine JPG-, PNG- oder WebP-Datei auswählen.",[{label:"OK"}]);return;}
 if(!/^image\/(jpeg|png|webp)$/.test(f.type)){showModal("Dateiformat nicht unterstützt","Erlaubt sind JPG, PNG und WebP.",[{label:"OK"}]);return;}
 if(f.size>12*1024*1024){showModal("Datei zu groß","Die Streckenkarte darf maximal 12 MB groß sein.",[{label:"OK"}]);return;}
 const path=`${eventData._dbId}/${Date.now()}-${safeRouteFileName(f.name)}`; const btn=$("routeMapUploadBtn");btn.disabled=true;const old=btn.textContent;btn.textContent="LÄDT HOCH …";
 try{const {error}=await window.bklSupabase.storage.from(ROUTE_MAP_BUCKET).upload(path,f,{cacheControl:"3600",upsert:false});if(error)throw error;const {data}=window.bklSupabase.storage.from(ROUTE_MAP_BUCKET).getPublicUrl(path);await selectRouteMap({bucket:ROUTE_MAP_BUCKET,path,url:data.publicUrl,name:f.name});await loadRouteMapLibrary();}
 catch(e){showModal("Upload nicht möglich",e.message,[{label:"OK"}]);}finally{btn.disabled=false;btn.textContent=old;}
}
async function loadRouteMapLibrary(){
 const h=$("routeMapLibrary");if(!h||!window.bklSupabase)return; const {data,error}=await window.bklSupabase.storage.from(ROUTE_MAP_BUCKET).list("",{limit:100,sortBy:{column:"created_at",order:"desc"}});
 // Bucket uses event folders. List each folder and flatten image objects.
 if(error){h.innerHTML=`<p class="payment-meta">${escapeHtml(error.message)}</p>`;return;} let files=[];
 for(const folder of (data||[]).filter(x=>!x.metadata)){const r=await window.bklSupabase.storage.from(ROUTE_MAP_BUCKET).list(folder.name,{limit:100,sortBy:{column:"created_at",order:"desc"}});if(!r.error)files.push(...(r.data||[]).filter(x=>x.metadata).map(x=>({...x,path:folder.name+"/"+x.name})));}
 if(!files.length){h.innerHTML='<div class="empty-state"><p>Noch keine Streckenkarten hochgeladen.</p></div>';return;}
 h.innerHTML=files.map((f,i)=>{const u=window.bklSupabase.storage.from(ROUTE_MAP_BUCKET).getPublicUrl(f.path).data.publicUrl;return `<button class="route-map-library-item" data-route-lib="${i}"><img src="${escapeHtml(u)}" alt="Streckenkarte"><span>${escapeHtml(f.name)}</span></button>`}).join("");
 h.querySelectorAll("[data-route-lib]").forEach(b=>b.onclick=()=>{const f=files[Number(b.dataset.routeLib)],u=window.bklSupabase.storage.from(ROUTE_MAP_BUCKET).getPublicUrl(f.path).data.publicUrl;selectRouteMap({bucket:ROUTE_MAP_BUCKET,path:f.path,url:u,name:f.name});});
}
function applyEventRouteMap(){
 for(const [img,url] of [
  [$("publicRouteImage"),publicEvent()?.routeMap?.url],
  [document.querySelector("#liveMapEditor>img"),eventData?.routeMap?.url],
  [$("setupRouteMapImage"),eventData?.routeMap?.url],
 ]){
  if(!img)continue;
  if(url){img.src=url;img.classList.remove("hidden");}
  else {img.removeAttribute("src");img.classList.add("hidden");}
 }
}
$("routeMapUploadBtn")?.addEventListener("click",uploadRouteMap);

let routeData, routeDraft=null;
function newToken(){let a=new Uint8Array(18);crypto.getRandomValues(a);return [...a].map(x=>x.toString(16).padStart(2,"0")).join("")}
function routeSetupMayEdit(){
 return demoLoggedIn&&isOrganizerRole()&&!!eventData?._dbId&&
   ["draft","published","registration-open","registration-closed"].includes(eventData.status)&&!eventData.actualStart&&
   eventData.setupProgress?.route===true;
}
function hasUnsavedRoute(){
 return !!routeDraft?.dirty&&routeDraft.eventId===eventData?._dbId&&routeDraft.viewer===currentAuthUser?.id;
}
function routeEditorAvailable(){
 return routeSetupMayEdit()&&routeQrAdminCurrent(eventData)&&!bklSetupInFlight.has(eventData._dbId)&&!routeQrPending.has(eventData._dbId);
}
function markRouteEdited(){
 if(!routeDraft||routeDraft.eventId!==eventData?._dbId)return;
 routeDraft.dirty=true;
 ++routeQrViewGeneration;
 $("qrView")?.classList.add("hidden");
 refreshSetupButtons();
 syncAdminModuleVisibility();
}
function openRouteAdmin(){loadEventCheckpointConfig();++routeQrViewGeneration;$("routeAdminPanel").classList.remove("hidden");$("qrView").classList.add("hidden");renderRoute();renderSetupMap();applyEventRouteMap();refreshSetupButtons();jumpToPanel($("routeAdminPanel"))}
function renderRoute(){
 $("cpCount").textContent=routeData.checkpoints.length+" CHECKPOINTS";
 if($("cpDesiredCount")){$("cpDesiredCount").value=routeData.checkpoints.length;$("cpDesiredCount").disabled=!routeSetupMayEdit();}
 if($("generateAllCheckpointQr"))$("generateAllCheckpointQr").textContent="ALLE CHECKPOINT-QR-CODES ERSETZEN";
 $("cpList").innerHTML=routeData.checkpoints.map((c,i)=>{const placed=(mapData?.checkpoints||[]).some(m=>m.routeId===c.id);return `<div class="cp-card"><b>${i+1}</b><div><input data-n="${c.id}" value="${escapeHtml(c.name)}"><input data-l="${c.id}" value="${escapeHtml(c.location||"")}" placeholder="Standort / Hinweis (optional)"><small>${c.token&&!hasUnsavedRoute()?"QR-Code vorhanden":"QR-Code nach dem Speichern"} · Position ${placed?"✓ gesetzt":"✕ offen"}</small></div><div><button class="mini-action" data-q="${c.id}">QR</button><button class="mini-action" data-pos="${c.id}">${placed?"POSITION VERSCHIEBEN":"POSITION SETZEN"}</button><button class="mini-action" data-u="${c.id}" ${i<1?"disabled":""}>↑</button><button class="mini-action" data-d="${c.id}" ${i===routeData.checkpoints.length-1?"disabled":""}>↓</button><button class="mini-action" data-r="${c.id}">QR NEU</button></div></div>`}).join("");
 document.querySelectorAll("[data-n]").forEach(e=>e.onchange=()=>editCp(e.dataset.n,"name",e.value));document.querySelectorAll("[data-l]").forEach(e=>e.onchange=()=>editCp(e.dataset.l,"location",e.value));
 document.querySelectorAll("[data-time]").forEach(e=>e.onchange=()=>setB(e.dataset.time,"timeLimitSeconds",Math.max(1,Math.min(3600,Math.round(Number(e.value)||30)))));document.querySelectorAll("[data-q]").forEach(e=>e.onclick=()=>showQR(e.dataset.q));document.querySelectorAll("[data-pos]").forEach(e=>e.onclick=()=>beginCheckpointPosition(e.dataset.pos));document.querySelectorAll("[data-u]").forEach(e=>e.onclick=()=>moveCp(e.dataset.u,-1));document.querySelectorAll("[data-d]").forEach(e=>e.onclick=()=>moveCp(e.dataset.d,1));document.querySelectorAll("[data-r]").forEach(e=>e.onclick=()=>regenCp(e.dataset.r));
}
function editCp(id,k,v){
 const c=routeData.checkpoints.find(x=>x.id===id);
 if(!routeEditorAvailable()||!c||c[k]===v.trim())return;
 c[k]=v.trim();markRouteEdited();
}
function moveCp(id,d){
 if(!routeEditorAvailable())return;
 const i=routeData.checkpoints.findIndex(x=>x.id===id),j=i+d;
 if(i<0||j<0||j>=routeData.checkpoints.length)return;
 [routeData.checkpoints[i],routeData.checkpoints[j]]=[routeData.checkpoints[j],routeData.checkpoints[i]];
 markRouteEdited();renderRoute();
}
function regenCp(id){confirmRouteQrReplacement("checkpoint",id)}
function setCheckpointCount(value){
 if(!routeEditorAvailable()){renderRoute();return;}
 const n=Math.max(1,Math.min(30,Math.floor(Number(value)||1)));
 if(n===routeData.checkpoints.length){renderRoute();return;}
 while(routeData.checkpoints.length<n){
  const i=routeData.checkpoints.length+1;
  routeData.checkpoints.push({id:"cp-"+crypto.randomUUID(),name:"Checkpoint "+i,location:"",token:null});
 }
 if(routeData.checkpoints.length>n){
  const removed=new Set(routeData.checkpoints.slice(n).map(c=>c.id));
  routeData.checkpoints=routeData.checkpoints.slice(0,n);
  mapData.checkpoints=mapData.checkpoints.filter(m=>!removed.has(m.routeId));
  if(!mapData.checkpoints.some(m=>m.id===mapData.selected)&&mapData.selected!=="target")mapData.selected=null;
 }
 stopSetupMap();markRouteEdited();renderRoute();renderSetupMap();
}
function beginCheckpointPosition(routeId){
 if(!routeEditorAvailable()||!routeData.checkpoints.some(c=>c.id===routeId))return;
 beginSetupMap(mapData.checkpoints.find(p=>p.routeId===routeId)?.id||"map-"+routeId);
 $("setupMapEditor")?.scrollIntoView({behavior:"smooth",block:"center"});
}
function qrPayload(token){
  return "https://s44sfh9hr7-wq.github.io/BKL-App/?scan="+encodeURIComponent(token);
}
function qrGraphic(value){
  const id="qr-"+Math.random().toString(36).slice(2);
  setTimeout(()=>renderQrCanvas(id,value),0);
  return `<canvas id="${id}" class="qr-real" width="460" height="460" role="img" aria-label="QR-Code"></canvas>`;
}
function renderQrCanvas(id,value){
  const canvas=document.getElementById(id);
  if(!canvas) return;
  const ctx=canvas.getContext("2d");
  try{
    const core=window.BKLQRCodeCore;
    if(!core?.QRCode) throw new Error("Lokaler QR-Generator nicht geladen");
    const qr=new core.QRCode(0,core.QRErrorCorrectLevel.M);
    qr.addData(String(value)); qr.make();
    const n=qr.getModuleCount(), quiet=4, total=n+quiet*2, size=460, cell=size/total;
    ctx.fillStyle="#fff"; ctx.fillRect(0,0,size,size);
    ctx.fillStyle="#000";
    for(let r=0;r<n;r++) for(let c=0;c<n;c++) if(qr.isDark(r,c)){
      const x=Math.floor((c+quiet)*cell), y=Math.floor((r+quiet)*cell);
      const x2=Math.ceil((c+quiet+1)*cell), y2=Math.ceil((r+quiet+1)*cell);
      ctx.fillRect(x,y,x2-x,y2-y);
    }
  }catch(e){
    console.error("QR-Erzeugung fehlgeschlagen",e);
    ctx.fillStyle="#fff";ctx.fillRect(0,0,460,460);ctx.fillStyle="#111";ctx.font="22px sans-serif";
    ctx.textAlign="center";ctx.fillText("QR-CODE KONNTE NICHT",230,215);ctx.fillText("ERZEUGT WERDEN",230,245);
  }
}
const routeQrPending=new Set();
let routeQrViewGeneration=0;
function routeQrEventLabel(ev){
 return [ev.name||"BKL",formatEventDate(ev,false),ev.type==="test"?"Privater Test-BKL":"Regulärer BKL"].join(" · ");
}
function routeQrAdminCurrent(ev){
 return !!ev?._dbId&&ev===eventData&&isOrganizerRole()&&demoLoggedIn&&
   $("adminPage")?.classList.contains("active-page")&&!$("routeAdminPanel")?.classList.contains("hidden");
}
function showQR(id){
 const ev=eventData;
 if(!routeQrAdminCurrent(ev))return;
 const c=id==="target"?{name:"ZIEL",token:routeData.target}:routeData.checkpoints.find(x=>x.id===id);
 if(!ev.setupProgress?.checkpoints||!c?.token||hasUnsavedRoute()){
  showModal("QR noch nicht verfügbar","Speichere zuerst die Checkpoint-Einrichtung.",[{label:"OK"}]);return;
 }
 ++routeQrViewGeneration;
 $("qrView").classList.remove("hidden");
 $("qrContent").innerHTML=`<span class="eyebrow">${escapeHtml(routeQrEventLabel(ev))}</span><h2>${escapeHtml(c.name)}</h2>${qrGraphic(qrPayload(c.token))}<p class="payment-meta">Vorschau. Verwende für das Rennen nur die geprüfte Druckansicht.</p>${id==="target"?'<button id="targetRegen" class="btn btn-outline">ZIEL-QR NEU ERZEUGEN</button>':""}`;
 $("targetRegen")?.addEventListener("click",()=>confirmRouteQrReplacement("target"));
 $("qrView").scrollIntoView({behavior:"smooth"});
}
function confirmRouteQrReplacement(scope,checkpoint=null){
 const ev=eventData, eventId=ev?._dbId;
 if(!routeQrAdminCurrent(ev)||routeQrPending.has(eventId))return;
 if(!["draft","published","registration-open","registration-closed"].includes(ev.status)||ev.actualStart){
  showModal("QR-Ersatz nicht möglich","QR-Codes können nur vor dem Rennstart ersetzt werden.",[{label:"OK"}]);return;
 }
 if(!ev.setupProgress?.checkpoints||!ev.checkpointConfig||hasUnsavedRoute()||bklSetupInFlight.has(eventId)){
  showModal("Strecke noch nicht gespeichert","Schließe zuerst die Checkpoint-Einrichtung ab.",[{label:"OK"}]);return;
 }
 const source=ev.checkpointConfig, expected=cloneCheckpointValue(source);
 const station=scope==="target"?"Ziel":scope==="all_checkpoints"?"alle Checkpoints":source.checkpoints.find(c=>c.id===checkpoint)?.name;
 if(!station)return;
 const generation=routeQrViewGeneration;
 showModal("QR-Codes ersetzen?",`Die bisherigen Codes für „${station}“ werden ungültig. Andere Stationen bleiben unverändert.`,[
  {label:"ABBRECHEN"},{label:"ERSETZEN",action:async()=>{
   if(!routeQrAdminCurrent(ev)||!ev.setupProgress?.checkpoints||hasUnsavedRoute()||ev.checkpointConfig!==source||
      routeQrPending.has(eventId)||bklSetupInFlight.has(eventId))return;
   routeQrPending.add(eventId);
   modal.close();
   try{
    const {data,error}=await window.bklSupabase.rpc("bkl_replace_route_qr",{
     p_event:eventId,p_scope:scope,p_checkpoint:checkpoint,p_expected:expected
    });
    if(error)throw error;
    if(!Array.isArray(data?.checkpoints)||!data.target)throw new Error("QR-Stand konnte nicht bestätigt werden. Bitte lade die Veranstaltung neu.");
    if(!routeQrAdminCurrent(ev)||ev.checkpointConfig!==source||!ev.setupProgress?.checkpoints)return;
    ev.checkpointConfig=data;
    storeCommittedRouteEvent(ev);
    loadEventCheckpointConfig();
    renderRoute();
    if(generation!==routeQrViewGeneration){$("qrView").classList.add("hidden");return;}
    if(scope==="all_checkpoints"){
     $("qrView").classList.add("hidden");
     showModal("Checkpoint-QRs ersetzt","Die neuen Codes stehen in der Druckansicht. Der Ziel-QR bleibt gültig.",[{label:"OK"}]);
    }else showQR(scope==="target"?"target":checkpoint);
   }catch(e){
    if(routeQrAdminCurrent(ev)&&generation===routeQrViewGeneration)
     showModal("QR-Ersatz nicht bestätigt",e.message||"Bitte lade die Veranstaltung neu und prüfe den gespeicherten Stand.",[{label:"OK"}]);
   }finally{routeQrPending.delete(eventId);}
  }}]);
}
async function fetchIssuedRouteQr(eventId){
 const {data,error}=await window.bklSupabase.rpc("bkl_route_print_snapshot",{p_event:eventId});
 if(error)throw error;
 if(data?.event_id!==eventId||!Array.isArray(data.codes)||data.codes.length<2)
  throw new Error("Die gespeicherten Strecken-Codes konnten nicht bestätigt werden.");
 return {label:routeQrEventLabel(data),codes:data.codes};
}

async function showIssuedRouteQr(){
 const ev=eventData;
 if(!routeQrAdminCurrent(ev))return;
 if(hasUnsavedRoute()||bklSetupInFlight.has(ev._dbId)){
  showModal("Strecke noch nicht gespeichert","Speichere zuerst die Checkpoint-Einrichtung.",[{label:"OK"}]);return;
 }
 const generation=++routeQrViewGeneration;
 const current=()=>routeQrAdminCurrent(ev)&&generation===routeQrViewGeneration;
 $("qrView").classList.add("hidden");
 try{
  const sheet=await fetchIssuedRouteQr(ev._dbId);
  if(!current())return;
  $("qrView").classList.remove("hidden");
  $("qrContent").innerHTML=`<span class="eyebrow">${escapeHtml(sheet.label)}</span><h2>STRECKEN-QR-CODES</h2><div class="qr-all">${sheet.codes.map(c=>`<div><small>${escapeHtml(sheet.label)}</small><h3>${escapeHtml(c.name)}</h3>${qrGraphic(qrPayload(c.token))}<small>${escapeHtml(c.location||"")}</small></div>`).join("")}</div><button id="routeQrPrint" class="btn btn-orange">DRUCKEN</button>`;
  $("routeQrPrint").onclick=async e=>{
   const button=e.currentTarget;
   if(!current()||button.disabled)return;
   button.disabled=true;
   try{
    const latest=await fetchIssuedRouteQr(ev._dbId);
    if(!current())return;
    if(JSON.stringify(latest)!==JSON.stringify(sheet)){
     $("qrView").classList.add("hidden");
     throw new Error("Die Codes wurden inzwischen geändert. Öffne die Druckansicht erneut.");
    }
    window.print();
   }catch(err){
    if(current())showModal("Drucken nicht möglich",err.message,[{label:"OK"}]);
   }finally{button.disabled=false;}
  };
  $("qrView").scrollIntoView({behavior:"smooth"});
 }catch(e){if(current())showModal("Druckansicht nicht verfügbar",e.message,[{label:"OK"}]);}
}
$("cpDesiredCount")?.addEventListener("change",e=>setCheckpointCount(e.target.value));
$("generateAllCheckpointQr")?.addEventListener("click",()=>confirmRouteQrReplacement("all_checkpoints"));
$("targetQr")?.addEventListener("click",()=>showQR("target"));$("appQrBtn")?.addEventListener("click",()=>{++routeQrViewGeneration;const u="https://s44sfh9hr7-wq.github.io/BKL-App/";$("qrView").classList.remove("hidden");$("qrContent").innerHTML=`<span class="eyebrow">DAUERHAFTER BKL-APP-QR</span><h2>BKL-APP ÖFFNEN</h2>${qrGraphic(u)}<p class="qr-token">${u}</p><p class="payment-meta">Für Plakate, Banner, Flyer und Werbung. Dieser QR bleibt unverändert.</p><button class="btn btn-orange" onclick="window.print()">DRUCKEN</button>`;$("qrContent").querySelector("canvas")?.scrollIntoView({block:"center",inline:"nearest"});});$("qrClose")?.addEventListener("click",()=>{++routeQrViewGeneration;$("qrView").classList.add("hidden");});
$("qrAll")?.addEventListener("click",showIssuedRouteQr);



const BONUS_KEY="bkl-v086-bonus";let bonusData;
function saveBonus(){

 if(eventData?._dbId){writeBonusConfigToEvent();}
}
function loadEventBonusConfig(){
 // Bonusdaten sind optional. Ein defekter oder alter Eintrag darf nie den BKL ausblenden.
 const cfg=eventData?.bonusConfig;
 const stations=Array.isArray(cfg?.stations)?cloneCheckpointValue(cfg.stations):[];
 bonusData={stations:stations.filter(s=>s&&typeof s==="object"),noBonus:cfg?.noBonus===true};
 bonusData.stations.forEach((s,i)=>{
  if(!s.token)s.token=newToken();
  if(!s.codeLabel)s.codeLabel="B"+(i+1);
  if(!Number.isFinite(Number(s.timeLimitSeconds))||Number(s.timeLimitSeconds)<1)s.timeLimitSeconds=30;
 });
 try{localStorage.removeItem(BONUS_KEY);}catch(_){}
}
function writeBonusConfigToEvent(){
 if(eventData?._dbId)eventData.bonusConfig=cloneCheckpointValue(bonusData);
}
async function syncBonusQrTokens(){
 if(!window.bklSupabase||!eventData?._dbId)throw new Error("Supabase oder Veranstaltung fehlt");
 const stations=bonusData.stations.map(s=>({id:s.id,token:s.token,name:s.name,description:s.location||"",segment_number:Number(s.segment)||1,bonus_type:s.type||"find",bonus_seconds:Math.round((Number(s.bonus)||0)*60),is_active:!!s.active,prerequisite_ref_id:s.prerequisite||null,question:s.question||"",answers:s.answers||["","",""],correct:Number(s.correct)||0,time_limit_seconds:Math.max(1,Math.min(3600,Number(s.timeLimitSeconds)||30))}));
 const {error}=await window.bklSupabase.rpc("bkl_sync_bonus_stations",{p_event_id:eventData._dbId,p_stations:stations});
 if(error)throw error;
}
async function openBonusQR(id){
 const s=bonusData.stations.find(x=>x.id===id);
 if(!s||!eventData?._dbId){showModal("Keine Veranstaltung","Bitte zuerst den zugehörigen BKL auswählen.",[{label:"OK"}]);return;}
 if(!s.active){showModal("Bonusstation inaktiv","Aktiviere die Bonusstation, bevor du den QR-Code druckst.",[{label:"OK"}]);return;}
 if(!s.token){s.token=newToken();saveBonus();}
 try{
  writeBonusConfigToEvent();
  await saveSharedEventData(eventData);
  await syncBonusQrTokens();
 }catch(e){showModal("QR-Code nicht gespeichert",e.message,[{label:"OK"}]);return;}
 const eventName=eventData.shortName||eventData.name||"BKL";
 const label=s.codeLabel||"B"+(bonusData.stations.findIndex(x=>x.id===id)+1);
 const view=$("bonusQrView");
 $("bonusQrContent").innerHTML=`<div class="bonus-print-sheet"><span class="eyebrow">${escapeHtml(eventName)}</span><h2>BONUSSTATION ${label}</h2><h3>${escapeHtml(s.name||label)}</h3>${qrGraphic(qrPayload(s.token))}<p class="bonus-print-label">${escapeHtml(eventName)} · ${label}</p></div><button class="btn btn-orange" id="bonusQrPrint">DRUCKEN</button>`;
 view.classList.remove("hidden");
 $("bonusQrPrint").onclick=()=>window.print();
 view.scrollIntoView({behavior:"smooth",block:"start"});
}
function loadBonus(){bonusData={stations:[],noBonus:false};try{localStorage.removeItem(BONUS_KEY);}catch(_){}}
function openBonusAdmin(){$("bonusAdminPanel").classList.remove("hidden");$("bonusQrView")?.classList.add("hidden");renderBonus();$("noBonusStations").checked=!!bonusData.noBonus;refreshSetupButtons();jumpToPanel($("bonusAdminPanel"))}
function setB(id,k,v){let s=bonusData.stations.find(x=>x.id===id);if(s){s[k]=v;saveBonus();invalidateSetupStep("bonus")}}
function renderBonus(){
 $("bonusCount").textContent=bonusData.stations.filter(s=>s.active).length+" AKTIV";
 $("bonusList").innerHTML=bonusData.stations.map(s=>`<div class="bonus-card"><div class="bonus-head"><strong>${s.name}</strong><label><input data-act="${s.id}" type="checkbox" ${s.active?"checked":""}> AKTIV</label></div><div class="bonus-grid"><label>Name<input data-name="${s.id}" value="${s.name}"></label><label>Abschnitt<input data-seg="${s.id}" value="${s.segment}"></label><label>Typ<select data-type="${s.id}"><option value="find" ${s.type==="find"?"selected":""}>Finde mich</option><option value="quiz" ${s.type==="quiz"?"selected":""}>Quiz</option></select></label><label>Bonuszeit (Min.)<input data-min="${s.id}" type="number" step=".5" value="${s.bonus}"></label><label>Tatsächlicher Standort<input data-loc="${s.id}" value="${s.location}"></label><label>Voraussetzung<select data-pre="${s.id}"><option value="">Keine</option>${routeData.checkpoints.map(c=>`<option value="${c.id}" ${s.prerequisite===c.id?"selected":""}>${c.name}</option>`).join("")}</select></label></div><div class="quiz-fields ${s.type==="quiz"?"":"hidden"}"><label>Quizfrage<input data-q="${s.id}" value="${s.question}"></label>${[0,1,2].map(n=>`<label><input type="radio" name="c-${s.id}" data-c="${s.id}" value="${n}" ${s.correct===n?"checked":""}> Antwort ${n+1}<input data-a="${s.id}|${n}" value="${s.answers[n]}"></label>`).join("")}<label>Antwortzeit (Sekunden)<input data-time="${s.id}" type="number" min="1" max="3600" step="1" value="${Number(s.timeLimitSeconds)||30}"></label><small>Ein Versuch pro Team · falsch/Timeout: kein Bonus, keine Strafe.</small></div><div class="bonus-actions"><button class="mini-action" data-qr="${s.id}">QR</button><button class="mini-action" data-del="${s.id}">ENTFERNEN</button></div></div>`).join("");
 document.querySelectorAll("[data-name]").forEach(e=>e.onchange=()=>setB(e.dataset.name,"name",e.value.trim()));document.querySelectorAll("[data-seg]").forEach(e=>e.onchange=()=>setB(e.dataset.seg,"segment",e.value.trim()));document.querySelectorAll("[data-min]").forEach(e=>e.onchange=()=>setB(e.dataset.min,"bonus",Number(e.value)));document.querySelectorAll("[data-loc]").forEach(e=>e.onchange=()=>setB(e.dataset.loc,"location",e.value.trim()));document.querySelectorAll("[data-pre]").forEach(e=>e.onchange=()=>setB(e.dataset.pre,"prerequisite",e.value));document.querySelectorAll("[data-time]").forEach(e=>e.onchange=()=>setB(e.dataset.time,"timeLimitSeconds",Math.max(1,Math.min(3600,Math.round(Number(e.value)||30)))));document.querySelectorAll("[data-q]").forEach(e=>e.onchange=()=>setB(e.dataset.q,"question",e.value));document.querySelectorAll("[data-c]").forEach(e=>e.onchange=()=>setB(e.dataset.c,"correct",Number(e.value)));document.querySelectorAll("[data-a]").forEach(e=>e.onchange=()=>{let [id,n]=e.dataset.a.split("|"),s=bonusData.stations.find(x=>x.id===id);s.answers[+n]=e.value;saveBonus()});document.querySelectorAll("[data-type]").forEach(e=>e.onchange=()=>{setB(e.dataset.type,"type",e.value);renderBonus()});document.querySelectorAll("[data-act]").forEach(e=>e.onchange=()=>{let s=bonusData.stations.find(x=>x.id===e.dataset.act);if(e.checked&&bonusData.stations.some(x=>x!==s&&x.active&&x.segment===s.segment)){showModal("Abschnitt belegt","Pro Abschnitt darf nur eine Bonusstation aktiv sein.",[{label:"OK"}]);renderBonus();return}s.active=e.checked;saveBonus();renderBonus()});document.querySelectorAll("[data-del]").forEach(e=>e.onclick=()=>{bonusData.stations=bonusData.stations.filter(x=>x.id!==e.dataset.del);saveBonus();renderBonus()});document.querySelectorAll("[data-qr]").forEach(e=>e.onclick=()=>openBonusQR(e.dataset.qr));
}
$("noBonusStations")?.addEventListener("change",e=>{bonusData.noBonus=e.target.checked;saveBonus();invalidateSetupStep("bonus");});
$("bonusAdd")?.addEventListener("click",()=>{bonusData.stations.push({id:"b"+Date.now(),name:"Neue Bonusstation",segment:String(bonusData.stations.length+1),type:"find",location:"",bonus:2,active:false,prerequisite:"",question:"",answers:["","",""],correct:0,timeLimitSeconds:30,token:newToken(),codeLabel:"B"+(Math.max(0,...bonusData.stations.map(s=>Number(String(s.codeLabel||"").replace(/^B/,""))||0))+1)});saveBonus();invalidateSetupStep("bonus");renderBonus()});loadBonus();
$("bonusQrClose")?.addEventListener("click",()=>$("bonusQrView").classList.add("hidden"));

const RACE_KEY="bkl-v087-race";let raceData,raceTimer;
function raceNow(){return new Date().toISOString()}
function loadRace(){try{raceData=JSON.parse(localStorage.getItem(RACE_KEY))}catch(e){}if(!raceData)raceData={status:"ready",start:null,closed:null,finishes:{},penaltyEdits:[]};saveRace()}
function saveRace(){localStorage.setItem(RACE_KEY,JSON.stringify(raceData))}
function fmtDur(ms){ms=Math.max(0,ms);let s=Math.floor(ms/1000),h=Math.floor(s/3600),m=Math.floor(s%3600/60);return [h,m,s%60].map(x=>String(x).padStart(2,"0")).join(":")}
function confirmedTeams(){return (adminTeams||[]).filter(t=>/bestätigt/i.test(t.status||""))}
function openRaceAdmin(){setTimeout(jumpToOpenAdminModule,0);$("raceAdminPanel").classList.remove("hidden");renderRace();clearInterval(raceTimer);raceTimer=setInterval(renderRaceClock,1000);$("raceAdminPanel").scrollIntoView({behavior:"smooth"})}
function renderRaceClock(){if(!$("raceClock"))return;$("raceClock").textContent=raceData.start?fmtDur((raceData.closed?new Date(raceData.closed):new Date())-new Date(raceData.start)):"00:00:00"}
function renderRace(){
 let teams=confirmedTeams(), finished=Object.keys(raceData.finishes).length;
 $("statStarted").textContent=raceData.start?teams.length:0;$("statFinish").textContent=finished;$("statTrack").textContent=raceData.start?Math.max(0,teams.length-finished):0;
 $("raceStatusBadge").textContent=raceData.status==="running"?"BKL LÄUFT":raceData.status==="closed"?"ABGESCHLOSSEN":"BEREIT";
 $("raceStartInfo").textContent=raceData.start?"Start: "+new Date(raceData.start).toLocaleTimeString("de-DE"):"Noch nicht gestartet";
 $("raceStartBtn").classList.toggle("hidden",raceData.status!=="ready");$("raceFinishBtn").classList.toggle("hidden",raceData.status!=="running");
 $("raceStartHint").textContent="Startfreigabe 30 Minuten vor Planstart. Der Server prüft die tatsächliche Uhrzeit.";
 renderRaceClock();renderFinishQueue();renderPenaltySummary();
}
function teamLabel(t){return t?.name||t?.teamName||t?.alias||"Team"}
function renderFinishQueue(){
 let teams=confirmedTeams();$("finishQueue").innerHTML=teams.length?teams.map(t=>{let id=String(t.id||teamLabel(t)),f=raceData.finishes[id];return `<div class="finish-card"><div><strong>${teamLabel(t)}</strong><small>${f?`Ziel: ${new Date(f.time).toLocaleTimeString("de-DE")} · ${f.confirmed?"✓ Ziel bestätigt":"Prüfung läuft"}`:"Noch auf der Strecke"}</small></div><div>${raceData.status==="running"&&!f?`<button class="mini-action" data-simfinish="${id}">ZIELSCAN TESTEN</button>`:""}${f&&!f.confirmed?`<button class="mini-action" data-confirmfinish="${id}">TEAM PRÜFEN</button>`:""}${raceData.status==="running"&&!f?`<button class="mini-action" data-manualfinish="${id}">MANUELL</button>`:""}</div></div>`}).join(""):'<p class="payment-meta">Noch keine bestätigten Teilnehmerteams vorhanden.</p>';
 document.querySelectorAll("[data-simfinish]").forEach(e=>e.onclick=()=>recordFinish(e.dataset.simfinish));
 document.querySelectorAll("[data-confirmfinish]").forEach(e=>e.onclick=()=>confirmFinish(e.dataset.confirmfinish));
 document.querySelectorAll("[data-manualfinish]").forEach(e=>e.onclick=()=>manualFinish(e.dataset.manualfinish));
}
function recordFinish(id){if(raceData.finishes[id])return;raceData.finishes[id]={time:raceNow(),confirmed:false,manual:false};saveRace();renderRace()}
function confirmFinish(id){let f=raceData.finishes[id];if(!f)return;showModal("Zieleinlauf bestätigen?","Checkpoint-, Bonus- und Strafdaten wurden zur Prüfung bereitgestellt. Die eingefrorene Zielzeit wird nicht verändert.",[{label:"ABBRECHEN"},{label:"ZIEL BESTÄTIGEN",onClick:()=>{f.confirmed=true;f.confirmedAt=raceNow();saveRace();renderRace()}}])}
function manualFinish(id){let reason=prompt("Begründung für die manuelle Zielzeit:");if(!reason)return;let tm=prompt("Zielzeit HH:MM:SS (leer = jetzt):");let d=new Date();if(tm&&/^\d\d:\d\d:\d\d$/.test(tm)){let [h,m,s]=tm.split(":").map(Number);d.setHours(h,m,s,0)}raceData.finishes[id]={time:d.toISOString(),confirmed:false,manual:true,reason};saveRace();renderRace()}
$("raceStartBtn")?.addEventListener("click",()=>showModal("BKL jetzt starten?","Mit der zweiten Bestätigung wird der tatsächliche gemeinsame Startzeitpunkt gesetzt.",[{label:"ABBRECHEN"},{label:"JETZT STARTEN",onClick:()=>{raceData.status="running";raceData.start=raceNow();raceData.closed=null;saveRace();renderRace()}}]));
$("raceFinishBtn")?.addEventListener("click",()=>window.closeBklRaceWithResults?.(eventData?._dbId));
function getPenaltyLog(){try{return rulesData?.penaltyLog||rulesData?.actions||[]}catch(e){return []}}
function renderPenaltySummary(){let log=getPenaltyLog(),s={};log.forEach((p,i)=>{if(p.removed)return;let n=p.team||p.teamName||"Unbekannt";s[n]=(s[n]||0)+Number(p.minutes||0)});$("racePenaltySummary").innerHTML=Object.keys(s).length?Object.entries(s).map(([n,m])=>`<div class="penalty-row"><strong>${n}</strong><span>+ ${m} Min.</span></div>`).join(""):'<p class="payment-meta">Noch keine aktiven Strafzeiten.</p>'}
loadRace();

let mapData,mapAdding=false;
function defaultMapData(){return {checkpoints:[],selected:null,target:null}}
function loadMap(){loadEventCheckpointConfig()}
function checkpointSetupState(){
 const placed=(mapData?.checkpoints||[]).filter(x=>x.routeId), linked=new Set(placed.map(x=>x.routeId));
 const missing=(routeData?.checkpoints||[]).filter(x=>!linked.has(x.id));
 const dup=placed.map(x=>x.routeId).filter((id,i,arr)=>arr.indexOf(id)!==i);
 return {total:(routeData?.checkpoints||[]).length,linked:linked.size,missing,duplicates:[...new Set(dup)],target:!!(mapData?.target&&mapData.target.x!=null&&mapData.target.y!=null)};
}
function checkpointStatusHtml(){const s=checkpointSetupState();const ok=!s.missing.length&&!s.duplicates.length&&!!s.total&&s.target;return `<div class="checkpoint-integrity ${ok?"ok":"warn"}"><strong>${ok?"✓ CHECKPOINT-KONFIGURATION VOLLSTÄNDIG":"⚠ CHECKPOINT-KONFIGURATION PRÜFEN"}</strong><span>${s.linked}/${s.total} Checkpoints positioniert · Ziel ${s.target?"✓ gesetzt":"✕ fehlt"}</span>${s.missing.length?`<small>Fehlende Position/Verknüpfung: ${s.missing.map(x=>escapeHtml(x.name)).join(", ")}</small>`:""}${s.duplicates.length?`<small>Mehrfach verknüpfte Checkpoints vorhanden.</small>`:""}</div>`}
function renderSetupMap(){
 const markers=$("setupMapMarkers"), editor=$("setupMapCpEditor"), count=$("setupMapCpCount"); if(!markers||!editor)return;
 const s=checkpointSetupState(); if(count)count.textContent=s.linked+" / "+s.total+" VERKNÜPFT";
 markers.innerHTML=(mapData?.checkpoints||[]).map((c,i)=>`<button class="map-marker ${c.id===mapData.selected?"selected":""}" style="left:${c.x}%;top:${c.y}%" data-smid="${c.id}"><span>${i+1}</span></button>`).join("")+(mapData?.target?`<button class="map-marker target-marker ${mapData.selected==="target"?"selected":""}" style="left:${mapData.target.x}%;top:${mapData.target.y}%" data-smid="target"><span>Z</span></button>`:"");
 markers.querySelectorAll("[data-smid]").forEach(e=>e.onclick=v=>{v.stopPropagation();mapData.selected=e.dataset.smid;renderSetupMap()});
 if(mapData.selected==="target"&&mapData.target){editor.innerHTML=`${checkpointStatusHtml()}<div class="map-edit-card"><strong>ZIEL</strong><small>Position ${mapData.target.x.toFixed(2)} % / ${mapData.target.y.toFixed(2)} %</small><div><button id="setupMapMoveTarget" class="mini-action">VERSCHIEBEN</button><button id="setupMapDeleteTarget" class="mini-action">LÖSCHEN</button></div></div>`;$("setupMapMoveTarget").onclick=()=>beginSetupMap("target");$("setupMapDeleteTarget").onclick=()=>{if(!routeEditorAvailable())return;stopSetupMap();mapData.target=null;mapData.selected=null;markRouteEdited();renderSetupMap()};return;}
 const c=(mapData?.checkpoints||[]).find(x=>x.id===mapData.selected);
 editor.innerHTML=checkpointStatusHtml()+(c?`<div class="map-edit-card"><strong>${escapeHtml(routeData.checkpoints.find(r=>r.id===c.routeId)?.name||c.name)}</strong><small>Fest mit diesem Checkpoint verbunden · Position ${c.x.toFixed(2)} % / ${c.y.toFixed(2)} %</small><div><button id="setupMapMove" class="mini-action">VERSCHIEBEN</button><button id="setupMapDelete" class="mini-action">POSITION LÖSCHEN</button></div></div>`:"");
 if(c){$("setupMapMove").onclick=()=>beginSetupMap(c.id);$("setupMapDelete").onclick=()=>{if(!routeEditorAvailable())return;stopSetupMap();mapData.checkpoints=mapData.checkpoints.filter(x=>x.id!==c.id);mapData.selected=null;markRouteEdited();renderSetupMap();renderRoute()}}
}
let setupMapAdding=false;
function beginSetupMap(id){if(!routeEditorAvailable())return;setupMapAdding=id;$("setupMapTapHint")?.classList.remove("hidden");$("setupMapCancelCp")?.classList.remove("hidden");$("setupMapSetTarget")?.classList.add("hidden")}
function stopSetupMap(){setupMapAdding=false;$("setupMapTapHint")?.classList.add("hidden");$("setupMapCancelCp")?.classList.add("hidden");$("setupMapSetTarget")?.classList.remove("hidden")}
$("setupMapSetTarget")?.addEventListener("click",()=>beginSetupMap("target")); $("setupMapCancelCp")?.addEventListener("click",stopSetupMap);
$("setupMapEditor")?.addEventListener("click",e=>{
 if(!setupMapAdding||!routeEditorAvailable())return;
 const r=e.currentTarget.getBoundingClientRect();
 if(!r.width||!r.height)return;
 const x=Math.max(0,Math.min(100,(e.clientX-r.left)/r.width*100)),y=Math.max(0,Math.min(100,(e.clientY-r.top)/r.height*100));
 if(setupMapAdding==="target"){mapData.target={x,y};mapData.selected="target"}
 else{
  // A station does not acquire a position just by opening and cancelling the editor.
  let point=mapData.checkpoints.find(q=>q.id===setupMapAdding);
  const cp=routeData.checkpoints.find(q=>"map-"+q.id===setupMapAdding);
  if(!point&&!cp){stopSetupMap();return;}
  if(!point){point={id:setupMapAdding,routeId:cp.id,name:cp.name};mapData.checkpoints.push(point)}
  point.x=x;point.y=y;mapData.selected=point.id;
 }
 stopSetupMap();markRouteEdited();renderSetupMap();renderRoute();
});

let liveRouteSelected=null;
function openLiveMapAdmin(){
 liveRouteSelected=null;applyEventRouteMap();setTimeout(refreshLiveProgress,0);setTimeout(jumpToOpenAdminModule,0);
 $("liveMapAdminPanel").classList.remove("hidden");renderMap();$("liveMapAdminPanel").scrollIntoView({behavior:"smooth"});
}
function renderMap(){
 const cfg=eventData?.checkpointConfig;
 const points=Array.isArray(cfg?.map?.checkpoints)?cfg.map.checkpoints:[];
 const checkpoints=Array.isArray(cfg?.checkpoints)?cfg.checkpoints:[];
 const target=cfg?.map?.target;
 const byRoute=new Map(points.filter(p=>p&&Number.isFinite(p.x)&&Number.isFinite(p.y)).map(p=>[p.routeId,p]));
 const committed=checkpoints.map((c,i)=>({...byRoute.get(c.id),label:c.name,index:i+1}))
   .filter(p=>Number.isFinite(p.x)&&Number.isFinite(p.y));
 const markers=$("mapMarkers"), editor=$("mapCpEditor");
 $("mapCpCount").textContent=committed.length+" / "+checkpoints.length+" VERKNÜPFT";
 markers.innerHTML=committed.map((p,i)=>`<button class="map-marker ${i===liveRouteSelected?"selected":""}" style="left:${p.x}%;top:${p.y}%" data-mid="${i}"><span>${p.index}</span></button>`).join("")+
   (Number.isFinite(target?.x)&&Number.isFinite(target?.y)?`<button class="map-marker target-marker" style="left:${target.x}%;top:${target.y}%"><span>Z</span></button>`:"");
 markers.querySelectorAll("[data-mid]").forEach(b=>b.onclick=e=>{e.stopPropagation();liveRouteSelected=Number(b.dataset.mid);renderMap();});
 const point=committed[liveRouteSelected];
 editor.innerHTML=point?`<div class="map-edit-card"><strong>${escapeHtml(point.label)}</strong><small>Gespeicherte Position: ${point.x.toFixed(2)} % / ${point.y.toFixed(2)} %</small></div>`:'<p class="payment-meta">Die Live-Karte zeigt nur gespeicherte Checkpoint-Positionen.</p>';
}

function cloneCheckpointValue(v){return JSON.parse(JSON.stringify(v));}
function freshEventCheckpointConfig(){
 return {checkpoints:[1,2,3].map(n=>({id:"cp"+n,name:"Checkpoint "+n,location:"",token:null})),target:null,map:defaultMapData()};
}
function loadEventCheckpointConfig(force=false){
 const ev=eventData,eventId=ev?._dbId||null,viewer=currentAuthUser?.id||null;
 const source=ev?.checkpointConfig??null, routeMap=ev?.routeMap??null;
 const snapshot=JSON.stringify([source,routeMap]);
 if(!force&&routeDraft?.eventId===eventId&&routeDraft.viewer===viewer&&routeDraft.snapshot===snapshot)return;
 const cfg=source&&Array.isArray(source.checkpoints)?source:freshEventCheckpointConfig();
 routeDraft={eventId,viewer,snapshot,expected:cloneCheckpointValue(source),expectedMap:cloneCheckpointValue(routeMap),dirty:false};
 routeData={checkpoints:cloneCheckpointValue(cfg.checkpoints),target:cfg.target??null};
 mapData=cfg.map&&typeof cfg.map==="object"?cloneCheckpointValue(cfg.map):
    (source&&ev?.mapLayout&&typeof ev.mapLayout==="object"?cloneCheckpointValue(ev.mapLayout):defaultMapData());
 if(!Array.isArray(mapData.checkpoints))mapData.checkpoints=[];
 if(!("target" in mapData))mapData.target=null;
 const valid=new Set(routeData.checkpoints.map(c=>c.id)),seen=new Set();
 mapData.checkpoints=mapData.checkpoints.filter(m=>{
  if(!m.routeId||!valid.has(m.routeId)||seen.has(m.routeId))return false;
  seen.add(m.routeId);return true;
 });
 routeData.checkpoints.forEach(cp=>{const m=mapData.checkpoints.find(x=>x.routeId===cp.id);if(m)m.name=cp.name;});
 stopSetupMap();
}
function storeCommittedRouteEvent(ev){
 for(const cache of [window.BKL_EVENT_CACHE,adminEventList]){
  const index=Array.isArray(cache)?cache.findIndex(e=>e._dbId===ev._dbId):-1;
  if(index>=0)cache[index]=ev;
 }
 
}
async function saveCheckpointSetup(ev){
 const id=ev?._dbId,viewer=currentAuthUser?.id,draft=routeDraft;
 if(!routeSetupMayEdit()||!routeQrAdminCurrent(ev)||!id||!viewer||
    draft?.eventId!==id||draft.viewer!==viewer||routeQrPending.has(id))return;
 stopSetupMap();
 refreshSetupButtons();
 const route=cloneCheckpointValue({
  checkpoints:routeData.checkpoints.map(({id,name,location})=>({id,name,location})),
  map:{checkpoints:mapData.checkpoints,target:mapData.target}
 });
 const {data,error}=await window.bklSupabase.rpc("bkl_save_route_qr",{
  p_event:id,p_expected:draft.expected,p_expected_map:draft.expectedMap,p_route:route
 });
 if(error)throw error;
 if(!Array.isArray(data?.checkpointConfig?.checkpoints)||!data.checkpointConfig.target||data.setupProgress?.checkpoints!==true){
  throw new Error("Der gespeicherte Stand konnte nicht bestätigt werden. Bitte lade den BKL neu.");
 }
 if(ev!==eventData||draft!==routeDraft||viewer!==currentAuthUser?.id)return;
 ev.checkpointConfig=data.checkpointConfig;
 ev.mapLayout=data.checkpointConfig.map;
 ev.setupProgress=data.setupProgress;
 storeCommittedRouteEvent(ev);
 loadEventCheckpointConfig(true);
 syncEventOverview();
 if(routeQrAdminCurrent(ev)){renderRoute();renderSetupMap();returnToBklSetupGuide(id);}
}


function isOldPrototypeEvent(ev){
  return ev && ev.name==="BKL 2027" && ev.date==="2027-05-30" &&
    ev.startTime==="14:00" && ev.location==="Leggewies, Polch";
}

function dbEventToApp(row){
  if(!row) return null;
  const d=row.app_data && typeof row.app_data==="object" ? row.app_data : {};
  return {...defaultEventData,...d,_dbId:row.id||null};
}
async function loadSharedEventData(){
  if(!window.bklSupabase){ eventData=null; return; }
  const viewer=currentAuthUser?.id||null, organizer=isOrganizerRole()&&!!viewer, generation=eventAccessGeneration;
  const current=()=>viewer===(currentAuthUser?.id||null)&&generation===eventAccessGeneration&&organizer===(isOrganizerRole()&&!!viewer);
  try{
    const {data,error}=organizer
      ? await window.bklSupabase.from("bkl_event_state").select("id,app_data,updated_at").order("updated_at",{ascending:false})
      : await bklPublicEventMetadata();
    if(!current())return;
    if(error)throw error;
    const visible=(data||[]).map(dbEventToApp).filter(Boolean);
    window.BKL_EVENT_CACHE=visible;
    const selectedId=localStorage.getItem(ADMIN_SELECTED_EVENT_KEY);
    const selected=organizer&&selectedId?visible.find(e=>e._dbId===selectedId):null;
    eventData=selected ||
              (organizer?visible.find(e=>e.type==="test"&&!["completed","archived"].includes(e.status)):null) ||
              publicEvent() || visible[0] || null;
    try{localStorage.removeItem(EVENT_STORAGE_KEY);}catch(_){}
    try{loadEventCheckpointConfig();}catch(e){console.warn("Checkpoint-Konfiguration:",e);}
    try{loadEventBonusConfig();}catch(e){console.warn("Bonus-Konfiguration:",e);bonusData={stations:[],noBonus:false};}
  }catch(e){
    if(!current())return;
    console.warn("Gemeinsame Veranstaltung konnte nicht geladen werden:",e);
    eventData=null;window.BKL_EVENT_CACHE=[];
  }
}
async function saveSharedEventData(ev,{preserveSetup=false}={}){
  if(!window.bklSupabase || !currentAuthUser || !isOrganizerRole()) throw new Error("Aktive Orga-Anmeldung erforderlich.");
  const viewer=currentAuthUser.id,generation=eventAccessGeneration;
  const clean={...ev}; delete clean._dbId;
  // Preserve the centrally published rulesDocument when saving other event fields.
  // A stale local event object must never erase a separately saved rules version.
  if(ev?._dbId){
    const {data:existing,error:readError}=await window.bklSupabase.from("bkl_event_state")
      .select("app_data").eq("id",ev._dbId).single();
    if(readError)throw readError;
    if(existing?.app_data?.rulesDocument)
      clean.rulesDocument=existing.app_data.rulesDocument;
    else delete clean.rulesDocument;
    if(existing?.app_data?.bonusConfig && !clean.bonusConfig)
      clean.bonusConfig=existing.app_data.bonusConfig;
    if(preserveSetup){
      const current=existing?.app_data||{};
      for(const field of ["checkpointConfig","mapLayout","routeMap","bonusConfig"]){
        if(Object.hasOwn(current,field))clean[field]=current[field];
      }
      clean.setupProgress={...(current.setupProgress||{}),...(clean.setupProgress?.event?{event:true}:{})};
    }
  }
  const payload={app_data:clean,updated_at:new Date().toISOString()};
  let result;
  if(ev?._dbId){
    result=await window.bklSupabase.from("bkl_event_state").update(payload).eq("id",ev._dbId).select("id,app_data").single();
  }else{
    result=await window.bklSupabase.from("bkl_event_state").insert(payload).select("id,app_data").single();
  }
  if(result.error) throw result.error;
  if(generation!==eventAccessGeneration||viewer!==currentAuthUser?.id||!isOrganizerRole())throw new Error("Sitzung oder Berechtigung hat sich geändert. Bitte neu laden.");
  eventData=dbEventToApp(result.data);
  const cache=Array.isArray(window.BKL_EVENT_CACHE)?window.BKL_EVENT_CACHE:[];
  const ci=cache.findIndex(e=>e._dbId===eventData._dbId);
  if(ci>=0)cache[ci]=eventData;else cache.push(eventData);
  window.BKL_EVENT_CACHE=cache;
  
  return eventData;
}
function loadEventData(){
  // No stale event data is trusted before authentication and the server read.
  eventData=null;
  try{localStorage.removeItem(EVENT_STORAGE_KEY);}catch(_){}
}
function statusLabel(v){
  return ({draft:"ENTWURF",published:"VERÖFFENTLICHT","registration-open":"ANMELDUNG GEÖFFNET",
    "registration-closed":"ANMELDUNG GESCHLOSSEN",running:"BKL LÄUFT",completed:"BKL ABGESCHLOSSEN",archived:"ARCHIVIERT"})[v]||v;
}
function syncEventOverview(){
  const box=document.querySelector(".admin-event-overview");
  if(box){
    const cols=box.querySelectorAll("div");
    if(!eventData){
      if(cols[0]) cols[0].innerHTML=`<small>AKTUELLE VERANSTALTUNG</small><strong>KEINE VERANSTALTUNG</strong><span>––</span>`;
      if(cols[1]) cols[1].innerHTML=`<small>STATUS</small><strong id="adminEventStatus">––</strong><span>––</span>`;
    }else{
      if(cols[0]) cols[0].innerHTML=`<small>AKTUELLE VERANSTALTUNG</small><strong>${eventData.name||"UNBENANNT"}</strong><span>${formatEventDate(eventData)}</span>`;
      if(cols[1]) cols[1].innerHTML=`<small>STATUS</small><strong id="adminEventStatus">${statusLabel(eventData.status)}</strong><span>0 / ${eventData.teamLimit} Teams</span>`;
    }
  }
  $("testEventFlag")?.classList.toggle("hidden",!eventData || eventData.type!=="test");
  syncAdminModuleVisibility();
  renderPublicEventUI();
  applyEventRouteMap();
}
let eventFormTarget=null;
const BKL_EVENT_EDITOR_KEYS=["name","shortName","date","startTime","location","navTarget","distance","regOpen","regClose","teamLimit","minAge","fee","feeMode","paypal","payCash","payPaypal","description"];
const BKL_EVENT_EDITOR_READONLY=["type","status","historicalEntry","actualStart","actualEnd"];
function bklEventEditorSnapshot(target){
 return Object.fromEntries([...BKL_EVENT_EDITOR_KEYS,...BKL_EVENT_EDITOR_READONLY].map(k=>[k,target?.[k]??null]));
}
function bklEventEditorCanSave(target=eventFormTarget){
 if(!demoLoggedIn||!currentAuthUser?.id||!isOrganizerRole()||currentProfile?.account_locked||!target)return false;
 if(demoRole==="master")return true;
 return !!target._dbId&&target._dbId===eventData?._dbId&&
  target._dbId===localStorage.getItem(ADMIN_SELECTED_EVENT_KEY)&&
  ["draft","published","registration-open","registration-closed"].includes(target.status)&&
  !target.historicalEntry&&!target.actualStart&&!target.actualEnd;
}
async function bklSaveExistingEventForm(target,next,userId,role){
 const id=target._dbId,generation=eventAccessGeneration;
 const still=()=>generation===eventAccessGeneration&&currentAuthUser?.id===userId&&demoRole===role&&isOrganizerRole()&&
  eventFormTarget===target&&eventData?._dbId===id&&localStorage.getItem(ADMIN_SELECTED_EVENT_KEY)===id;
 if(!still())throw Error("BKL nicht mehr ausgewählt");
 const fields=Object.fromEntries(BKL_EVENT_EDITOR_KEYS.map(k=>[k,next[k]]));
 const {data,error}=await window.bklSupabase.rpc("bkl_edit_existing_event",{p_event_id:id,p_expected:bklEventEditorSnapshot(target),p_fields:fields});
 if(error)throw error;
 if(!data||data.id!==id||!data.app_data)throw Error("Veranstaltungsdaten nicht bestätigt");
 if(!still())return false;
 eventData=dbEventToApp(data);
 const cache=Array.isArray(window.BKL_EVENT_CACHE)?window.BKL_EVENT_CACHE:[];
 window.BKL_EVENT_CACHE=cache.some(ev=>ev._dbId===id)?cache.map(ev=>ev._dbId===id?eventData:ev):[...cache,eventData];
 return true;
}
const freshEventForm=()=>({...defaultEventData,_dbId:null,status:"draft",name:"",shortName:"BKL",date:"",startTime:"14:00",historicalEntry:false});
function fillEventForm(source=eventData){
  const selected=source?._dbId && localStorage.getItem(ADMIN_SELECTED_EVENT_KEY)===source._dbId;
  const d=selected?source:freshEventForm();
  eventFormTarget={...d};
  if($("eventEditorHeading"))$("eventEditorHeading").textContent=selected?`${d.name||"VERANSTALTUNG"} BEARBEITEN`:"NEUEN BKL ANLEGEN";
  if($("eventSaveBtn")&&!$("eventSaveBtn").disabled)$("eventSaveBtn").textContent=selected?"ÄNDERUNGEN SPEICHERN":"NEUEN BKL ANLEGEN";
  if($("completeEventBtn"))$("completeEventBtn").classList.toggle("hidden",!selected);
  const vals={evType:d.type,evName:d.name,evShortName:d.shortName,
    evDate:d.date,evStartTime:d.startTime,evLocation:d.location,evNavTarget:d.navTarget||"",evDistance:d.distance,
    evRegOpen:d.regOpen,evRegClose:d.regClose,evTeamLimit:d.teamLimit,evMinAge:d.minAge,
    evFee:d.fee,evFeeMode:d.feeMode,evPaypal:d.paypal,evDescription:d.description};
  Object.entries(vals).forEach(([id,val])=>{ if($(id)) $(id).value=val; });
  if($("evPayCash")) $("evPayCash").checked=!!d.payCash;
  if($("evPayPaypal")) $("evPayPaypal").checked=!!d.payPaypal;
  if($("eventStatusDisplay")) $("eventStatusDisplay").textContent=statusLabel(d.status||"draft");
  syncManualRegistrationControl();
  if($("evHistorical")){
    $("evHistorical").checked=!!d.historicalEntry||d.status==="completed";
    $("evHistorical").disabled=!!selected;
  }
  updatePaymentReference();
  $("eventUnsavedBadge")?.classList.add("hidden");
  const editable=bklEventEditorCanSave(eventFormTarget);
  for(const id of [...Object.keys(vals),"evPayCash","evPayPaypal"]){
   const el=$(id);if(el)el.disabled=!editable;
  }
  if($("evType"))$("evType").disabled=!!selected||!editable;
  if($("evHistorical"))$("evHistorical").disabled=!!selected||!editable;
  if($("eventSaveBtn"))$("eventSaveBtn").disabled=!editable;
  if($("eventResetBtn"))$("eventResetBtn").disabled=!editable;
  void window.bklEventChangeMail?.refresh();
}
function readEventForm(){
  return {
    type:$("evType").value,status:(eventFormTarget?.status||"draft"),name:$("evName").value.trim(),shortName:$("evShortName").value.trim(),
    date:$("evDate").value,startTime:$("evStartTime").value,location:$("evLocation").value.trim(),navTarget:$("evNavTarget")?.value.trim()||"",distance:$("evDistance").value,
    regOpen:$("evRegOpen").value,regClose:$("evRegClose").value,teamLimit:Number($("evTeamLimit").value),
    minAge:Number($("evMinAge").value),fee:Number($("evFee").value),feeMode:$("evFeeMode").value,
    paypal:$("evPaypal").value.trim(),payCash:$("evPayCash").checked,payPaypal:$("evPayPaypal").checked,
    description:$("evDescription").value.trim(),historicalEntry:!!$("evHistorical")?.checked
  };
}
function validateEventForm(d){
  if(!d.name||!d.date||!d.startTime||!d.location) return "Name, Datum, Startzeit und Start/Ziel müssen ausgefüllt sein.";
  if(!Number.isInteger(d.teamLimit)||d.teamLimit<1) return "Das Teamlimit muss mindestens 1 Team betragen.";
  if(d.regOpen && d.regClose && new Date(d.regOpen)>=new Date(d.regClose)) return "Der Anmeldeschluss muss nach der Öffnung der Anmeldung liegen.";
  if(!d.payCash && !d.payPaypal) return "Mindestens eine Zahlungsart muss aktiviert sein.";
  if(d.payPaypal && !d.paypal) return "Für PayPal muss eine PayPal-Adresse eingetragen werden.";
  return "";
}
function updatePaymentReference(){
  const year=($("evDate")?.value||eventData?.date||new Date().getFullYear().toString()).slice(0,4);
  const el=$("evPaymentReference"); if(el) el.textContent=`BKL${year} – [echter Teamname]`;
}
function markEventDirty(){ $("eventUnsavedBadge")?.classList.remove("hidden"); updatePaymentReference(); }

function jumpToPanel(panel){
  if(!panel) return;
  requestAnimationFrame(()=>requestAnimationFrame(()=>panel.scrollIntoView({behavior:"smooth",block:"start"})));
}
function jumpToOpenAdminModule(){requestAnimationFrame(()=>requestAnimationFrame(()=>{const p=[...document.querySelectorAll(".admin-workspace")].find(x=>!x.classList.contains("hidden"));if(p)p.scrollIntoView({behavior:"smooth",block:"start"});}));}
function closeAdminPanels(){
  window.bklMasterPhotos?.clear();
  $("accountsAdminPanel")?.classList.add("hidden");
  window.bklAuditAdmin?.hide();
  window.bklOrgaTeams?.hide();
  rulesOpenSeq++;rulesEditor=null;
  $("adminWorkspace")?.classList.add("hidden");
  $("eventAdminPanel")?.classList.add("hidden");
  $("teamAdminPanel")?.classList.add("hidden");
  $("paymentAdminPanel")?.classList.add("hidden");
  $("rulesAdminPanel")?.classList.add("hidden");
  $("routeMapAdminPanel")?.classList.add("hidden");
  $("routeAdminPanel")?.classList.add("hidden");
  $("bonusAdminPanel")?.classList.add("hidden");
  $("raceAdminPanel")?.classList.add("hidden");
  $("liveMapAdminPanel")?.classList.add("hidden");
}
function openEventAdmin(){
  $("teamAdminPanel")?.classList.add("hidden");
  $("adminWorkspace")?.classList.add("hidden");
  $("eventAdminPanel")?.classList.remove("hidden");
  fillEventForm();
  const master=demoRole==="master";
  if($("newEventBtn")) $("newEventBtn").disabled=!master;
  if($("deleteEventBtn")) $("deleteEventBtn").disabled=!master;
  jumpToPanel($("eventAdminPanel"));
}
function syncManualRegistrationControl(){
  const btn=$("manualRegistrationBtn");
  if(!btn)return;
  const ev=eventFormTarget?._dbId===eventData?._dbId?eventData:null;
  const visible=demoRole==="master" && !!ev?._dbId && ev.type==="regular" &&
    ["published","registration-open","registration-closed"].includes(ev.status);
  btn.classList.toggle("hidden",!visible);
  btn.textContent=ev?.status==="registration-closed"?"AUTOMATISCHE ANMELDUNG WIEDER AKTIVIEREN":"ANMELDUNG MANUELL SPERREN";
}
$("manualRegistrationBtn")?.addEventListener("click",()=>{
  const selected=eventData, id=selected?._dbId;
  if(demoRole!=="master"||!id||selected.type!=="regular"||!window.bklSupabase)return;
  if(!["published","registration-open","registration-closed"].includes(selected.status))return;
  if($("eventUnsavedBadge")&&!$("eventUnsavedBadge").classList.contains("hidden")){
    showModal("Änderungen noch offen","Bitte speichere oder verwirf zuerst die Änderungen an der Veranstaltung.",[{label:"OK"}]);
    return;
  }
  const close=selected.status!=="registration-closed";
  const name=selected.name||"dieser BKL";
  showModal(close?"Anmeldung sperren?":"Automatische Anmeldung wieder aktivieren?",
    close?`Für „${name}“ sind keine neuen Anmeldungen mehr möglich. Bestehende Anmeldungen bleiben erhalten.`:
      `Für „${name}“ gelten wieder die eingestellten Anmeldezeiten und das Teamlimit. Außerhalb dieser Grenzen bleibt die Anmeldung geschlossen.`,
    [{label:"ABBRECHEN"},{label:close?"ANMELDUNG SPERREN":"AUTOMATIK AKTIVIEREN",action:async()=>{
      const btn=$("manualRegistrationBtn");
      if(btn.disabled||eventData?._dbId!==id||demoRole!=="master")return;
      btn.disabled=true;
      modal.close();
      let saved=false;
      try{
        const {data,error}=await window.bklSupabase.rpc("bkl_master_set_registration_closed",{p_event_id:id,p_closed:close});
        if(error)throw error;
        if(!["published","registration-open","registration-closed"].includes(data))throw new Error("Status nicht bestätigt");
        saved=true;
        const cache=Array.isArray(window.BKL_EVENT_CACHE)?window.BKL_EVENT_CACHE:[];
        window.BKL_EVENT_CACHE=cache.map(ev=>ev._dbId===id?{...ev,status:data}:ev);
        if(eventData?._dbId===id){
          eventData={...eventData,status:data};
          try{}catch(_){}
          if($("eventStatusDisplay"))$("eventStatusDisplay").textContent=statusLabel(data);
        }
        syncManualRegistrationControl();
        syncEventOverview();
        showModal(close?"Anmeldung gesperrt":"Automatische Anmeldung wieder aktiv",
          close?"Bereits angemeldete Teams bleiben unverändert.":"Anmeldezeiten und Teamlimit bestimmen wieder, ob die Anmeldung offen ist.",[{label:"OK"}]);
        void loadAdminEventManager().catch(e=>console.warn("Veranstaltungsliste konnte nicht aktualisiert werden",e));
      }catch(e){showModal(saved?"Status gespeichert":"Status nicht geändert",
        saved?"Die Anzeige konnte nicht aktualisiert werden. Bitte lade die Seite neu.":e.message,[{label:"OK"}]);}
      finally{btn.disabled=false;}
    }}]);
});
document.querySelectorAll("#eventAdminPanel input,#eventAdminPanel select,#eventAdminPanel textarea").forEach(el=>el.addEventListener("input",markEventDirty));
$("eventResetBtn")?.addEventListener("click",()=>fillEventForm(eventFormTarget?._dbId===eventData?._dbId?eventData:eventFormTarget));
$("eventSaveBtn")?.addEventListener("click",async()=>{
  const btn=$("eventSaveBtn"),target=eventFormTarget,userId=currentAuthUser?.id,role=demoRole;
  if(btn.disabled||!bklEventEditorCanSave(target))return;
  if(target._dbId&&(target._dbId!==eventData?._dbId||target._dbId!==localStorage.getItem(ADMIN_SELECTED_EVENT_KEY))){
    showModal("BKL nicht mehr ausgewählt","Nichts wurde gespeichert. Wähle den BKL in der Veranstaltungsübersicht erneut aus.",[{label:"OK"}]);return;
  }
  const next=readEventForm(), error=validateEventForm(next);
  if(error){ showModal("Speichern nicht möglich",error,[{label:"OK"}]); return; }
  const important=!target._dbId || next.date!==target.date || next.startTime!==target.startTime || next.location!==target.location || next.navTarget!==target.navTarget;
  if(target._dbId){
    next._dbId=target._dbId;
    next.setupProgress={...(eventData.setupProgress||{})};
    next.status=eventData.status;
    if(next.historicalEntry!==!!(target.historicalEntry||target.status==="completed")){
      showModal("Chronikstatus nicht geändert","Das Feld für historische Einträge gilt nur beim Anlegen eines BKL. Ein Rennen wird über die Rennsteuerung abgeschlossen.",[{label:"OK"}]);return;
    }
  }else{
    next.status=next.historicalEntry?"completed":"draft";
    next.setupProgress=next.historicalEntry?{event:true}:{};
    if(!next.historicalEntry)next.checkpointConfig=freshEventCheckpointConfig();
  }
  btn.disabled=true; const old=btn.textContent; btn.textContent="SPEICHERT …";
  try{
    next.setupProgress={...(next.setupProgress||{}),event:true};
    if(target._dbId){
      if(!await bklSaveExistingEventForm(target,next,userId,role))return;
    }else{
      if(role!=="master"||demoRole!=="master"||currentAuthUser?.id!==userId)return;
      await saveSharedEventData(next,{preserveSetup:true});
    }
    if(eventData?._dbId){
      localStorage.setItem(ADMIN_SELECTED_EVENT_KEY,eventData._dbId);
      loadEventCheckpointConfig();
      loadEventBonusConfig();
    }
    fillEventForm(); syncEventOverview(); loadAdminEventManager();
    if(!next.historicalEntry&&!target.setupProgress?.event){
      returnToBklSetupGuide(eventData?._dbId);
      return;
    }
    showModal("Veranstaltung gespeichert",important ? "Die Veranstaltung wurde zentral in Supabase gespeichert. Browser, Web-App und andere berechtigte Geräte verwenden jetzt denselben Datenstand." : "Die Änderungen wurden zentral gespeichert.",[{label:"OK"}]);
  }catch(e){
    if(currentAuthUser?.id!==userId||demoRole!==role||eventFormTarget!==target)return;
    const actions=[{label:"OK"}];
    if(target._dbId&&String(e?.message||"").includes("inzwischen geändert")){
      actions.push({label:"AKTUELLEN BKL LADEN",action:async()=>{
       modal.close();
       if(currentAuthUser?.id!==userId||demoRole!==role||eventData?._dbId!==target._dbId||eventFormTarget!==target)return;
       await loadSharedEventData();
       if(currentAuthUser?.id===userId&&demoRole===role&&eventData?._dbId===target._dbId){fillEventForm();syncEventOverview();}
      }});
    }
    showModal("Speichern nicht möglich","Supabase hat das Speichern abgelehnt: "+e.message,actions);
  }finally{btn.disabled=!bklEventEditorCanSave();btn.textContent=eventFormTarget?._dbId?"ÄNDERUNGEN SPEICHERN":old;}
});
$("completeEventBtn")?.addEventListener("click",()=>{
  const id=eventFormTarget?._dbId;if(id&&id===eventData?._dbId)window.closeBklRaceWithResults?.(id);
});
$("newEventBtn")?.addEventListener("click",()=>{
  if(demoRole!=="master"){ showModal("Master-Rechte erforderlich","Nur Master-Admins dürfen einen neuen BKL anlegen.",[{label:"OK"}]); return; }
  if($("eventSaveBtn")?.disabled)return;
  fillEventForm(null);
  showModal("Neuer BKL – Entwurf","Ein neuer Veranstaltungsentwurf wurde im Editor vorbereitet. Er wird erst nach dem Speichern übernommen.",[{label:"OK"}]);
});
async function openDeleteEventSelection(){
  if(demoRole!=="master"){
    showModal("Master-Rechte erforderlich","Nur Master-Admins dürfen eine Veranstaltung vollständig löschen.",[{label:"OK"}]);
    return;
  }
  if(!window.bklSupabase){
    showModal("Nicht verfügbar","Die Supabase-Verbindung ist nicht verfügbar.",[{label:"OK"}]);
    return;
  }
  const btn=$("deleteEventBtn"), oldText=btn?.textContent;
  if(btn){btn.disabled=true;btn.textContent="LÄDT …";}
  try{
    const {data,error}=await window.bklSupabase.from("bkl_event_state")
      .select("id,app_data,created_at,updated_at").order("updated_at",{ascending:false});
    if(error) throw error;
    const events=(data||[]).map(dbEventToApp).filter(Boolean);
    const pending=await window.bklSupabase.rpc("bkl_master_pending_deletions");
    if(pending.error) throw pending.error;
    events.push(...(pending.data||[]).map(r=>({_dbId:r.event_id,name:r.label,_deletionPending:true})));
    if(!events.length){
      showModal("Keine Veranstaltung vorhanden","Es gibt aktuell keinen BKL, der gelöscht werden kann.",[{label:"OK"}]);
      return;
    }

    showModal("BKL zum Löschen auswählen","Wähle die Veranstaltung aus, die endgültig gelöscht werden soll.",[
      {label:"ABBRECHEN"},
      {label:"WEITER",action:()=>{
        const value=$("deleteEventSelect")?.value;
        if(value==null||value==="") return;
        const idx=Number(value);
        const selected=events[idx];
        if(selected) confirmDeleteSelectedEvent(selected);
      }}
    ]);

    const body=$("modalText");
    if(body){
      const wrap=document.createElement("div");
      wrap.className="delete-event-picker";
      const select=document.createElement("select");
      select.id="deleteEventSelect";
      select.className="modal-select";
      const placeholder=document.createElement("option");
      placeholder.value="";
      placeholder.textContent="Bitte einen BKL auswählen";
      placeholder.disabled=true;
      placeholder.selected=true;
      select.appendChild(placeholder);
      events.forEach((e,i)=>{
        const opt=document.createElement("option");
        const date=e.date ? new Date(e.date+"T12:00:00").toLocaleDateString("de-DE") : "ohne Datum";
        opt.value=String(i);
        opt.textContent=e._deletionPending ? `BEREINIGUNG OFFEN · ${e.name||"BKL"}` : `${e.type==="test"?"🧪 TEST":"REGULÄR"} · ${e.name||"Unbenannt"} · ${date} · ${statusLabel(e.status)}`;
        select.appendChild(opt);
      });
      wrap.appendChild(select);
      const note=document.createElement("p");
      note.textContent="Das Löschen betrifft genau den ausgewählten BKL und kann nicht rückgängig gemacht werden.";
      wrap.appendChild(note);
      body.appendChild(wrap);
    }
  }catch(e){
    showModal("BKL-Liste konnte nicht geladen werden","Supabase hat die Abfrage abgelehnt: "+e.message,[{label:"OK"}]);
  }finally{
    if(btn){btn.disabled=false;btn.textContent=oldText;}
  }
}
function confirmDeleteSelectedEvent(selected){
  if(selected._deletionPending){
    showModal("Galerie-Bereinigung fortsetzen?",`„${selected.name||"BKL"}“ wurde bereits aus der Veranstaltungsdatenbank entfernt. Es fehlen noch die zugehörigen Galeriedateien.`,[
      {label:"ABBRECHEN"},{label:"BEREINIGUNG FORTSETZEN",action:()=>deleteSelectedEvent(selected)}
    ]);
    return;
  }
  const exactName=String(selected.name||"").trim().normalize("NFC");
  if(!exactName){
    showModal("BKL-Name fehlt","Speichere erst einen Veranstaltungsnamen. Ohne Namen ist keine endgültige Löschung möglich.",[{label:"OK"}]);
    return;
  }
  const date=selected.date ? new Date(selected.date+"T12:00:00").toLocaleDateString("de-DE") : "ohne Datum";
  const type=selected.type==="test" ? "Testveranstaltung" : "Regulärer BKL";
  let confirmation;
  const matches=()=>confirmation?.value.trim().normalize("NFC")===exactName;
  showModal("BKL endgültig löschen?",
    `${exactName}\n${type} · ${date}\nStatus: ${statusLabel(selected.status)}\n\nTeams, Buchungen, diesem BKL zugeordnete Ergebnisse und Galeriedateien werden gelöscht. Andere BKL, Nutzerkonten und gemeinsam genutzte Dateien bleiben erhalten. Nicht rückgängig zu machen.`,
    [
      {label:"ABBRECHEN"},
      {label:"ENDGÜLTIG LÖSCHEN",action:()=>{if(matches())void deleteSelectedEvent(selected);}}
    ]);
  const body=$("modalText");
  const label=document.createElement("label");
  label.className="field-label";
  label.textContent="Zur Bestätigung den exakten Veranstaltungsnamen eingeben";
  confirmation=document.createElement("input");
  confirmation.type="text";
  confirmation.id="bklDeleteEventConfirmation";
  confirmation.className="text-field";
  confirmation.autocomplete="off";
  confirmation.autocapitalize="off";
  confirmation.spellcheck=false;
  label.append(confirmation);
  body.append(document.createElement("br"),label);
  const submit=$("modalActions").lastElementChild;
  submit.disabled=true;
  confirmation.addEventListener("input",()=>{submit.disabled=!matches();});
}
let bklEventDeletionInProgress=false;
async function deleteSelectedEvent(selected){
  if(bklEventDeletionInProgress) return;
  if(!demoLoggedIn||demoRole!=="master"||!selected?._dbId) return;
  bklEventDeletionInProgress=true;
  const eventId=selected._dbId;
  let databaseDeleted=false;
  try{
    showModal("BKL wird gelöscht","Bitte warte, bis die Datenbank und die Galerie geprüft sind.");
    let previousBatch=null;
    for(;;){
      const {data,error}=await window.bklSupabase.rpc("bkl_master_delete_event",{p_event_id:eventId});
      if(error) throw error;
      if(typeof data?.done!=="boolean" || !Array.isArray(data.paths) || data.done!==(data.paths.length===0))
        throw new Error("Supabase hat den Löschstatus nicht bestätigt.");
      if(!databaseDeleted){
        databaseDeleted=true;
        if(localStorage.getItem(ADMIN_SELECTED_EVENT_KEY)===eventId)
          localStorage.removeItem(ADMIN_SELECTED_EVENT_KEY);
        let cached=null;
        try{cached=JSON.parse(localStorage.getItem(EVENT_STORAGE_KEY)||"null");}catch(_){}
        if(eventData?._dbId===eventId) eventData=null;
        if(cached?._dbId===eventId) localStorage.removeItem(EVENT_STORAGE_KEY);
        await loadSharedEventData();
        fillEventForm();
        syncEventOverview();
        renderPublicEventUI();
      }
      if(data.done) break;
      if(data.paths.length>100 || data.paths.some(p=>typeof p!=="string"||!p.startsWith(eventId+"/")))
        throw new Error("Eine Galeriedatei ist nicht eindeutig diesem BKL zugeordnet.");
      const batch=JSON.stringify(data.paths);
      if(batch===previousBatch) throw new Error("Der Dateispeicher hat die Bereinigung nicht bestätigt.");
      previousBatch=batch;
      const removal=await window.bklSupabase.storage.from("bkl-gallery").remove(data.paths);
      if(removal.error) throw removal.error;
    }
    showModal("BKL vollständig gelöscht",`„${selected.name||"Unbenannt"}“ und seine zugeordneten Daten und Galeriedateien wurden entfernt.`,[{label:"OK"}]);
  }catch(e){
    showModal(databaseDeleted?"Galerie-Bereinigung offen":"Löschung nicht bestätigt",
      databaseDeleted
        ? "Die Veranstaltungsdaten sind gelöscht. Wähle im Löschmenü „Bereinigung offen“, um die Galerie fertig zu bereinigen. "+e.message
        : "Öffne das Löschmenü erneut, um den Stand zu prüfen. "+e.message,[{label:"OK"}]);
  }finally{bklEventDeletionInProgress=false;}
}
$("deleteEventBtn")?.addEventListener("click",openDeleteEventSelection);
loadEventData();
loadMap();
syncEventOverview();
renderPublicEventUI();
if(countdownTimer) clearInterval(countdownTimer);
countdownTimer=setInterval(updateCountdown,1000);

renderAccountState();
renderTeamState();
renderRoleState();


const bklAudio=$("bklAudio"),musicToggle=$("musicToggle");let hymnStarted=false;
function startBklHymn(){if(!bklAudio)return;hymnStarted=true;bklAudio.volume=.72;const p=bklAudio.play();if(p&&p.catch)p.catch(()=>{});if(musicToggle){musicToggle.classList.add("playing");musicToggle.textContent="♫"}}
function pauseBklHymn(){if(!bklAudio)return;bklAudio.pause();if(musicToggle){musicToggle.classList.remove("playing");musicToggle.textContent="▶"}}
if(musicToggle)musicToggle.addEventListener("click",()=>{if(!hymnStarted||bklAudio.paused)startBklHymn();else pauseBklHymn()});

// V0.6 Demo: configurable minimum age. In production this comes from event admin settings.
function currentMinimumAge(){ return Number(eventData?.minAge||18); }
function currentEventDay(){ return eventDateObject(eventData) || new Date("2099-12-31T12:00:00"); }
const eventMinimumAge = 18;
const eventDay = new Date("2099-12-31T12:00:00");

function ageOnDate(birth, target){
  let age=target.getFullYear()-birth.getFullYear();
  const md=target.getMonth()-birth.getMonth();
  if(md<0 || (md===0 && target.getDate()<birth.getDate())) age--;
  return age;
}
const registerRealBtn=$("registerRealBtn"), resendSignupBtn=$("resendSignupBtn");
const resendSignupIdle="BESTÄTIGUNGSMAIL ERNEUT ANFORDERN";
// An explicit, allowlisted address prevents cross-origin referrers from truncating the BKL-App path.
const signupConfirmationRedirect="https://s44sfh9hr7-wq.github.io/BKL-App/";
let signupRequestActive=false,signupRetryAfter=0,signupRefreshTimer;
function signupFeedback(kind,message){
  const box=$("ageResult");
  if(box){box.className="eligibility-box "+kind;box.textContent=message;}
}
function updateSignupActions(){
  clearTimeout(signupRefreshTimer);
  const remaining=Math.max(0,Math.ceil((signupRetryAfter-Date.now())/1000));
  if(registerRealBtn)registerRealBtn.disabled=signupRequestActive||remaining>0;
  if(resendSignupBtn){
    resendSignupBtn.disabled=signupRequestActive||remaining>0;
    resendSignupBtn.textContent=remaining>0?"ERNEUT VERSUCHEN IN "+remaining+" S":resendSignupIdle;
  }
  if(remaining>0)signupRefreshTimer=setTimeout(updateSignupActions,1000);
}
function delaySignupRetry(){signupRetryAfter=Date.now()+60000;}
const signupCheckMail="Falls eine Bestätigung für diese Adresse aussteht, prüfe dein Postfach und den Spam-Ordner. Wenn nichts ankommt, kannst du die Mail nach einer Minute erneut anfordern.";
const signupTryLater="Die Registrierung konnte gerade nicht bestätigt werden. Deine Eingaben bleiben erhalten. Warte kurz und versuche es erneut oder fordere die Bestätigungsmail erneut an.";
registerRealBtn?.addEventListener("click",async()=>{
  if(signupRequestActive||Date.now()<signupRetryAfter)return;
  const first=$("registerFirstName")?.value.trim(),last=$("registerLastName")?.value.trim();
  const alias=$("registerAlias")?.value.trim(),emailInput=$("registerEmail"),email=emailInput?.value.trim();
  const birth=$("birthDate")?.value,password=$("registerPassword")?.value||"";
  if(!first||!last||!alias||!email||!birth||!password||!$("registerPrivacy")?.checked){
    signupFeedback("blocked","Bitte alle Pflichtfelder ausfüllen und die Datenschutzhinweise bestätigen.");return;
  }
  if(!emailInput.validity.valid){signupFeedback("blocked","Bitte eine gültige E-Mail-Adresse eingeben.");return;}
  if(password.length<8){signupFeedback("blocked","Das Passwort muss mindestens 8 Zeichen lang sein.");return;}
  if(!window.bklSupabase){signupFeedback("blocked",signupTryLater);return;}
  signupRequestActive=true;updateSignupActions();
  try{
    const {data,error}=await window.bklSupabase.auth.signUp({email,password,options:{emailRedirectTo:signupConfirmationRedirect,data:{first_name:first,last_name:last,alias,date_of_birth:birth}}});
    delaySignupRetry();
    if(error){
      if(["user_already_exists","email_exists","email_address_not_authorized"].includes(error.code))signupFeedback("allowed",signupCheckMail);
      else signupFeedback("blocked",signupTryLater);
      return;
    }
    if(data?.session&&data.user){
      const {error:pe}=await window.bklSupabase.from("profiles").upsert({id:data.user.id,first_name:first,last_name:last,alias,date_of_birth:birth},{onConflict:"id"});
      if(pe)console.error("Profilanlage:",pe);
      await syncAuthState();
      signupFeedback("allowed","Dein BKL-Konto ist angemeldet.");
    }else signupFeedback("allowed",signupCheckMail);
  }catch{delaySignupRetry();signupFeedback("blocked",signupTryLater);}
  finally{signupRequestActive=false;updateSignupActions();}
});
resendSignupBtn?.addEventListener("click",async()=>{
  if(signupRequestActive||Date.now()<signupRetryAfter)return;
  const input=$("registerEmail"),email=input?.value.trim();
  if(!email||!input.validity.valid){signupFeedback("blocked","Bitte eine gültige E-Mail-Adresse eingeben.");return;}
  if(!window.bklSupabase){signupFeedback("blocked","Gerade keine Verbindung. Bitte versuche es später erneut.");return;}
  signupRequestActive=true;updateSignupActions();
  try{await window.bklSupabase.auth.resend({type:"signup",email,options:{emailRedirectTo:signupConfirmationRedirect}});}
  catch{/* Die Rückmeldung bleibt unabhängig vom Kontostatus neutral. */}
  finally{delaySignupRetry();signupRequestActive=false;signupFeedback("allowed",signupCheckMail);updateSignupActions();}
});

async function ensureProfileAfterLogin(){
  if(!window.bklSupabase||!currentAuthUser||currentProfile) return;
  const m=currentAuthUser.user_metadata||{};
  if(!m.first_name||!m.last_name||!m.alias||!m.date_of_birth) return;
  const {error}=await window.bklSupabase.from("profiles").upsert({
    id:currentAuthUser.id,first_name:m.first_name,last_name:m.last_name,alias:m.alias,date_of_birth:m.date_of_birth
  },{onConflict:"id"});
  if(!error) await loadOwnProfile();
}
const paymentBtn=$("paymentReceivedBtn"), approveBtn=$("approveTeamBtn");
if(paymentBtn){
  paymentBtn.addEventListener("click",()=>{
    $("paymentStatus").textContent="EINGEGANGEN ✓";
    approveBtn.disabled=false;
    $("auditText").textContent="Zahlungseingang wurde in der Demo administrativ verbucht.";
  });
}
if(approveBtn){
  approveBtn.addEventListener("click",()=>{
    $("approvalStatus").textContent="BESTÄTIGT · STARTBERECHTIGT ✓";
    approveBtn.disabled=true;
    const mail=$("mailConfirmCheck").checked;
    $("auditText").textContent="Team wurde administrativ bestätigt."+ (mail?" Bestätigungs-E-Mail an Teammitglieder ist vorgesehen.":" E-Mail-Versand wurde abgewählt.");
    showModal("Team bestätigt","Die Hopfenhelden sind jetzt in dieser Demo startberechtigt."+ (mail?" Eine Bestätigungs-E-Mail würde im Produktivsystem automatisch versendet.":""),[{label:"OK"}]);
  });
}


let galleryEvents=[],gallerySelectedEventId=null,galleryRows=[];
async function loadGalleryEvents(){
 if(!window.bklSupabase)return [];
 const organizer=!!currentAuthUser&&isOrganizerRole(),viewer=currentAuthUser?.id||null,generation=eventAccessGeneration;
 const {data,error}=organizer
   ? await window.bklSupabase.from("bkl_event_state").select("id,app_data,updated_at").order("updated_at",{ascending:false})
   : await bklPublicEventMetadata();
 if(error||generation!==eventAccessGeneration||viewer!==(currentAuthUser?.id||null)||organizer!==(!!currentAuthUser&&isOrganizerRole()))return []; galleryEvents=(data||[]).map(dbEventToApp).filter(Boolean).sort((a,b)=>String(b.date||"").localeCompare(String(a.date||""))); return galleryEvents;
}
function galleryEventName(e){return e?.name||e?.shortName||"BKL";}
function youtubeVideoId(url){try{const u=new URL(String(url||""));if(u.protocol!=="https:"&&u.protocol!=="http:")return "";if(u.hostname==="youtu.be")return u.pathname.split("/").filter(Boolean)[0]||"";if(u.hostname==="youtube.com"||u.hostname.endsWith(".youtube.com")||u.hostname==="youtube-nocookie.com"||u.hostname.endsWith(".youtube-nocookie.com")){if(u.pathname==="/watch")return u.searchParams.get("v")||"";const m=u.pathname.match(/^\/(?:shorts|embed|live)\/([^/?#]+)/);return m?m[1]:"";}}catch(_){}return "";}
function youtubeThumb(url){return youtubeVideoId(url)==="kvUARHZ64sc"?"./assets/youtube-kvUARHZ64sc.jpg":"";}
function bklConfirmExternal(title,description,action){
 showModal(title,description,[{label:"Ja",action:()=>{modal.close();action();}},{label:"Nein"}]);
}
function bklOpenExternalVideo(raw){
 let url;try{url=new URL(raw);if(!["http:","https:"].includes(url.protocol))return;}catch(_){return;}
 const youtube=!!youtubeVideoId(url.href)||url.hostname==="youtube.com"||url.hostname.endsWith(".youtube.com")||url.hostname==="youtu.be"||url.hostname==="youtube-nocookie.com"||url.hostname.endsWith(".youtube-nocookie.com");
 bklConfirmExternal(youtube?"YouTube öffnen?":"Video öffnen?",youtube?"Beim Öffnen werden Daten (z. B. deine IP-Adresse) an Google/YouTube übertragen.":"Beim Öffnen werden Daten (z. B. deine IP-Adresse) an "+url.hostname+" übertragen.",()=>window.open(url.href,"_blank","noopener,noreferrer"));
}
async function saveGalleryVideo(eventId,url,title){
 if(!eventId)throw new Error("Bitte einen BKL auswählen.");
 const clean=String(url||"").trim(); if(!/^https?:\/\//i.test(clean))throw new Error("Bitte einen vollständigen Video-Link eingeben.");
 const {error}=await window.bklSupabase.from("bkl_gallery_media").insert({event_id:eventId,uploader_id:currentAuthUser.id,file_name:title||"Video",storage_path:`external:${crypto.randomUUID()}`,public_url:"",status:isOrganizerRole()?"approved":"pending",media_type:"video",external_url:clean,title:title||null});if(error)throw error;
}
async function renderGallery(){
 const host=$("galleryDynamic"); if(!host)return;
 try{
 if(!window.bklSupabase)throw new Error("Supabase-Verbindung nicht verfügbar.");
 host.innerHTML='<div class="empty-state"><p>Galerie wird geladen …</p></div>';
 const allEvents=await loadGalleryEvents();
 const permittedEvents=isOrganizerRole()?allEvents:allEvents.filter(e=>e.type!=="test");
 const events=window.BKLArchiveGalleryEventId?permittedEvents.filter(e=>e._dbId===window.BKLArchiveGalleryEventId):permittedEvents;
 const {data,error}=await window.bklSupabase.from("bkl_gallery_media").select("*").eq("status","approved").order("created_at",{ascending:false});
 if(error){host.innerHTML=`<div class="empty-state"><h3>GALERIE NICHT VERFÜGBAR</h3><p>${esc(error.message)}</p><p>Bitte supabase-v0984.sql ausführen.</p></div>`;return;}
 const rows=data||[];
 if(!events.length){host.innerHTML='<div class="empty-state"><h3>NOCH KEIN BKL</h3><p>Sobald eine Veranstaltung existiert, kann ihr eine Galerie zugeordnet werden.</p></div>';return;}
 host.innerHTML=events.map(e=>{const media=rows.filter(m=>m.event_id===e._dbId);return `<section class="gallery-event-card"><div class="gallery-event-head"><div><span class="event-status">${esc(String(e.status||"BKL").toUpperCase())}</span><h2>${esc(galleryEventName(e))}</h2></div><strong>${e.date?new Date(e.date+'T12:00:00').toLocaleDateString('de-DE'):''}</strong></div><div class="photo-grid">${media.length?media.map(m=>m.media_type==='video'
 ? `<button class="photo-tile featured-photo gallery-video-tile" data-gallery-video-open="${esc(m.external_url||'')}"><img src="${esc(youtubeThumb(m.external_url)||'./assets/bkl-logo.png')}" alt="Videovorschau"><span class="gallery-play">▶</span><small>${esc(m.title||m.file_name||'Video')}</small></button>`
 : `<button class="photo-tile featured-photo" data-gallery-open="${esc(m.public_url)}"><img src="${esc(m.public_url)}" alt="Galeriefoto"></button>`).join(''):'<div class="placeholder-photo photo-tile"><span>–</span><small>Noch keine freigegebenen Fotos</small></div>'}</div></section>`}).join('');
 host.querySelectorAll('[data-gallery-open]').forEach(b=>b.onclick=()=>openGalleryPhoto(b.dataset.galleryOpen));
 host.querySelectorAll('[data-gallery-video-open]').forEach(b=>b.onclick=()=>bklOpenExternalVideo(b.dataset.galleryVideoOpen));
 }catch(e){
  console.warn("Galerie konnte nicht geladen werden:",e);
  host.innerHTML=`<div class="empty-state"><h3>GALERIE NICHT VERFÜGBAR</h3><p>${esc(e?.message||String(e))}</p><button class="btn btn-outline" id="galleryRetryBtn">ERNEUT VERSUCHEN</button></div>`;
  $("galleryRetryBtn")?.addEventListener("click",renderGallery);
 }
}
// Gallery photos stay inside the app: full-screen preview, no new browser tab.
function openGalleryPhoto(url){
 if(!url)return;
 let viewer=document.getElementById('bklGalleryPhotoViewer');
 if(!viewer){
  viewer=document.createElement('dialog');
  viewer.id='bklGalleryPhotoViewer';
  viewer.setAttribute('aria-label','Galeriefoto vergrößert');
  viewer.style.cssText='padding:0;border:0;background:transparent;max-width:100vw;max-height:100dvh;width:100vw;height:100dvh;overflow:hidden;';
  viewer.innerHTML='<div style="position:relative;width:100%;height:100%;display:flex;align-items:center;justify-content:center;background:rgba(0,0,0,.94);padding:55px 12px 20px;box-sizing:border-box"><button type="button" aria-label="Foto schließen" style="position:absolute;top:12px;right:18px;border:1px solid #777;border-radius:50%;width:44px;height:44px;background:#171717;color:white;font-size:32px;cursor:pointer">×</button><img alt="Galeriefoto in Großansicht" style="display:block;max-width:100%;max-height:100%;object-fit:contain"></div>';
  viewer.querySelector('button').addEventListener('click',()=>viewer.close());
  viewer.addEventListener('click',e=>{if(e.target===viewer) viewer.close();});
  document.body.appendChild(viewer);
 }
 viewer.querySelector('img').src=url;
 if(!viewer.open)viewer.showModal();
}
async function openGalleryModeration(){
 if(!isOrganizerRole())return; showPage('gallery-moderation');
 const sel=$("galleryAdminEventSelect"); const events=await loadGalleryEvents();
 sel.innerHTML=events.map(e=>`<option value="${esc(e._dbId)}">${esc(galleryEventName(e))}${e.date?' · '+new Date(e.date+'T12:00:00').toLocaleDateString('de-DE'):''}</option>`).join('');
 // Use the BKL actively selected in administration, not the first (newest) option.
 const activeId=localStorage.getItem(ADMIN_SELECTED_EVENT_KEY);
 if(activeId && events.some(e=>e._dbId===activeId))sel.value=activeId;
 gallerySelectedEventId=sel.value||null; await loadGalleryAdminRows();
}
async function loadGalleryAdminRows(){
 const host=$("moderationList"); if(!host||!gallerySelectedEventId)return;
 const {data,error}=await window.bklSupabase.from('bkl_gallery_media').select('*').eq('event_id',gallerySelectedEventId).order('created_at',{ascending:false});
 if(error){host.innerHTML=`<div class="empty-state"><p>${esc(error.message)}</p></div>`;return;} galleryRows=data||[];
 const pending=galleryRows.filter(x=>x.status==='pending').length; if($("pendingCount"))$("pendingCount").textContent=String(pending);
 host.innerHTML=galleryRows.length?galleryRows.map(m=>`<article class="moderation-card">${m.media_type==='video'?`<img class="moderation-image" src="${esc(youtubeThumb(m.external_url)||'./assets/bkl-logo.png')}" alt="Video">`:`<img class="moderation-image" src="${esc(m.public_url)}" alt="Upload">`}<div class="moderation-body"><span class="eyebrow">${esc(m.status.toUpperCase())}</span><h3>${esc(m.file_name||'Foto')}</h3><p>${new Date(m.created_at).toLocaleString('de-DE')}</p><div class="moderation-actions">${m.status!=='approved'?`<button data-gallery-approve="${m.id}">FREIGEBEN</button>`:`<button data-gallery-hide="${m.id}">AUSBLENDEN</button>`}<button class="danger-lite" data-gallery-delete="${m.id}">LÖSCHEN</button></div></div></article>`).join(''):'<div class="empty-state"><h3>NOCH KEINE FOTOS</h3><p>Für diesen BKL wurden noch keine Fotos hochgeladen.</p></div>';
 host.querySelectorAll('[data-gallery-approve]').forEach(b=>b.onclick=()=>setGalleryStatus(b.dataset.galleryApprove,'approved'));
 host.querySelectorAll('[data-gallery-hide]').forEach(b=>b.onclick=()=>setGalleryStatus(b.dataset.galleryHide,'hidden'));
 host.querySelectorAll('[data-gallery-delete]').forEach(b=>b.onclick=()=>deleteGalleryMedia(b.dataset.galleryDelete));
}
async function setGalleryStatus(id,status){const {error}=await window.bklSupabase.from('bkl_gallery_media').update({status,reviewed_at:new Date().toISOString()}).eq('id',id);if(error){showModal('Nicht möglich',error.message,[{label:'OK'}]);return;}await loadGalleryAdminRows();}
async function deleteGalleryMedia(id){const row=galleryRows.find(x=>String(x.id)===String(id));if(!row)return;showModal('Foto löschen?','Das Foto wird dauerhaft aus der Galerie und dem Speicher entfernt.',[{label:'ABBRECHEN'},{label:'LÖSCHEN',action:async()=>{if(row.media_type!=='video')await window.bklSupabase.storage.from('bkl-gallery').remove([row.storage_path]);const {error}=await window.bklSupabase.from('bkl_gallery_media').delete().eq('id',id);if(error){showModal('Nicht möglich',error.message,[{label:'OK'}]);return;}if(modal.open)modal.close();await loadGalleryAdminRows();}}]);}
async function uploadGalleryFile(file,eventId,adminUpload=false){
 if(!file)throw new Error('Es wurde kein Foto ausgewählt.');
 if(!eventId)throw new Error('Es wurde kein BKL ausgewählt.');
 if(!currentAuthUser?.id)throw new Error('Bitte melde dich erneut an.');
 const allowed=['image/jpeg','image/png','image/webp'];
 if(!allowed.includes(String(file.type||'').toLowerCase()))throw new Error('Dieses Bildformat wird noch nicht unterstützt. Bitte JPEG, PNG oder WebP verwenden.');
 const ext=(file.name.split('.').pop()||'jpg').toLowerCase();
 const path=`${eventId}/${currentAuthUser.id}/${Date.now()}-${crypto.randomUUID()}.${ext}`;
 const {error:upErr}=await window.bklSupabase.storage.from('bkl-gallery').upload(path,file,{contentType:file.type,upsert:false});
 if(upErr)throw new Error('Speicher-Upload fehlgeschlagen: '+upErr.message);
 const {data:urlData}=window.bklSupabase.storage.from('bkl-gallery').getPublicUrl(path);
 const status=isOrganizerRole()?'approved':'pending';
 const {error}=await window.bklSupabase.from('bkl_gallery_media').insert({event_id:eventId,uploader_id:currentAuthUser.id,file_name:file.name,storage_path:path,public_url:urlData.publicUrl,status});
 if(error){
   await window.bklSupabase.storage.from('bkl-gallery').remove([path]);
   throw new Error('Galerie-Eintrag fehlgeschlagen: '+error.message);
 }
}
function chooseGalleryImages({multiple=false,onFiles}={}){
 const inp=document.createElement('input');
 inp.type='file'; inp.accept='image/jpeg,image/png,image/webp'; inp.multiple=!!multiple;
 inp.style.position='fixed'; inp.style.left='-9999px'; inp.style.width='1px'; inp.style.height='1px'; inp.style.opacity='0';
 document.body.appendChild(inp);
 const cleanup=()=>{setTimeout(()=>inp.remove(),0);};
 inp.addEventListener('change',async()=>{
   const files=Array.from(inp.files||[]);
   if(!files.length){cleanup();return;}
   try{await onFiles?.(files);}finally{cleanup();}
 },{once:true});
 inp.click();
}
const galleryUploadBtn=$("galleryUploadBtn");
if(galleryUploadBtn)galleryUploadBtn.addEventListener('click',async()=>{if(!demoLoggedIn){showModal('Konto erforderlich','Fotos können nur von angemeldeten Nutzern hochgeladen werden.',[{label:'ZU MEINEM KONTO',action:()=>{modal.close();showPage('account')}},{label:'ABBRECHEN'}]);return;}const events=await loadGalleryEvents();if(!events.length){showModal('Kein BKL vorhanden','Es ist noch keine Veranstaltung vorhanden.',[{label:'OK'}]);return;}showModal('Foto hochladen','Wähle den BKL und anschließend ein Foto. Nutzer-Uploads warten auf Orga-Freigabe.',[{label:'ABBRECHEN'},{label:'FOTO AUSWÄHLEN',action:()=>{const eventId=$('galleryUploadEvent')?.value;modal.close();chooseGalleryImages({multiple:false,onFiles:async(files)=>{try{showModal('Foto wird hochgeladen','Bitte einen Moment …',[]);await uploadGalleryFile(files[0],eventId,false);modal.close();showModal('Upload eingereicht',isOrganizerRole()?'Das Foto wurde veröffentlicht.':'Das Foto wartet auf die Freigabe durch das Orga-Team.',[{label:'OK'}]);await renderGallery();}catch(e){if(modal.open)modal.close();showModal('Upload nicht möglich',e?.message||String(e),[{label:'OK'}]);}}});}}]);setTimeout(()=>{const body=$('modalText');if(body)body.innerHTML+=`<label class="modal-field">BKL<select id="galleryUploadEvent">${events.map(e=>`<option value="${esc(e._dbId)}">${esc(galleryEventName(e))}</option>`).join('')}</select></label>`;},0);});
$("galleryAdminEventSelect")?.addEventListener('change',e=>{gallerySelectedEventId=e.target.value;loadGalleryAdminRows();});
$("galleryAdminUploadBtn")?.addEventListener('click',()=>{if(!gallerySelectedEventId){showModal('Kein BKL ausgewählt','Bitte zuerst einen BKL auswählen.',[{label:'OK'}]);return;}const eventId=gallerySelectedEventId;chooseGalleryImages({multiple:true,onFiles:async(files)=>{try{showModal('Fotos werden hochgeladen',`${files.length} Foto${files.length===1?'':'s'} werden übertragen …`,[]);for(const f of files)await uploadGalleryFile(f,eventId,true);if(modal.open)modal.close();await loadGalleryAdminRows();showModal('Upload abgeschlossen','Die Orga-Fotos wurden direkt freigegeben.',[{label:'OK'}]);}catch(e){if(modal.open)modal.close();showModal('Upload nicht möglich',e?.message||String(e),[{label:'OK'}]);}}});});

async function openGalleryVideoDialog(fixedEventId=null){
 if(!demoLoggedIn){showModal("Konto erforderlich","Video-Links können nur von angemeldeten Nutzern eingereicht werden.",[{label:"OK"}]);return;}
 const events=await loadGalleryEvents();if(!events.length)return;
 if(fixedEventId && !events.some(e=>e._dbId===fixedEventId))throw new Error("BKL nicht gefunden.");
 showModal("Video-Link hinzufügen","YouTube und andere externe Videolinks können einem BKL fest zugeordnet werden.",[{label:"ABBRECHEN"},{label:"SPEICHERN",action:async()=>{try{await saveGalleryVideo($("galleryVideoEvent")?.value,$("galleryVideoUrl")?.value,$("galleryVideoTitle")?.value);modal.close();showModal("Video gespeichert",isOrganizerRole()?"Das Video ist veröffentlicht.":"Das Video wartet auf Orga-Freigabe.",[{label:"OK"}]);await renderGallery();}catch(e){showModal("Nicht gespeichert",e.message,[{label:"OK"}]);}}}]);
 setTimeout(()=>{const body=$("modalText");if(body)body.innerHTML+=`<label class="modal-field">BKL<select id="galleryVideoEvent">${events.filter(e=>!fixedEventId||e._dbId===fixedEventId).map(e=>`<option value="${esc(e._dbId)}">${esc(galleryEventName(e))}</option>`).join("")}</select></label><label class="modal-field">VIDEO-LINK<input id="galleryVideoUrl" type="url" placeholder="https://www.youtube.com/watch?v=…"></label><label class="modal-field">TITEL (OPTIONAL)<input id="galleryVideoTitle" type="text"></label>`;},0);
}
$("videoLinkBtn")?.addEventListener("click",()=>openGalleryVideoDialog());
$("galleryAdminVideoBtn")?.addEventListener("click",()=>{if(!gallerySelectedEventId){showModal("Kein BKL ausgewählt","Bitte zuerst einen BKL auswählen.",[{label:"OK"}]);return;}openGalleryVideoDialog(gallerySelectedEventId);});
function upd(){const l=$("moderationList"),c=$("pendingCount");if(l&&c)c.textContent=l.querySelectorAll(".moderation-card:not(.done)").length}
document.querySelectorAll(".approve-photo,.reject-photo").forEach(b=>b.addEventListener("click",()=>{const c=b.closest(".moderation-card");c.classList.add("done");c.querySelector(".moderation-actions").innerHTML=b.classList.contains("approve-photo")?"<strong style='color:#76d680'>FREIGEGEBEN ✓</strong>":"<strong style='color:#c47474'>ABGELEHNT</strong>";upd()}));upd();


// Public signup labels, entry points and capacity share one server response.
function formatRegistrationDate(v){
  const m=String(v||"").match(/^(\d{4})-(\d{2})-(\d{2})T(\d{2}:\d{2})/);
  return m?`${m[3]}.${m[2]}.${m[1]}, ${m[4]} Uhr`:"";
}
function publicRegistrationLabel(status,ev){
  if(status==="published"){
    const opening=formatRegistrationDate(ev?.regOpen);
    return opening?`ANMELDUNG ÖFFNET AM ${opening.toUpperCase()}`:"ANMELDESTART NOCH NICHT FESTGELEGT";
  }
  return statusLabel(status);
}
async function updatePublicRegistration(ev=publicEvent(),rerender=false){
  const seq=(updatePublicRegistration.seq||0)+1;
  updatePublicRegistration.seq=seq;
  const eventId=ev?._dbId;
  const apply=open=>{
    $("detailEventActions")?.classList.toggle("hidden",!open);
    $("detailEventFinalSignup")?.classList.toggle("hidden",!open);
    document.querySelector('#homeEventActions [data-page="signup"]')?.classList.toggle("hidden",!open);
    document.querySelectorAll("[data-bkl-registration-action]").forEach(button=>button.disabled=!open);
  };
  const setStatus=(label,open=false)=>{
    for(const id of ["nextEventStatus","detailEventStatus","participationRegistrationStatus"]){
      const badge=$(id);if(!badge)continue;
      if(badge.textContent!==label)badge.textContent=label;
      badge.classList.toggle("event-status-open",open);
      badge.classList.toggle("event-status-done",!open);
    }
  };
  const progress=document.querySelector('.team-progress');
  const counter=progress?.querySelector('.team-progress-top strong');
  const limitLabel=progress?.querySelector('.team-progress-top span');
  const bar=progress?.querySelector('.progress-track .progress-fill');
  let free=progress?.querySelector('[data-bkl-free-places]');
  if(progress&&!free){
    free=document.createElement('div');free.dataset.bklFreePlaces='true';
    free.style.cssText='font-size:.85rem;color:#f4a900;margin-top:8px;font-weight:700';
    progress.appendChild(free);
  }
  const eligible=eventId&&ev.type!=="test"&&["published","registration-open","registration-closed","running"].includes(ev.status);
  const number=v=>Number.isSafeInteger(v)&&v>=0;
  const countUI=(count,limit)=>{
    if(counter)counter.textContent=number(count)
      ? (limit>0 ? `${count} von ${limit} Teams bestätigt` : `Bestätigte Teams: ${count}`)
      : 'Teamzahl derzeit nicht verfügbar';
    if(limitLabel)limitLabel.textContent=limit>0?`Limit: ${limit} Teams`:'Limit noch festzulegen';
    if(bar)bar.style.width=number(count)&&limit>0?`${Math.min(100,count/limit*100)}%`:'0%';
  };
  if(rerender||updatePublicRegistration.event!==eventId||!eligible){
    apply(false);
    setStatus(eligible?"ANMELDESTATUS WIRD GEPRÜFT":"KEINE VERANSTALTUNG");
    countUI(null,eligible&&number(Number(ev.teamLimit))?Number(ev.teamLimit):null);
    if(free)free.textContent='';
  }
  updatePublicRegistration.event=eventId;
  if(!eligible)return;
  const isCurrent=()=>seq===updatePublicRegistration.seq&&publicEvent()?._dbId===eventId;
  const unavailable=()=>{
    if(!isCurrent())return;
    apply(false);
    countUI(null,number(Number(ev.teamLimit))?Number(ev.teamLimit):null);
    if(free)free.textContent='';
    setStatus(ev.status==="running"?"BKL LÄUFT":"ANMELDESTATUS DERZEIT NICHT VERFÜGBAR");
  };
  try{
    if(!window.bklSupabase){unavailable();return;}
    const {data,error}=await window.bklSupabase.rpc("bkl_public_registration_summary",{p_event_id:eventId});
    if(!isCurrent())return;
    if(error||!data||!["published","registration-open","registration-closed","running"].includes(data.status)){
      unavailable();return;
    }
    const open=data.status==="registration-open";
    // A response without a positive bookable count may open the button only when no limit is set.
    const bookable=number(data.bookable)&&data.bookable>0;
    const available=open&&(data.team_limit===null||bookable);
    if(open&&!available){unavailable();return;}
    apply(available);
    setStatus(publicRegistrationLabel(data.status,ev),available);
    countUI(data.confirmed,number(data.team_limit)?data.team_limit:null);
    if(free)free.textContent=data.at_capacity===true&&data.status==="registration-closed"
      ? 'Alle Teamplätze belegt'
      : open&&bookable ? (data.bookable===1?'Noch 1 Teamplatz frei':`Noch ${data.bookable} Teamplätze frei`) : '';
  }catch(_){unavailable();}
}
function renderPrivateRehearsalCards(source){
 const area=$("adminTestEventArea"), cards=$("adminTestEventCards");
 if(!area||!cards)return;
 const allowed=demoLoggedIn&&!!currentAuthUser&&isOrganizerRole();
 const byId=new Map();
 if(allowed)for(const e of source??[...adminEventList,...(window.BKL_EVENT_CACHE||[])])
   if(e?._dbId&&e.type==="test")byId.set(e._dbId,e);
 const events=Array.from(byId.values()).filter(e=>["draft","published","registration-open","registration-closed","running"].includes(e.status));
 area.classList.toggle("hidden",!events.length);
 cards.replaceChildren();
 for(const ev of events){
   const b=document.createElement("button");b.type="button";b.className="event-card event-card-featured";
   b.innerHTML=`<div class="event-card-content"><span class="event-kicker">NUR FÜR ORGA / MASTER · ${esc(statusLabel(ev.status))}</span><h2>${esc(ev.name||"Test-BKL")}</h2><div class="event-meta"><span>📅 ${esc(formatEventDate(ev))}</span><span>📍 ${esc(ev.location||"––")}</span></div><div class="event-card-action">PROBELAUF ÖFFNEN <span>→</span></div></div>`;
   b.onclick=async()=>{
     const viewer=currentAuthUser?.id;if(!viewer||!isOrganizerRole())return;
     await loadAdminEventManager();
     if(viewer!==currentAuthUser?.id||!isOrganizerRole())return;
     const current=adminEventList.find(e=>e._dbId===ev._dbId&&e.type==="test");
     if(!current||["completed","archived"].includes(current.status))return;
     selectAdminEvent(current._dbId);
     if(current.status==="draft"){
       showModal(current.name||"Privater Probelauf","Der Test-BKL ist gespeichert und nur für euch sichtbar. Damit sich die Orga anmelden kann, muss ein Master die Einrichtung abschließen und den Probelauf freigeben.",[{label:"SCHLIESSEN"},{label:"ZUR EINRICHTUNG",action:()=>{modal.close();showPage("admin");renderAdminRole();}}]);
       return;
     }
     await openBklRehearsalTeams(current._dbId);
   };
   cards.append(b);
 }
}
function renderPublicEventUI(){
  window.bklRegularConsent?.refresh();
  const ev=publicEvent();
  const has=!!ev;
  document.querySelectorAll('[data-page="share-event"]').forEach(button=>button.disabled=!bklPublicShareUrl(ev));
  clearCountdown();

  $("homeEventActions")?.classList.toggle("hidden",!has);
  $("publicRouteSection")?.classList.toggle("hidden",!has);
  if($("homeNewsEventName")) $("homeNewsEventName").textContent=has ? ev.name : "BKL";
  $("nextEventCard")?.classList.toggle("hidden",!has || ev.type==="test");
  $("noNextEvent")?.classList.toggle("hidden",has && ev.type!=="test");

  renderPrivateRehearsalCards();

  if(has){
    if($("nextEventName")) $("nextEventName").textContent=ev.name;
    if($("nextEventDate")) $("nextEventDate").textContent="📅 "+formatEventDate(ev);
    if($("nextEventLocation")) $("nextEventLocation").textContent="📍 "+(ev.location||"––");
    if($("detailEventName")) $("detailEventName").textContent=ev.name;
    if($("detailEventDateTime")) $("detailEventDateTime").textContent=formatEventDate(ev);
    if($("detailFactDate")) $("detailFactDate").textContent=formatEventDate(ev,false);
    if($("detailFactStart")) $("detailFactStart").textContent=(ev.startTime||"––")+(ev.startTime?" Uhr":"");
    if($("detailFactLocation")) $("detailFactLocation").textContent=ev.location||"––";
    if($("detailFactDistance")) $("detailFactDistance").textContent=ev.distance ? `ca. ${ev.distance} km` : "––";
    if($("detailFactFee")) $("detailFactFee").textContent=`${Number(ev.fee||0).toLocaleString("de-DE")} € / ${ev.feeMode==="team"?"Team":"Person"}`;
    const regText=ev.regOpen&&ev.regClose?`${formatRegistrationDate(ev.regOpen)} – ${formatRegistrationDate(ev.regClose)}`:ev.regOpen?`Ab ${formatRegistrationDate(ev.regOpen)}`:ev.regClose?`Bis ${formatRegistrationDate(ev.regClose)}`:"Termin folgt";
    if($("detailFactRegistration")) $("detailFactRegistration").textContent=regText;
    if($("detailFactTeamLimit")) $("detailFactTeamLimit").textContent=Number(ev.teamLimit)>0?`max. ${Number(ev.teamLimit)} Teams`:"noch festzulegen";
    if($("detailEventDescription")) $("detailEventDescription").textContent=ev.description||"Für diese Veranstaltung ist noch keine Beschreibung hinterlegt.";
    if($("detailSponsorsHeading")) $("detailSponsorsHeading").textContent="SPONSOREN "+(ev.shortName||ev.name||"BKL").toUpperCase();
    if($("detailLocationHeading")) $("detailLocationHeading").textContent=(ev.location||"––").toUpperCase();
    if($("detailDistanceHeading")) $("detailDistanceHeading").textContent=ev.distance ? `CA. ${ev.distance} KM` : "––";
    bklRenderStartMap(ev);
    const liveAllowed=ev.status==="running" && demoLoggedIn;
    $("openLiveMapFromEvent")?.classList.toggle("hidden",!liveAllowed);
    if($("routeAccessHint")) $("routeAccessHint").textContent=liveAllowed
      ? "Der BKL läuft. Für dein angemeldetes Konto ist zusätzlich die Live-Karte verfügbar."
      : "Öffentliche Streckenübersicht. Live-Daten und Checkpoints sind nur für angemeldete Nutzer während des laufenden BKL sichtbar.";

  }else{
    bklRenderStartMap(null);
    if($("detailEventDescription")) $("detailEventDescription").textContent="";
    if($("detailSponsorsHeading")) $("detailSponsorsHeading").textContent="SPONSOREN";
    if($("detailEventStatus")) $("detailEventStatus").textContent="KEINE VERANSTALTUNG";
    if($("detailEventName")) $("detailEventName").textContent="DERZEIT KEIN BKL";
    if($("detailEventDateTime")) $("detailEventDateTime").textContent="––";
    ["detailFactDate","detailFactStart","detailFactLocation","detailFactDistance","detailFactFee","detailLocationHeading","detailDistanceHeading"].forEach(id=>{if($(id)) $(id).textContent="––";});
    $("detailEventActions")?.classList.add("hidden");
  }
  updatePublicRegistration(ev,true);
  updateCountdown();
}
setInterval(()=>{if(!document.hidden)updatePublicRegistration();},15000);
document.addEventListener("visibilitychange",()=>{if(!document.hidden)updatePublicRegistration();});

// V0.9.9.7 – Kamera-Scanner; die Wertung erfolgt ausschließlich über Supabase.
let bklScannerInstance=null;
let bklScannerBusy=false;
let bklScannerLibraryPromise=null;
function scannerNotice(message){const el=$("scannerStatus");if(el)el.textContent=message;}
let bklScannerPrivateId=null;
function scannerEvent(privateId=null){
 if(privateId&&demoLoggedIn&&isOrganizerRole()){
  const selected=privateId;
  const event=[eventData,...(window.BKL_EVENT_CACHE||[]),...adminEventList]
    .find(e=>e?._dbId===selected&&e.type==="test");
  if(event)return event;
 }
 return privateId?null:publicEvent();
}
function extractBklScanToken(raw){
 const value=String(raw||"").trim();if(!value)return "";
 try{const url=new URL(value,location.href);const token=url.searchParams.get("scan");if(token)return token.trim();
   if(url.origin===location.origin && url.pathname===location.pathname)return "";
   if(/^https?:/i.test(value))return "";
 }catch(e){}
 return /^[A-Za-z0-9_-]{8,512}$/.test(value)?value:"";
}
function bklTimeLabel(seconds){const n=Math.max(0,Math.round(Number(seconds)||0));return n%60===0?`${n/60} Minuten`:`${Math.floor(n/60)} Min. ${n%60} Sek.`;}
async function runBklQuiz(token){
 const {data:preview,error:previewError}=await window.bklSupabase.rpc("bkl_quiz_preview",{p_token:token});
 if(previewError)throw previewError;
 if(!preview?.ok){showModal("BONUS-QUIZ",preview?.message||"Quiz nicht verfügbar",[{label:"OK"}]);return;}
 const dialog=$("modal"),holder=$("modalActions"),closeButton=$("modalClose"),message=$("modalText");
 const consent=await new Promise(resolve=>{
  const closed=()=>resolve(false);
  dialog.addEventListener("close",closed,{once:true});
  showModal("🎁 BONUS-QUIZ ENTDECKT!",`Beantwortet die folgende Frage innerhalb von ${preview.time_limit_seconds} Sekunden richtig und sichert eurem Team ${bklTimeLabel(preview.bonus_seconds)} Zeitguthaben!`,[
   {label:"QUIZ STARTEN",action:()=>{dialog.removeEventListener("close",closed);holder.textContent="";message.textContent="Frage wird geladen …";resolve(true);}},
   {label:"ABBRECHEN"}
  ]);
 });
 if(!consent)return;
 const preventCancel=e=>e.preventDefault();
 closeButton.disabled=true;
 dialog.addEventListener("cancel",preventCancel);
 let quiz;
 const requestedAt=performance.now();
 try{
  const {data,error}=await window.bklSupabase.rpc("bkl_quiz_start",{p_token:token});
  if(error)throw error;
  quiz=data;
 }finally{
  closeButton.disabled=false;
  dialog.removeEventListener("cancel",preventCancel);
 }
 if(!dialog.open)return;
 $("modalTitle").textContent="🧠 BONUS-QUIZ";
 message.textContent=quiz.question;
 const countdown=document.createElement("p");countdown.className="bkl-quiz-countdown";
 dialog.querySelector(".modal-inner").insertBefore(countdown,holder);
 // The server starts the clock between request and response. Use that interval
 // for the display; leave final acceptance to the server, never time out early.
 const duration=Math.max(0,Number(quiz.seconds_remaining)||0)*1000;
 const displayEnd=requestedAt+duration, latestEnd=performance.now()+duration;
 await new Promise(resolve=>{
  let finished=false,didClose=false,timer=null;
  const cleanup=()=>{clearInterval(timer);countdown.remove();};
  const closed=()=>{finished=true;didClose=true;cleanup();resolve();};
  dialog.addEventListener("close",closed,{once:true});
  const submit=async answer=>{
   if(finished||!dialog.open)return;
   finished=true;cleanup();holder.querySelectorAll("button").forEach(b=>b.disabled=true);
   message.textContent="Antwort wird geprüft …";
   try{
    const {data,error}=await window.bklSupabase.rpc("bkl_quiz_answer",{p_attempt_id:quiz.attempt_id,p_answer:answer});
    if(error)throw error;
    if(!didClose&&dialog.open)showModal(data?.ok?"🏆 RICHTIG BEANTWORTET!":"QUIZ BEENDET",data?.message||"Quiz abgeschlossen",[{label:"OK"}]);
    if(data?.ok)await refreshLiveProgress();
   }catch(e){if(!didClose&&dialog.open)showModal("QUIZ-FEHLER",e?.message||"Antwort konnte nicht geprüft werden.",[{label:"OK"}]);}
  };
  (quiz.answers||[]).forEach((answer,i)=>{
   const b=document.createElement("button");b.className="secondary";b.textContent=`${i+1}. ${answer}`;b.onclick=()=>submit(i+1);holder.appendChild(b);
  });
  const tick=()=>{
   const now=performance.now(),remaining=Math.max(0,Math.ceil((displayEnd-now)/1000));
   countdown.textContent=remaining>0?`⏱ ${remaining} Sekunden`:"⏱ Zeitgrenze erreicht. Der Server prüft, ob die Antwort rechtzeitig ist.";
   if(now>=latestEnd)submit(0);
  };
  holder.querySelector("button")?.focus({preventScroll:true});
  timer=setInterval(tick,150);tick();
 });
}
async function submitBklScan(raw){
 if(bklScannerBusy)return;
 const token=extractBklScanToken(raw);
 if(!token){scannerNotice("Kein gültiger BKL-QR-Code erkannt.");return;}
 if(!demoLoggedIn||!currentAuthUser){scannerNotice("Bitte zuerst anmelden.");return;}
 if(!window.bklSupabase){scannerNotice("Supabase-Verbindung fehlt.");return;}
 bklScannerBusy=true;scannerNotice("QR-Code wird serverseitig geprüft …");
 try{
  const {data,error}=await window.bklSupabase.rpc("bkl_process_scan",{p_token:token});if(error)throw error;
  const result=Array.isArray(data)?data[0]:data;
  if(result?.message==="QUIZ_START"){scannerNotice("Quizstation erkannt.");await runBklQuiz(token);return;}
  const message=result?.message||"Scan verarbeitet.";scannerNotice(message);
  const title=result?.accepted?(result.kind==="bonus"?"🎁 BONUS ENTDECKT!":result.kind==="checkpoint"?"🏁 CHECKPOINT ERREICHT!":"🏆 ZIEL ERREICHT!"):"QR-CODE NICHT GEWERTET";
  showModal(title,message,[{label:"OK"}]);if(result?.accepted)await refreshLiveProgress();
 }catch(error){const message=error?.message||"Scan fehlgeschlagen.";scannerNotice(message);showModal("QR-SCAN FEHLGESCHLAGEN",message,[{label:"OK"}]);}
 finally{bklScannerBusy=false;}
}
function loadBklScannerLibrary(){
 if(window.Html5Qrcode)return Promise.resolve();
 if(bklScannerLibraryPromise)return bklScannerLibraryPromise;
 bklScannerLibraryPromise=new Promise((resolve,reject)=>{
  const script=document.createElement("script");script.src="https://unpkg.com/html5-qrcode@2.3.8/html5-qrcode.min.js";
  script.onload=()=>window.Html5Qrcode?resolve():reject(new Error("Scannerbibliothek nicht verfügbar"));
  script.onerror=()=>reject(new Error("Scannerbibliothek konnte nicht geladen werden. Internetverbindung prüfen."));
  document.head.appendChild(script);
 }).catch(e=>{bklScannerLibraryPromise=null;throw e});
 return bklScannerLibraryPromise;
}
async function stopBklScanner(){
 const scanner=bklScannerInstance;bklScannerInstance=null;
 if(!scanner)return;
 try{if(scanner.isScanning)await scanner.stop();}catch(e){console.warn("Scanner-Stopp:",e)}
 try{scanner.clear()}catch(e){}
}
async function openBklScanner(privateEventId=null){
 if(!demoLoggedIn||!currentAuthUser){scannerNotice("Bitte zuerst anmelden.");return;}
 bklScannerPrivateId=privateEventId;
 let ev=scannerEvent(privateEventId);
 if(!ev?._dbId){scannerNotice(privateEventId?"Dieser Test-BKL ist für dein Konto nicht verfügbar.":"Kein aktiver BKL gefunden.");return;}
 const id=ev._dbId, userId=currentAuthUser.id;
 try{
  const result=privateEventId
    ? await window.bklSupabase.from("bkl_event_state").select("id,app_data").eq("id",id).single()
    : await bklPublicEventMetadata(id);
  const {error}=result;
  const data=privateEventId?result.data:(Array.isArray(result.data)&&result.data.length===1?result.data[0]:null);
  if(currentAuthUser?.id!==userId||bklScannerPrivateId!==privateEventId||!$("scannerPage")?.classList.contains("active-page"))return;
  if(error||data?.id!==id||(data.app_data?.type||"regular")!==(privateEventId?"test":"regular")||(privateEventId&&!isOrganizerRole())){
   scannerNotice("Der BKL konnte für den Scanner nicht geladen werden.");return;
  }
  ev={...ev,status:data.app_data.status};
 }catch(e){scannerNotice("Der Rennstatus konnte nicht geladen werden.");return;}
 if(!ev?._dbId||ev.status!=="running"){
  scannerNotice("Der QR-Scanner ist nur während eines laufenden BKL verfügbar.");return;
 }
 if(!navigator.mediaDevices?.getUserMedia){scannerNotice("Kamera nicht verfügbar. HTTPS und Kameraberechtigung prüfen.");return;}
 await stopBklScanner();
 scannerNotice("Kamera wird gestartet …");
 try{
  await loadBklScannerLibrary();
  if(!$("scannerPage")?.classList.contains("active-page"))return;
  const scanner=new window.Html5Qrcode("bklCameraReader",{verbose:false});bklScannerInstance=scanner;
  await scanner.start({facingMode:"environment"},{fps:10,qrbox:{width:240,height:240}},async decoded=>{
    if(bklScannerBusy||bklScannerInstance!==scanner)return;
    const token=extractBklScanToken(decoded);
    if(!token){
      scannerNotice("Kein BKL-Code. Die Kamera bleibt an – halte einen BKL-QR-Code in den Rahmen.");
      return;
    }
    await stopBklScanner();
    await submitBklScan(token);
  },()=>{});
  scannerNotice("QR-Code in den Rahmen halten.");
 }catch(e){scannerNotice("Kamera konnte nicht gestartet werden: "+(e?.message||String(e)));await stopBklScanner();}
}
$("scannerStart")?.addEventListener("click",()=>openBklScanner(bklScannerPrivateId));
$("scannerStop")?.addEventListener("click",async()=>{await stopBklScanner();scannerNotice("Kamera gestoppt.")});
$("scannerManualForm")?.addEventListener("submit",async e=>{e.preventDefault();await stopBklScanner();await submitBklScan($("scannerManualToken")?.value)});
document.addEventListener("click",e=>{const target=e.target.closest?.("[data-page]");if(target&&target.dataset.page!=="scanner")stopBklScanner()});
async function handleIncomingQr(){
 const token=new URLSearchParams(location.search).get("scan");if(!token)return;
 history.replaceState({},document.title,location.pathname+location.hash);
 if(!demoLoggedIn){
  // Token bis nach erfolgreicher Anmeldung in diesem Tab aufbewahren.
  sessionStorage.setItem("bklPendingScan",token);
  showPage("account");showModal("Anmeldung erforderlich","Bitte anmelden. Der QR-Code wird danach geprüft.",[{label:"OK"}]);return;
 }
 await submitBklScan(token);
}
async function resumePendingBklScan(){
 if(!demoLoggedIn)return;
 const token=sessionStorage.getItem("bklPendingScan");if(!token)return;
 sessionStorage.removeItem("bklPendingScan");await submitBklScan(token);
}
let liveProgressRows=[];
async function refreshLiveProgress(){if(!window.bklSupabase||!eventData?._dbId)return;const {data,error}=await window.bklSupabase.rpc("bkl_live_progress",{p_event_id:eventData._dbId});if(error)return;liveProgressRows=Array.isArray(data)?data:[];renderLiveProgress();}
function renderLiveProgress(){const list=$("liveProgressList"),map=$("liveMapEditor");if(list)list.innerHTML=liveProgressRows.length?liveProgressRows.map(x=>`<div class="account-admin-card"><div class="account-admin-main"><strong>${esc(x.team_name||"Team")}</strong><small>${esc(x.last_label||"START")} · ${x.last_scan_at?new Date(x.last_scan_at).toLocaleTimeString("de-DE"):"noch kein Scan"}</small></div></div>`).join(""):'<div class="empty-state"><p>Noch keine gültigen Scans.</p></div>';if(map){map.querySelectorAll(".live-team-marker").forEach(n=>n.remove());const groups=new Map();liveProgressRows.forEach(x=>{if(x.map_x==null||x.map_y==null)return;const k=`${Number(x.map_x).toFixed(2)}|${Number(x.map_y).toFixed(2)}`;if(!groups.has(k))groups.set(k,[]);groups.get(k).push(x)});groups.forEach((rows,k)=>{const [x,y]=k.split("|");const n=document.createElement("button");n.type="button";n.className="live-team-marker";n.style.left=`${x}%`;n.style.top=`${y}%`;n.textContent=rows.length===1?(rows[0].team_name||"1 Team"):`${rows.length} Teams`;n.title=rows.map(r=>r.team_name||"Team").join(", ");n.onclick=()=>showModal(rows[0]?.last_label||"TEAM-POSITION",rows.map(r=>`${r.team_name||"Team"} · ${r.last_scan_at?new Date(r.last_scan_at).toLocaleTimeString("de-DE"):""}`).join("\n"),[{label:"OK"}]);map.appendChild(n)});}}
$("refreshLiveProgress")?.addEventListener("click",refreshLiveProgress);

// PWA-Basis
if ("serviceWorker" in navigator && location.protocol.startsWith("http")) {
  navigator.serviceWorker.register("./service-worker.js").catch(()=>{});
}

document.addEventListener("click",e=>{const c=e.target.closest("[data-admin-module],[data-module],.admin-module-card,.admin-card");if(c&&c.closest("#adminDashboard,.admin-dashboard,.admin-grid,[data-admin-dashboard]"))setTimeout(jumpToOpenAdminModule,0);});

// V0.8.8.2 – öffentlicher BKL: Navigation & Streckenansicht
function bklMapTarget(ev){return String(ev?.navTarget||ev?.location||"").trim();}
function bklMapKey(ev){const target=bklMapTarget(ev);return target?JSON.stringify([ev?._dbId||null,target]):"";}
function bklRenderStartMap(ev){
 const frame=$("startMapFrame"),empty=$("startMapEmpty"),button=$("startMapConsentBtn"),notice=$("startMapEmptyNotice");
 if(!frame||!empty||!button||!notice)return;
 const key=bklMapKey(ev);
 if(bklApprovedMapKey!==key)bklApprovedMapKey="";
 const loaded=!!key&&bklApprovedMapKey===key;
 const src=loaded?"https://www.google.com/maps?q="+encodeURIComponent(bklMapTarget(ev))+"&output=embed":"about:blank";
 if(frame.getAttribute("src")!==src)frame.setAttribute("src",src);
 empty.classList.toggle("hidden",loaded);
 button.classList.toggle("hidden",!key);
 notice.classList.toggle("hidden",!!key);
}
$("startMapConsentBtn")?.addEventListener("click",()=>{
 const key=bklMapKey(publicEvent());if(!key)return;
 bklConfirmExternal("Maps öffnen?","Beim Öffnen werden Daten (z. B. deine IP-Adresse) an Google Maps übertragen.",()=>{
  const ev=publicEvent();
  if(bklMapKey(ev)!==key||!$("eventDetailPage")?.classList.contains("active-page"))return;
  bklApprovedMapKey=key;bklRenderStartMap(ev);
 });
});
function openStartNavigation(){
  const ev=publicEvent()||eventData;
  const target=bklMapTarget(ev),key=bklMapKey(ev);
  if(!target){showModal("Kein Navigationsziel","Für diese Veranstaltung ist noch kein Start-/Zielpunkt hinterlegt.",[{label:"OK"}]);return;}
  const url="https://www.google.com/maps/dir/?api=1&destination="+encodeURIComponent(target);
  bklConfirmExternal("Maps öffnen?","Beim Öffnen werden Daten (z. B. deine IP-Adresse) an Google Maps übertragen.",()=>{
   if(bklMapKey(publicEvent()||eventData)===key)window.open(url,"_blank","noopener,noreferrer");
  });
}
$("startNavigationBtn")?.addEventListener("click",openStartNavigation);
$("startNavigation")?.addEventListener("click",openStartNavigation);
$("startNavigation")?.addEventListener("keydown",e=>{if(e.key==="Enter"||e.key===" "){e.preventDefault();openStartNavigation()}});
function openRouteImage(){$("routeImageModal")?.classList.remove("hidden");document.body.classList.add("modal-open")}
function closeRouteImage(){$("routeImageModal")?.classList.add("hidden");document.body.classList.remove("modal-open")}
$("publicRouteMap")?.addEventListener("click",openRouteImage);
$("routeImageClose")?.addEventListener("click",closeRouteImage);
document.addEventListener("click",e=>{if(e.target.closest("#routeImageClose"))closeRouteImage();});
$("routeImageModal")?.addEventListener("click",e=>{if(e.target.id==="routeImageModal")closeRouteImage()});
document.addEventListener("keydown",e=>{if(e.key==="Escape")closeRouteImage()});


// V0.9.2 – Supabase-Session übernehmen.
window.addEventListener("load", async()=>{
  if(!window.bklSupabase) return;
  await syncAuthState();
  await ensureProfileAfterLogin();
  await syncAuthState();
  window.bklSupabase.auth.onAuthStateChange((event,session)=>{
    if(event==="INITIAL_SESSION")return;
    if(event==="PASSWORD_RECOVERY"){
      // A verified recovery event is handled after the account state is checked.
      setTimeout(()=>void bklOpenVerifiedRecovery(),0);
      return;
    }
    setTimeout(async()=>{
    if(currentAuthUser?.id!==session?.user?.id){clearPrivilegedEventMemory();demoRole="user";window.bklRegularConsent?.invalidate();}
    const previouslyOrganizer=isOrganizerRole();
    currentAuthUser=session?.user||null; demoLoggedIn=!!currentAuthUser;
    window.bklProfilePhoto?.sessionChanged();
    renderBklTeamNotices();
    window.bklMyRegistration?.sessionChanged();
    if(demoLoggedIn){await loadOwnProfile();if(previouslyOrganizer&&!isOrganizerRole())clearPrivilegedEventMemory();await ensureProfileAfterLogin();}
    else if(previouslyOrganizer)clearPrivilegedEventMemory();
    await syncAuthState();
    },0);
  });
  // The initial notification may have been emitted before this script loaded.
  await bklOpenVerifiedRecovery();
});
async function bklOpenVerifiedRecovery(){
  const {data:{session}}=await window.bklSupabase.auth.getSession();
  if(!window.bklPasswordRecovery?.matches(session)){
    if(window.bklPasswordRecovery?.pending())window.bklPasswordRecovery.clear();
    return;
  }
  if(currentAuthUser?.id!==session.user.id)await syncAuthState();
  const {data:{session:current}}=await window.bklSupabase.auth.getSession();
  if(window.bklPasswordRecovery?.matches(current)&&currentAuthUser?.id===current?.user?.id&&!currentProfile?.account_locked){
    if(modal?.open)modal.close();
    showPage("password-recovery");
  }
}


document.addEventListener("click",(e)=>{
  const btn=e.target.closest?.(".password-toggle");
  if(!btn)return;
  const input=document.getElementById(btn.dataset.passwordTarget);
  if(!input)return;
  const show=input.type==="password";
  input.type=show?"text":"password";
  btn.textContent=show?"🙈":"👁";
  btn.setAttribute("aria-label",show?"Passwort ausblenden":"Passwort anzeigen");
  btn.setAttribute("aria-pressed",show?"true":"false");
});

$("adminNewEventTop")?.addEventListener("click",()=>{$("newEventBtn")?.click();setTimeout(()=>document.querySelector("#eventAdminPanel")?.scrollIntoView({behavior:"smooth",block:"start"}),120);});


// V0.10.0.0.1 – Teilnehmer-/Teamverwaltung über serverseitig geschützte RPCs.
let bklTeamCurrent=null;
let regularTeamNotice=null, rehearsalTeamNotices=[], teamOverviewVersion=0, rehearsalNoticeVersion=0;
let teamNoticePoll=null, lastInviteNoticeKey="";
const bklNoticeEventStatus=new Set(["published","registration-open","registration-closed","running"]);
function currentRehearsalNoticeEvents(){
 return (window.BKL_EVENT_CACHE||[]).filter(e=>e?._dbId&&e.type==="test"&&bklNoticeEventStatus.has(e.status));
}
function regularTeamForNotice(){
 if(!demoLoggedIn||!currentAuthUser||isOrganizerRole()||!publicParticipantAgeEligible())return null;
 return regularTeamNotice?.userId===currentAuthUser.id&&regularTeamNotice.eventId===publicEvent()?._dbId?regularTeamNotice:null;
}
function currentBklTeamInvitations(){
 if(!demoLoggedIn||!currentAuthUser)return [];
 const regular=regularTeamForNotice();
 if(regular?.team?.membership_status==="invited"&&regular.team.status==="forming"){
  return [{userId:regular.userId,eventId:regular.eventId,team:regular.team,isTest:false}];
 }
 if(!isOrganizerRole())return [];
 const currentEvents=new Set(currentRehearsalNoticeEvents().map(ev=>ev._dbId));
 return rehearsalTeamNotices.filter(r=>r.userId===currentAuthUser.id&&currentEvents.has(r.eventId));
}
function renderBklTeamNotices(){
 void window.bklReplacement?.refreshAccount();
 const regular=regularTeamForNotice(), team=regular?.team;
 const own=$("bklOwnTeamCard");
 if(own){
  const show=!!team?.id&&team.membership_status==="active"&&team.status!=="withdrawn";
  own.hidden=!show;
  $("bklOwnTeamCardName").textContent=show?team.name||"Dein Team":"";
 }
 const invitations=currentBklTeamInvitations();
 for(const [id,items] of [["bklAccountInvitations",invitations],["bklParticipationInvitations",invitations.filter(r=>!r.isTest)]]){
  const host=$(id);if(!host)continue;
  const key=JSON.stringify(items.map(r=>[r.userId,r.eventId,r.team.id,r.team.name,r.eventName]));
  if(host.dataset.invitesKey===key)continue;
  host.dataset.invitesKey=key;
  host.hidden=!items.length;
  host.replaceChildren(...items.map(r=>{
   const button=document.createElement("button");
   button.type="button";button.className="bkl-invite-card";
   const title=document.createElement("span");title.className="bkl-team-kicker";
   title.textContent=r.isTest?"Teameinladung · Probelauf":"Teameinladung";
   const name=document.createElement("span");name.className="bkl-team-card-name";
   name.textContent=r.team.name||"Ein Team hat dich eingeladen";
   const action=document.createElement("strong");action.textContent="Einladung annehmen →";
   button.append(title,name);
   if(r.eventName){
    const event=document.createElement("span");event.textContent=r.eventName;button.append(event);
   }
   button.append(action);
   button.onclick=()=>openBklInvitationConfirmation(r);
   return button;
  }));
 }
 if($("bklInviteDot"))$("bklInviteDot").hidden=!invitations.length;
 if($("bklBottomAccount"))$("bklBottomAccount").setAttribute("aria-label",invitations.length?"Konto, offene Teameinladung":"Konto");
 const key=invitations.map(r=>r.userId+":"+r.eventId+":"+r.team.id).join("|");
 if(key!==lastInviteNoticeKey){
  lastInviteNoticeKey=key;
  if($("bklInviteAnnouncement"))$("bklInviteAnnouncement").textContent=key?"Du hast eine offene Teameinladung. Du findest sie unter Konto.":"";
 }
}
function openBklInvitationConfirmation(invite){
 const stillCurrent=()=>currentBklTeamInvitations().some(r=>r.userId===invite.userId&&r.eventId===invite.eventId&&r.team.id===invite.team.id);
 if(!stillCurrent()){void refreshBklTeamNotices();return;}
 let busy=false;
 showModal("Teameinladung","Möchtest du die Einladung von „"+(invite.team.name||"Dein Team")+"“ annehmen?",[
  {label:"EINLADUNG ANNEHMEN",action:async()=>{
   if(busy||!stillCurrent())return;
   busy=true;
   const actions=$("modalActions"),submit=actions.querySelector("button");
   if(submit){submit.disabled=true;submit.textContent="WIRD ANGENOMMEN …";}
   const message=$("modalText");
   try{
    const {data,error}=await window.bklSupabase.rpc("bkl_team_action",{p_event_id:invite.eventId,p_action:"accept_invitation",p_team_id:invite.team.id});
    if(error)throw error;
    if(currentAuthUser?.id!==invite.userId)return;
    if(invite.isTest)rehearsalTeamNotices=rehearsalTeamNotices.filter(r=>r.eventId!==invite.eventId||r.team.id!==invite.team.id);
    else if(regularTeamNotice?.team?.id===invite.team.id)regularTeamNotice=null;
    renderBklTeamNotices();
    if(modal.open&&actions.contains(submit)){
     if(invite.isTest)showModal("Einladung angenommen",data?.message||"Du bist jetzt im Testteam.",[{label:"OK"}]);
     else {modal.close();showPage("team");}
    }
    if(invite.isTest)await refreshRehearsalTeamNotices();else await refreshRealTeam();
   }catch(e){
    if(modal.open&&actions.contains(submit)){
     message.textContent=e?.message||"Die Einladung konnte nicht angenommen werden.";
     submit.disabled=false;submit.textContent="ERNEUT VERSUCHEN";
    }
    void refreshBklTeamNotices();
   }finally{busy=false;}
  }},
  {label:"ABBRECHEN"}
 ]);
}
async function refreshRehearsalTeamNotices(){
 const request=++rehearsalNoticeVersion,userId=currentAuthUser?.id;
 if(!userId||!isOrganizerRole()||!window.bklSupabase){rehearsalTeamNotices=[];renderBklTeamNotices();return;}
 const results=await Promise.all(currentRehearsalNoticeEvents().map(async ev=>{
  try{
   const {data,error}=await window.bklSupabase.rpc("bkl_my_team_overview",{p_event_id:ev._dbId});
   if(error)return rehearsalTeamNotices.find(r=>r.userId===userId&&r.eventId===ev._dbId)||null;
   const team=data?.team;
   return team?.membership_status==="invited"&&team.status==="forming"?{userId,eventId:ev._dbId,eventName:ev.name,team,isTest:true}:null;
  }catch{return rehearsalTeamNotices.find(r=>r.userId===userId&&r.eventId===ev._dbId)||null;}
 }));
 if(request!==rehearsalNoticeVersion||userId!==currentAuthUser?.id||!isOrganizerRole())return;
 rehearsalTeamNotices=results.filter(Boolean);
 renderBklTeamNotices();
}
function refreshBklTeamNotices(){
 renderBklTeamNotices();
 const userId=currentAuthUser?.id;
 if(!demoLoggedIn||!userId)return Promise.resolve();
 const scope=isOrganizerRole()?"rehearsal":publicEvent()?._dbId;
 if(teamNoticePoll?.userId===userId&&teamNoticePoll.scope===scope)return teamNoticePoll.promise;
 const request={userId,scope};
 teamNoticePoll=request;
 request.promise=(isOrganizerRole()?refreshRehearsalTeamNotices():refreshRealTeam({noticeOnly:true}))
  .finally(()=>{if(teamNoticePoll===request)teamNoticePoll=null;});
 return request.promise;
}
setInterval(()=>{if(!document.hidden)void refreshBklTeamNotices();},30000);
document.addEventListener("visibilitychange",()=>{if(!document.hidden)void refreshBklTeamNotices();});
function bklRegistrationEvent(){
 const ev=publicEvent();
 if(!ev?._dbId)throw new Error("Keine veröffentlichte Veranstaltung verfügbar.");
 return ev;
}
async function bklTeamRpc(action,extra={}){
 if(!window.bklSupabase||!currentAuthUser)throw new Error("Bitte zuerst anmelden.");
 const ev=bklRegistrationEvent();
 const {data,error}=await window.bklSupabase.rpc("bkl_team_action",{p_event_id:ev._dbId,p_action:action,p_team_id:null,p_team_name:null,p_consents:null,...extra});
 if(error)throw error;
 return data;
}
const bklTeamStatusLabels=Object.freeze({
  forming:"In Gründung",submitted:"Eingereicht",payment_open:"Zahlung offen",
  payment_confirmed:"Zahlung verbucht",participation_confirmed:"Teilnahme bestätigt",
  review_required:"Orga-Prüfung erforderlich",withdrawn:"Zurückgezogen"
});
const bklTeamMemberLabels=Object.freeze({active:"Mitglied",invited:"Einladung offen",requested:"Beitrittsanfrage offen"});
function bklTeamRosterHtml(members){
  if(!Array.isArray(members))return "";
  if(!members.length)return '<p>Die Mitgliederliste ist erst nach dem Beitritt sichtbar.</p>';
  return `<h3>Teammitglieder</h3><ul>${members.map(m=>{
    const notes=[m.self?"Du":null,m.captain?"Kapitän":null,m.status!=="active"?bklTeamMemberLabels[m.status]:null,
      m.ready===true?"Bestätigungen vollständig":m.ready===false?"Bestätigungen ausstehend":null].filter(Boolean).join(" · ");
    return `<li><strong>${escapeHtml(m.alias||"Mitglied")}</strong>${notes?" · "+escapeHtml(notes):""}</li>`;
  }).join("")}</ul>`;
}
async function loadBklOwnTeam(ev=bklRegistrationEvent()){
  const result=await window.bklSupabase.rpc("bkl_my_team_overview",{p_event_id:ev._dbId});
  if(!result.error)return result.data;
  if(result.error.code==="PGRST202"||result.error.code==="42883")return bklTeamRpc("my_team");
  throw result.error;
}
async function refreshRealTeam({noticeOnly=false}={}){
 const userId=currentAuthUser?.id, ev=publicEvent();
 if(!userId||isOrganizerRole()||!ev?._dbId){regularTeamNotice=null;renderBklTeamNotices();return;}
 if(noticeOnly&&$("teamPage")?.classList.contains("active-page"))return;
 const version=++teamOverviewVersion;
 const current=()=>version===teamOverviewVersion&&currentAuthUser?.id===userId&&publicEvent()?._dbId===ev._dbId&&!isOrganizerRole();
 renderBklTeamNotices();
 try{
  const data=await loadBklOwnTeam(ev);
  if(!current())return;
  regularTeamNotice={userId,eventId:ev._dbId,team:data?.team||null};
  renderBklTeamNotices();
  if(noticeOnly)return;
  bklTeamCurrent=data?.team||null;
  demoHasTeam=!!bklTeamCurrent;
  renderTeamState();
  const box=$("teamDemoState");
  if(box&&bklTeamCurrent){
    const t=bklTeamCurrent;
    box.innerHTML=`<h2>${escapeHtml(t.name)}</h2><p>Teamstatus: <strong>${escapeHtml(bklTeamStatusLabels[t.status]||"Unbekannter Status")}</strong></p><p>Deine Mitgliedschaft: ${escapeHtml(bklTeamMemberLabels[t.membership_status]||"Unbekannt")}</p>${bklTeamRosterHtml(t.members)}<p>Team-ID für Einladungen: <code>${escapeHtml(t.id)}</code></p>${t.captain_id===currentAuthUser.id&&t.status==='forming'?'<button class="btn btn-orange full-btn" id="bklSubmitTeam">TEAM ZUR PRÜFUNG EINREICHEN</button><button class="btn btn-outline full-btn" id="bklInviteMember">MITGLIED EINLADEN</button><button class="btn btn-outline full-btn" id="bklApproveRequest">BEITRITTSANFRAGE BESTÄTIGEN</button>':''}<button class="btn btn-outline full-btn" data-page="participant-registration">PERSÖNLICHE ANMELDUNG</button>`;
    $("bklInviteMember")?.addEventListener('click',async()=>{const alias=prompt('Alias des registrierten Nutzers:');if(!alias)return;try{const r=await bklTeamRpc('invite',{p_team_id:t.id,p_team_name:alias});showModal('Einladung',r.message,[{label:'OK'}]);refreshRealTeam();}catch(e){showModal('Einladung fehlgeschlagen',e.message,[{label:'OK'}]);}});
    $("bklApproveRequest")?.addEventListener('click',async()=>{const alias=prompt('Alias des anfragenden Nutzers:');if(!alias)return;try{const r=await bklTeamRpc('approve_request',{p_team_id:t.id,p_team_name:alias});showModal('Beitrittsanfrage',r.message,[{label:'OK'}]);refreshRealTeam();}catch(e){showModal('Bestätigung fehlgeschlagen',e.message,[{label:'OK'}]);}});
    const captainScope=()=>current()&&$("teamPage")?.classList.contains("active-page")&&bklTeamCurrent?.id===t.id;
    $("bklSubmitTeam")?.addEventListener("click",async()=>{try{await bklSubmitWithTeamSize({team:t,event:ev,scope:captainScope,read:()=>loadBklOwnTeam(ev),perform:async()=>{const r=await bklTeamRpc("submit",{p_team_id:t.id});showModal("Team eingereicht",r.message,[{label:"OK"}]);refreshRealTeam();}});}catch(e){if(captainScope())showModal("Einreichen nicht möglich",e.message,[{label:"OK"}]);}});
    window.bklTeamPhoto?.mount(box,{team:t,event:ev,scope:captainScope});
    mountBklCaptainControls(box,{team:t,event:ev,scope:captainScope});
    mountBklOwnTeamExit(box,{team:t,event:ev});
  }
 }catch(e){
  if(!current()||noticeOnly)return;
  console.error("Teamstatus:",e);
  const box=$("teamEmptyState");if(box)box.querySelector('p').textContent="Teamstatus derzeit nicht abrufbar: "+e.message;
 }
}
function bklOwnTeamExitOption(team,userId,eventStatus){
 if(!team?.id||!userId||team.membership_status!=="active")return null;
 if(!["published","registration-open","registration-closed"].includes(eventStatus)){
  return {hint:"Nach dem Start sind Änderungen nur über die Orga möglich."};
 }
 if(team.status!=="forming"){
  return {hint:"Das Team ist bereits eingereicht. Wenn du nicht mehr teilnehmen kannst, wende dich bitte an die Orga."};
 }
 if(team.captain_id!==userId)return {action:"leave",label:"Team verlassen"};
 const hasMore=team.members?.some(m=>m.status==="active"&&m.self!==true);
 if(hasMore)return {hint:"Als Kapitän kannst du das Amt vor Einreichung an ein anderes aktives Mitglied übertragen. Danach kannst du das Team verlassen."};
 return {action:"delete_draft",label:"Eigenes Team löschen"};
}
function mountBklOwnTeamExit(host,{team,event,returnToTest=false}){
 if(!host||!event?._dbId)return;
 const userId=currentAuthUser?.id, option=bklOwnTeamExitOption(team,userId,event.status);
 if(!option)return;
 const section=document.createElement("section");
 section.className="bkl-own-team-exit";
 const title=document.createElement("h3");title.textContent="Teamzuordnung";
 section.append(title);
 if(option.hint){
  const copy=document.createElement("p");copy.textContent=option.hint;section.append(copy);
 }else{
  const b=document.createElement("button");
  b.type="button";b.className="btn btn-outline full-btn bkl-team-exit-btn";
  b.textContent=option.label;
  b.onclick=()=>confirmBklOwnTeamExit({team,event,userId,option,returnToTest});
  section.append(b);
 }
 host.append(section);
}
function confirmBklOwnTeamExit({team,event,userId,option,returnToTest}){
 if(currentAuthUser?.id!==userId)return;
 const isDelete=option.action==="delete_draft";
 const title=isDelete?"Eigenes Team löschen?":"Team verlassen?";
 const name=(team.name||"dein Team")+(event.name?" · "+event.name:"");
 const copy=isDelete
  ?"„"+name+"“ wird gelöscht. Offene Einladungen und Anfragen für dieses Team verfallen."
  :"Du trittst aus „"+name+"“ aus. Das Team bleibt für die anderen bestehen.";
 let busy=false;
 const close=()=>{modal.close();if(returnToTest)void openBklRehearsalTeams(event._dbId);};
 showModal(title,copy,[
  {label:isDelete?"TEAM LÖSCHEN":"TEAM VERLASSEN",action:async()=>{
   if(busy||currentAuthUser?.id!==userId)return;
   busy=true;
   const actions=$("modalActions"),submit=actions.querySelector("button");
   if(submit){submit.disabled=true;submit.textContent="WIRD GESPEICHERT …";}
   const belongsToDialog=()=>modal.open&&actions.contains(submit)&&currentAuthUser?.id===userId;
   try{
    const {data,error}=await window.bklSupabase.rpc("bkl_team_self_change",{p_event_id:event._dbId,p_team_id:team.id,p_action:option.action});
    if(error||data?.ok!==true)throw error||Error("Die Aktion konnte nicht gespeichert werden.");
    if(currentAuthUser?.id!==userId)return;
    if(!returnToTest&&regularTeamNotice?.eventId===event._dbId&&regularTeamNotice.team?.id===team.id){
     regularTeamNotice=null;
     renderBklTeamNotices();
    }
    if(belongsToDialog()){
     showModal(isDelete?"Team gelöscht":"Team verlassen",data.message||"Die Änderung wurde gespeichert.",[
      {label:returnToTest?"ZU DEN TESTTEAMS":"ZU DEN TEAMS",action:()=>{
       modal.close();
       if(returnToTest)void openBklRehearsalTeams(event._dbId);
       else {showPage("participation");void refreshBklTeamNotices();}
      }},
      {label:"SCHLIESSEN"}
     ]);
    }
    if(returnToTest)void refreshRehearsalTeamNotices();
    else await refreshRealTeam();
    void window.bklMyRegistration?.refreshTile();
   }catch(e){
    if(belongsToDialog()){
     $("modalText").textContent=e?.message||"Die Aktion konnte nicht gespeichert werden.";
     submit.disabled=false;submit.textContent="ERNEUT VERSUCHEN";
    }
   }finally{busy=false;}
  }},
  {label:"ABBRECHEN",action:close}
 ]);
}
function fillParticipantProfile(){
 const p=currentProfile||{};
 const values=[`${p.first_name||''} ${p.last_name||''}`.trim(),p.alias||'',p.date_of_birth||'',currentAuthUser?.email||''];
 document.querySelectorAll('#participantRegistrationPage .readonly-data strong').forEach((el,i)=>el.textContent=values[i]||'Nicht hinterlegt');
}
function openBklTeamInput({title,label,hint,placeholder,submit,busyLabel,validate,run,onSuccess,singleToken=false}){
 const dialog=$("bklTeamInputDialog");
 if(dialog.open)return;
 const form=$("bklTeamInputForm"), input=$("bklTeamInputValue"), error=$("bklTeamInputError");
 const save=$("bklTeamInputSubmit"), cancel=$("bklTeamInputCancel");
 $("bklTeamInputTitle").textContent=title;
 $("bklTeamInputLabel").textContent=label;
 $("bklTeamInputHint").textContent=hint;
 input.value="";
 input.placeholder=placeholder;
 input.spellcheck=!singleToken;
 input.setAttribute("autocapitalize",singleToken?"none":"sentences");
 input.removeAttribute("aria-invalid");
 error.textContent="";
 error.hidden=true;
 let busy=false;
 function setBusy(value){
  busy=value;
  save.disabled=cancel.disabled=value;
  input.readOnly=value;
  save.textContent=value?busyLabel:submit;
 }
 setBusy(false);
 function showError(message,invalid=false){
  error.hidden=false;
  error.textContent=message;
  if(invalid){input.setAttribute("aria-invalid","true");input.focus();}
 }
 input.oninput=()=>{error.hidden=true;error.textContent="";input.removeAttribute("aria-invalid");};
 cancel.onclick=()=>{if(!busy)dialog.close();};
 dialog.oncancel=(event)=>{if(busy)event.preventDefault();};
 form.onsubmit=async(event)=>{
  event.preventDefault();
  if(busy||!dialog.open)return;
  const value=input.value.trim(), validation=validate?.(value);
  if(validation){showError(validation,true);return;}
  error.hidden=true;
  error.textContent="";
  setBusy(true);
  let result;
  try{result=await run(value);}
  catch(e){setBusy(false);showError(e?.message||"Das hat nicht geklappt. Bitte versuch es noch einmal.");return;}
  setBusy(false);
  dialog.close();
  onSuccess(result);
 };
 dialog.showModal();
}
function bklCreateTeam(){
 openBklTeamInput({
  title:"Dein Team gründen",label:"Wie soll dein Team heißen?",hint:"Wähle einen Namen mit 3 bis 80 Zeichen.",
  placeholder:"Teamname",submit:"Team gründen",busyLabel:"Team wird gegründet …",
  validate:name=>{const length=[...name].length;return length<3||length>80?"Der Teamname muss 3 bis 80 Zeichen lang sein.":null;},
  run:name=>bklTeamRpc("create",{p_team_name:name}),
  onSuccess:r=>{
   showModal("Team gegründet",r.message,[{label:"ZU MEINEM TEAM",action:()=>{modal.close();showPage("team");refreshRealTeam();}}]);
   refreshRealTeam();
  }
 });
}
function bklFindTeams(){
 openBklTeamInput({
  title:"Ein Team finden",label:"Nach welchem Team suchst du?",hint:"Lass das Feld leer, um alle offenen Teams zu sehen.",
  placeholder:"Teamname suchen",submit:"Teams anzeigen",busyLabel:"Teams werden gesucht …",
  run:query=>bklTeamRpc("search",{p_team_name:query}),
  onSuccess:r=>{
   if(!r.teams?.length){showModal("Keine Teams","Keine passenden offenen Teams gefunden.",[{label:"OK"}]);return;}
   const options=r.teams.slice(0,20).map(t=>({label:t.name,action:async()=>{modal.close();try{const result=await bklTeamRpc("request",{p_team_id:t.id});showModal("Anfrage gesendet",result.message,[{label:"OK"}]);refreshRealTeam();}catch(e){showModal("Anfrage fehlgeschlagen",e.message,[{label:"OK"}]);}}}));
   options.push({label:"ABBRECHEN"});
   showModal("Offene Teams","Wähle das Team für deine Beitrittsanfrage.",options);
  }
 });
}
function bklJoinCode(){
 openBklTeamInput({
  title:"Einem Team beitreten",label:"Wie lautet dein Team-Code?",hint:"Kopiere die vollständige Team-ID aus deiner Einladung.",
  placeholder:"Team-Code einfügen",submit:"Einladung annehmen",busyLabel:"Einladung wird geprüft …",singleToken:true,
  validate:code=>/^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$/i.test(code)?null:"Bitte gib die vollständige Team-ID ein.",
  run:code=>bklTeamRpc("accept_invitation",{p_team_id:code}),
  onSuccess:r=>{showModal("Teambeitritt",r.message,[{label:"OK"}]);refreshRealTeam();}
 });
}


// V0.10.0.0.2 – Veranstaltungsabhängige Live-Karte und persönliche Kontodaten.
let publicLiveTimer=null;
let publicLiveRequest=0;
let publicLiveEventId=null;
let privateLiveEvent=null;
let liveOpenSequence=0;
function liveEventById(id){
  if(privateLiveEvent) return isOrganizerRole()&&currentAuthUser?.id===privateLiveEvent.viewer&&privateLiveEvent.event._dbId===id ? privateLiveEvent.event : null;
  return publicLiveEvents().find(e=>e._dbId===id);
}
const liveIsVisible=()=>$("publicLivePage")?.classList.contains("active-page");
function publicLiveEvents(){
  return (window.BKL_EVENT_CACHE||[]).filter(e=>e && e.type!=="test" &&
    ["published","registration-open","registration-closed","running","completed","archived"].includes(e.status));
}
function stopPublicLive(){
  if(publicLiveTimer!==null){clearInterval(publicLiveTimer);publicLiveTimer=null;}
  publicLiveRequest++;
}
// Page navigation stops polling; admin's existing live map is unaffected.
const originalShowPageForLive=showPage;
showPage=function(page){
  if(page!=="live"){stopPublicLive();privateLiveEvent=null;liveOpenSequence++;}
  if(page!=="scanner"){bklScannerPrivateId=null;void stopBklScanner();}
  originalShowPageForLive(page);
};
async function openPublicLive(privateEventId=null){
  if(!demoLoggedIn){showPage("account");showModal("Anmeldung erforderlich","Bitte melde dich an, um die Live-Karte zu sehen.",[{label:"OK"}]);return;}
  stopPublicLive();
  const opening=++liveOpenSequence;
  privateLiveEvent=null;
  let events=publicLiveEvents();
  if(privateEventId){
    const viewer=currentAuthUser?.id;
    if(!viewer||!isOrganizerRole())return;
    showPage("live");
    $("publicLiveEventSelect").replaceChildren();
    $("publicLiveMapWrap").classList.add("hidden");
    $("publicLiveTeams").replaceChildren();
    $("publicLiveMarkers").replaceChildren();
    $("publicLiveMessage").textContent="Test-BKL wird geladen …";
    let result;
    try{result=await window.bklSupabase.from("bkl_event_state").select("id,app_data").eq("id",privateEventId).single();}catch(e){result={error:e};}
    if(opening!==liveOpenSequence||viewer!==currentAuthUser?.id||!isOrganizerRole()||!liveIsVisible())return;
    const row=result.data;
    if(result.error||row?.id!==privateEventId||row?.app_data?.type!=="test"){
      $("publicLiveMessage").textContent="Private Test-Live-Karte nicht verfügbar.";return;
    }
    const event={...row.app_data,_dbId:row.id};
    privateLiveEvent={event,viewer};
    events=[event];
  }
  const select=$("publicLiveEventSelect");
  select.replaceChildren();
  events.forEach(ev=>{const opt=document.createElement("option");opt.value=ev._dbId;opt.textContent=ev.name+(ev.date?" · "+ev.date.split("-").reverse().join("."):"");select.appendChild(opt);});
  const initial=privateEventId?events[0]:(publicEvent()||events[0]);
  if(initial)select.value=initial._dbId;
  select.disabled=events.length<2;
  showPage("live");
  if(!events.length){$("publicLiveMessage").textContent="Derzeit ist keine veröffentlichte BKL-Veranstaltung vorhanden.";$("publicLiveMapWrap").classList.add("hidden");$("publicLiveTeams").replaceChildren();return;}
  changePublicLiveEvent();
  publicLiveTimer=setInterval(()=>{if(liveIsVisible() && !document.hidden)refreshPublicLive();},5000);
}
function changePublicLiveEvent(){
  publicLiveRequest++;
  publicLiveEventId=$("publicLiveEventSelect").value;
  const ev=liveEventById(publicLiveEventId);
  const url=ev?.routeMap?.url;
  const wrap=$("publicLiveMapWrap"), img=$("publicLiveMapImage");
  $("publicLiveMarkers").replaceChildren();
  $("publicLiveTeams").replaceChildren();
  wrap.classList.toggle("hidden",!url);
  if(url){img.src=url;img.alt="Streckenkarte: "+ev.name;}
  else img.removeAttribute("src");
  $("publicLiveMessage").textContent=url?"Teamfortschritt wird geladen …":"Für diese Veranstaltung ist keine Streckenkarte hinterlegt.";
  refreshPublicLive();
}
$("publicLiveEventSelect")?.addEventListener("change",changePublicLiveEvent);
$("publicLiveRefresh")?.addEventListener("click",refreshPublicLive);
function livePosition(row,ev){
  const cfg=ev?.checkpointConfig?.map||ev?.mapLayout;
  // The stored event-specific checkpoint layout is authoritative when available.
  let point=null;
  if(["target","finish","ziel"].includes(row.last_kind))point=cfg?.target;
  else if(row.last_kind==="checkpoint")point=(cfg?.checkpoints||[]).find(c=>String(c.routeId)===String(row.last_ref_id));
  // A bonus marker is only the server-generated midpoint of the public route
  // segment, never the actual hidden bonus station coordinates.
  else if(row.last_kind==="bonus")point={x:row.map_x,y:row.map_y};
  if(!point && ["checkpoint","target","finish","ziel"].includes(row.last_kind)){
    point={x:row.map_x,y:row.map_y};
  }
  if(!row.last_kind)point=cfg?.start||cfg?.target||null;
  const x=Number(point?.x),y=Number(point?.y);
  return point && point.x!=null && point.y!=null && Number.isFinite(x)&&Number.isFinite(y)&&x>=0&&x<=100&&y>=0&&y<=100?{x,y}:null;
}
async function refreshPublicLive(){
  const id=publicLiveEventId;
  if(!id||!liveIsVisible()||!window.bklSupabase||!liveEventById(id))return;
  const request=++publicLiveRequest;
  const {data,error}=await window.bklSupabase.rpc("bkl_live_progress",{p_event_id:id});
  if(request!==publicLiveRequest||id!==publicLiveEventId||!liveIsVisible()||!liveEventById(id))return;
  const msg=$("publicLiveMessage"),list=$("publicLiveTeams"),markers=$("publicLiveMarkers");
  if(error){msg.textContent="Live-Fortschritt konnte nicht geladen werden: "+error.message;return;}
  const ev=liveEventById(id);
  const rows=Array.isArray(data)?data:[];
  markers.replaceChildren();list.replaceChildren();
  if(!ev?.routeMap?.url)return;
  if(!rows.length){msg.textContent="Noch keine Teams für diese Veranstaltung vorhanden.";return;}
  const groups=new Map();let withoutPosition=0;
  rows.forEach(row=>{
    const pos=livePosition(row,ev);
    if(!pos)withoutPosition++;
    else{const key=pos.x.toFixed(2)+"|"+pos.y.toFixed(2);if(!groups.has(key))groups.set(key,{pos,rows:[]});groups.get(key).rows.push(row);}
    const card=document.createElement("div");card.className="public-live-team";
    const title=document.createElement("strong");title.textContent=row.team_name||"Team";
    const detail=document.createElement("small");detail.textContent=(row.last_kind?row.last_label||"Checkpoint":"Noch kein Scan")+(row.last_scan_at?" · "+new Date(row.last_scan_at).toLocaleTimeString("de-DE"):"");
    card.append(title,detail);list.append(card);
  });
  groups.forEach(group=>{
    const marker=document.createElement("button");marker.type="button";marker.className="live-team-marker public-live-marker";
    marker.style.left=group.pos.x+"%";marker.style.top=group.pos.y+"%";
    marker.textContent=group.rows.length===1?group.rows[0].team_name:group.rows.length+" Teams";
    marker.setAttribute("aria-label",group.rows.map(r=>r.team_name).join(", "));
    marker.addEventListener("click",()=>showModal("Teamposition",group.rows.map(r=>(r.team_name||"Team")+" · "+(r.last_label||"START")).join("\n"),[{label:"OK"}]));
    markers.append(marker);
  });
  msg.textContent="Letzte Aktualisierung: "+new Date().toLocaleTimeString("de-DE")+(withoutPosition?" · "+withoutPosition+" Team(s) ohne zugeordnete Kartenposition":"");
}

function openPersonalProfile(){
  if(!demoLoggedIn||!currentAuthUser){showPage("account");return;}
  const p=currentProfile||{};
  $("profileFirstName").value=p.first_name||"";
  $("profileLastName").value=p.last_name||"";
  $("profileAlias").value=p.alias||"";
  $("profileBirthDate").value=p.date_of_birth||"";
  $("profileEmail").value=currentAuthUser.email||"";
  $("profileNewPassword").value="";
  $("profileStatus").textContent="";
  showPage("profile-data");
  window.bklOwnDeletion?.refresh();
}
$("personalProfileForm")?.addEventListener("submit",async e=>{
  e.preventDefault();
  if(!currentAuthUser||!window.bklSupabase)return;
  const btn=$("profileSaveBtn"),status=$("profileStatus");
  const first=$("profileFirstName").value.trim(),last=$("profileLastName").value.trim(),alias=$("profileAlias").value.trim();
  if(!first||!last||alias.length<2){status.textContent="Bitte Vorname, Nachname und einen Alias mit mindestens 2 Zeichen eingeben.";return;}
  btn.disabled=true;status.textContent="Speichere Änderungen …";
  try{
    const {data,error}=await window.bklSupabase.from("profiles").update({first_name:first,last_name:last,alias}).eq("id",currentAuthUser.id).select("*").single();
    if(error)throw error;
    currentProfile=data;
    $("accountIdentity").textContent=alias+" · "+(currentAuthUser.email||"");
    status.textContent="Persönliche Daten gespeichert.";
  }catch(err){status.textContent="Speichern fehlgeschlagen: "+err.message;}
  finally{btn.disabled=false;}
});
$("profileEmailForm")?.addEventListener("submit",async e=>{
  e.preventDefault();
  const email=$("profileEmail").value.trim();const status=$("profileEmailStatus");
  if(!email){status.textContent="Bitte eine gültige E-Mail-Adresse eingeben.";return;}
  const {error}=await window.bklSupabase.auth.updateUser({email});
  status.textContent=error?"Änderung fehlgeschlagen: "+error.message:"E-Mail-Änderung angefordert. Bitte bestätige die Nachricht(en) von Supabase.";
});
$("profilePasswordForm")?.addEventListener("submit",async e=>{
  e.preventDefault();
  const password=$("profileNewPassword").value;const status=$("profilePasswordStatus");
  if(password.length<8){status.textContent="Bitte mindestens 8 Zeichen verwenden.";return;}
  const {error}=await window.bklSupabase.auth.updateUser({password});
  status.textContent=error?"Passwortänderung fehlgeschlagen: "+error.message:"Passwort erfolgreich aktualisiert.";
  if(!error)$("profileNewPassword").value="";
});

;(()=>{
// Local audit view candidate. A caller binds the existing Admin workspace and
// server RPC. No raw detail JSON, write action, or guessed missing log entries.
function mountAuditFeed({host,context,fetchRows,eventName=()=>null}){
 const doc=host.ownerDocument, subject=context();
 if(!subject?.userId||!['orga','master'].includes(subject.role))return;
 let request=0;
 const node=(tag,value='')=>{const el=doc.createElement(tag);el.textContent=value;return el;};
 const root=node('section'),title=node('h2','Änderungsprotokoll'),help=node('p','Nach Datum, Kategorie, Aktion oder ausgewähltem BKL filtern. Die Liste ist schreibgeschützt.');
 const scope=node('p',subject.role==='master'?'Hier stehen die bisher aufgezeichneten Renn- und Sicherheitsvorgänge.':'Hier stehen die bisher aufgezeichneten Rennvorgänge.');
 const form=node('form'),status=node('p'),list=node('ol');
 status.setAttribute('role','status');
 const labels={rennen:'Rennbetrieb',sicherheit:'Sicherheit und Administration'};
 root.className='payment-card';
 form.style.display='grid';form.style.gap='.7rem';form.style.marginBlock='.8rem';
 status.className='payment-meta';
 list.style.overflowWrap='anywhere';
 root.append(title,scope,help,form,status,list);host.replaceChildren(root);
 function addField(label,el){const group=node('label',label+' ');group.append(el);form.append(group);return el;}
 function input(label,type){const el=node('input');el.type=type;el.className='text-field';return addField(label,el);}
 const since=input('Ab','date'),until=input('Bis einschließlich','date'),action=input('Aktion','search');
 const eventOnly=input('Nur ausgewählter BKL','checkbox');eventOnly.disabled=!subject.eventId;
 const categories=addField('Kategorie',node('select'));
 for(const [key,value] of [['','Alle'],...Object.entries(labels).filter(([k])=>k!=='sicherheit'||subject.role==='master')]){
  const option=node('option',value);option.value=key;categories.append(option);
 }
 const submit=node('button','Protokoll anzeigen');submit.type='submit';submit.className='btn btn-orange';form.append(submit);
 const still=()=>{const c=context();return root.isConnected&&c?.userId===subject.userId&&c?.role===subject.role&&c?.eventId===subject.eventId;};
 async function load(e){
  e?.preventDefault();if(!still())return;
  const id=++request;
  list.replaceChildren();status.textContent='Protokoll wird geladen …';submit.disabled=true;
  const p={p_since:since.value||null,p_until:null,p_category:categories.value||null,p_action:action.value.trim()||null,p_event:eventOnly.checked?subject.eventId:null,p_limit:100};
  if(until.value){const d=new Date(until.value+'T00:00:00Z');d.setUTCDate(d.getUTCDate()+1);p.p_until=d.toISOString().slice(0,10);}
  try{
   if(since.value&&until.value&&since.value>until.value){
    status.textContent='Das Bis-Datum liegt vor dem Ab-Datum.';return;
   }
   const rows=await fetchRows(p);
   if(id!==request||!still())return;
   if(!Array.isArray(rows))throw new Error('Daten nicht verfügbar');
   for(const row of rows){
    if(!row||!Object.hasOwn(labels,row.category)||subject.role!=='master'&&row.category==='sicherheit')continue;
    const li=node('li'),date=new Date(row.happened_at);
    const time=Number.isFinite(date.getTime())?date.toLocaleString('de-DE',{timeZone:'Europe/Berlin'}):'Zeit unbekannt';
    li.append(node('strong',String(row.action||'Aktion')),node('p',time+' · '+labels[row.category]));
    const title=row.event_id&&eventName(row.event_id);
    if(title)li.append(node('p',title));
    if(subject.role==='master'&&row.actor_id)li.append(node('small','Ausführendes Konto: '+row.actor_id));
    list.append(li);
   }
   status.textContent=list.childElementCount?
     list.childElementCount+' Einträge angezeigt'+(rows.length===100?' (höchstens 100)':'')+'.':
     'Keine Protokolleinträge für diese Auswahl.';
  }catch{
   if(id===request&&still())status.textContent='Protokoll konnte nicht geladen werden. Bitte erneut versuchen.';
  }finally{if(id===request&&still())submit.disabled=false;}
 }
 form.addEventListener('submit',load);
 void load();
 return {hide(){++request;root.remove();}};
}

let mounted=null, subject=null;
function context(){
 if(!demoLoggedIn||!currentAuthUser?.id||!isOrganizerRole()||currentProfile?.account_locked||
    !$("adminPage")?.classList.contains("active-page"))return null;
 return {userId:currentAuthUser.id,role:demoRole,eventId:eventData?._dbId||null};
}
function hide(){
 if(!mounted)return;
 mounted.hide();mounted=null;subject=null;
 $("adminWorkspace")?.classList.add("hidden");
}
function checkContext(){
 if(!subject)return;
 const c=context();
 if(!c||c.userId!==subject.userId||c.role!==subject.role||c.eventId!==subject.eventId)hide();
}
function open(){
 const c=context(),host=$("adminWorkspace");
 if(!c||!host)return;
 hide();subject=c;
 mounted=mountAuditFeed({host,context,
  eventName:id=>[eventData,...(window.BKL_EVENT_CACHE||[])].find(e=>e?._dbId===id)?.name,
  async fetchRows(filters){
   if(!window.bklSupabase)throw new Error("Nicht verbunden");
   const {data,error}=await window.bklSupabase.rpc("bkl_admin_audit_feed",filters);
   if(error)throw error;
   return data;
  }
 });
 host.classList.remove("hidden");
 jumpToPanel(host);
}
window.bklAuditAdmin={open,hide,checkContext};

})();

;(()=>{
const panel=$("teamAdminPanel"),list=$("teamAdminList"),detail=$("teamAdminDetail"),content=$("teamDetailContent");
const labels={forming:"ENTWURF",submitted:"ANMELDUNG EINGEGANGEN",payment_open:"ZAHLUNG OFFEN",payment_confirmed:"ZAHLUNG BESTÄTIGT",participation_confirmed:"TEILNAHME BESTÄTIGT",review_required:"PRÜFUNG ERFORDERLICH",withdrawn:"ZURÜCKGEZOGEN"};
const memberLabels={active:"Aktiv",requested:"Beitrittsanfrage",invited:"Eingeladen"};
let ctx=null,rows=[],seq=0,selected=null;
const pendingNotes=new Map();
const el=(tag,text,cls)=>{const x=document.createElement(tag);if(text!=null)x.textContent=String(text);if(cls)x.className=cls;return x;};
function context(){return demoLoggedIn&&currentAuthUser?.id&&isOrganizerRole()&&!currentProfile?.account_locked&&eventData?._dbId&&$("adminPage")?.classList.contains("active-page")?{user:currentAuthUser.id,event:eventData._dbId,role:demoRole}:null;}
const same=(a,b)=>a&&b&&a.user===b.user&&a.event===b.event&&a.role===b.role;
const current=(token,subject)=>token===seq&&same(ctx,subject)&&same(subject,context());
async function rpc(name,args){if(!window.bklSupabase)throw Error("Nicht verbunden");const {data,error}=await window.bklSupabase.rpc(name,args);if(error)throw error;return data;}
function clear(){seq++;ctx=null;selected=null;rows=[];content?.replaceChildren();list?.replaceChildren();detail?.classList.add("hidden");panel?.classList.add("hidden");}
function check(){if(ctx&&!same(ctx,context()))clear();}
function draw(){
 if(!same(ctx,context())){clear();return;}
 const q=($("teamAdminSearch").value||"").toLowerCase(),f=$("teamAdminFilter").value;
 const displayed=rows.filter(t=>(f==="all"||t.status===f)&&[t.name,...(t.members||[]).flatMap(m=>[m.alias,m.first_name,m.last_name])].some(x=>String(x||"").toLowerCase().includes(q)));
 $("teamCountBadge").textContent=displayed.length+" TEAMS";
 list.replaceChildren();
 for(const t of displayed){
  const button=el("button",null,"team-admin-card");
  const heading=el("div");heading.append(el("strong",t.name||"Team"),el("small",(t.members||[]).filter(m=>m.membership==="active").length+"/4 aktive Teilnehmer"));
  const right=el("div",null,"team-card-right");right.append(el("span",labels[t.status]||"Unbekannter Status","team-status"),el("small","Zahlung: "+(t.paid?"bestätigt":"offen")));
  button.append(heading,right);button.onclick=()=>void openTeam(t);list.append(button);
 }
 if(!displayed.length)list.append(el("p","Keine Teams für diese Auswahl."));
}
async function open(){
 clear();const subject=context();if(!subject)return;
 ctx=subject;const token=++seq;panel.classList.remove("hidden");list.classList.remove("hidden");
 list.textContent="Teams werden geladen …";$("teamCountBadge").textContent="…";
 jumpToPanel(panel);
 try{
  const result=await rpc("bkl_orga_team_roster",{p_event:subject.event});
  if(!current(token,subject))return;
  if(!Array.isArray(result))throw Error("Daten nicht verfügbar");
  rows=result;draw();
 }catch{if(current(token,subject)){list.textContent="Teamübersicht konnte nicht geladen werden. Öffne das Modul erneut.";}}
}
async function openTeam(t){
 if(!same(ctx,context()))return;
 const subject=ctx,token=++seq;selected=t.id;
 list.classList.add("hidden");detail.classList.remove("hidden");content.replaceChildren();
 const h=el("div",null,"team-detail-head");h.append(el("h2",t.name),el("span",labels[t.status]||"Unbekannter Status","team-status"));content.append(h);
 content.append(el("h3","TEILNEHMER","admin-section-title"));
 const members=el("div",null,"member-admin-list");
 for(const m of t.members||[]){
  const row=el("div",null,"member-admin-row"),name=el("div"),status=el("div",null,"member-admin-state");
  name.append(el("strong",m.alias||[m.first_name,m.last_name].filter(Boolean).join(" ")||"Konto"),el("small",[m.first_name,m.last_name].filter(Boolean).join(" ")+(m.captain?" · Kapitän":"")));
  status.append(el("span",memberLabels[m.membership]||"Status unbekannt"),el("small",m.consents?"Grundbestätigungen vorhanden":"Bestätigungen offen"));
  row.append(name,status);members.append(row);
 }
 content.append(members);

 const heading=el("h3","INTERNE ORGA-NOTIZEN","admin-section-title"),results=el("div"),help=el("p","Nur Orga und Master-Admins. Notizen werden gemeinsam gespeichert.","payment-meta"),label=el("label","Neue Notiz"),field=el("textarea"),button=el("button","NOTIZ SPEICHERN","btn btn-outline"),feedback=el("p",null,"payment-meta");
 field.rows=3;field.maxLength=1000;label.className="team-note-label";label.append(field);button.type="button";feedback.setAttribute("role","status");
 content.append(heading,help,results,label,button,feedback);
 const still=()=>current(token,subject)&&selected===t.id;
 if(eventData?.type!=="test"&&t.status==="participation_confirmed"){
  const host=el("div");content.insertBefore(host,heading);
  window.bklReplacement?.mountAdmin(host,t,subject,still,async()=>{
   await open();const updated=rows.find(row=>row.id===t.id);
   if(updated&&same(ctx,subject)&&same(ctx,context()))await openTeam(updated);
  });
 }
 async function notes(){
  results.textContent="Notizen werden geladen …";
  try{
   const r=await rpc("bkl_orga_team_notes",{p_event:subject.event,p_team:t.id,p_action:"list"});
   if(!still())return;
   if(!r?.ok||!Array.isArray(r.notes))throw Error("Antwort fehlt");
   results.replaceChildren();
   if(!r.notes.length){results.append(el("p","Noch keine Notiz."));return;}
   for(const n of r.notes){
    const row=el("div",null,"payment-card");const stamp=new Date(n.created_at);
    row.append(el("p",n.note),el("small",Number.isFinite(stamp.getTime())?stamp.toLocaleString("de-DE",{timeZone:"Europe/Berlin"}):""));results.append(row);
   }
  }catch{if(still())results.textContent="Notizen konnten nicht geladen werden.";}
 }
 button.onclick=async()=>{
  if(!still()||button.disabled)return;
  const note=field.value.trim();if(!note||note.length>1000){feedback.textContent="Bitte eine Notiz eingeben.";return;}
  const key=JSON.stringify([subject.user,subject.event,t.id,note]);
  const request=pendingNotes.get(key)||crypto.randomUUID();pendingNotes.set(key,request);
  button.disabled=true;field.disabled=true;feedback.textContent="Wird gespeichert …";
  try{
   const r=await rpc("bkl_orga_team_notes",{p_event:subject.event,p_team:t.id,p_action:"add",p_request:request,p_note:note});
   if(!r?.ok||r.id!==request)throw Error("Speicherung unklar");
   pendingNotes.delete(key);
   if(!still())return;field.value="";feedback.textContent="Notiz gespeichert.";await notes();
  }catch{if(still())feedback.textContent="Speicherstand unklar. Dieselbe Notiz erneut versuchen, nicht doppelt eingeben.";}
  finally{if(still()){button.disabled=false;field.disabled=false;}}
 };
 await notes();if(still())jumpToPanel(detail);
}
$("teamAdminSearch")?.addEventListener("input",()=>{if(ctx&&!selected)draw();});
$("teamAdminFilter")?.addEventListener("change",()=>{if(ctx&&!selected)draw();});
$("teamDetailBack")?.addEventListener("click",()=>{if(!same(ctx,context()))return;seq++;selected=null;detail.classList.add("hidden");content.replaceChildren();list.classList.remove("hidden");draw();});
window.bklOrgaTeams={open,hide:clear,check};

})();

// Append to existing app.js. Hook bklRenderLegalAdmin success as described.
let bklConsentApprovalGeneration=0;
async function bklRenderConsentApproval(){
 const generation=++bklConsentApprovalGeneration;
 const host=$("bklConsentApproval");if(!host)return;
 const uid=currentAuthUser?.id,ev=eventData?._dbId;
 const live=()=>generation===bklConsentApprovalGeneration&&host.isConnected&&$("bklConsentApproval")===host&&demoRole==="master"&&currentAuthUser?.id===uid
   &&eventData?._dbId===ev&&!$("adminWorkspace")?.classList.contains("hidden")&&$("adminPage")?.classList.contains("active-page");
 const add=(parent,tag,text)=>{const x=document.createElement(tag);if(text!=null)x.textContent=text;parent.appendChild(x);return x;};
 host.replaceChildren();host.className="payment-card";
 add(host,"h3","Teilnahmeerklärungen");
 if(!uid||!ev||eventData?.type==="test"){add(host,"p","Wähle zuerst einen regulären BKL. Private Probeläufe brauchen diese PDFs nicht.");return;}
 add(host,"p","Lade zuerst Teilnahmebedingungen und Datenschutz hoch. Die beiden Erklärungstexte sind aus den verbindlichen, genehmigten Unterlagen zu übernehmen. Eine neue PDF-Fassung erfordert erneute Freigabe.");
 const state=add(host,"p","Prüfe aktuelle Fassungen …");
 const read=async()=>{const {data,error}=await window.bklSupabase.rpc("bkl_master_consent_declarations",{p_event:ev});if(error)throw error;return data;};
 let data;try{data=await read();}catch(e){if(live())state.textContent="Erklärungen können nicht geladen werden: "+e.message;return;}
 if(!live()||!data||data.event_id!==ev)return;
 state.textContent=data.event_name+" · "+(data.revision?"Erklärungsfassung "+data.revision+" freigegeben":"Noch nicht freigegeben");
 const docs=data.documents;
 if(!docs?.terms||!docs?.privacy){add(host,"p","Zuerst beide erforderlichen PDFs hinterlegen.");return;}
 for(const [key,title] of [["terms","Teilnahmebedingungen"],["privacy","Datenschutz"]]){
  const d=docs[key];const line=add(host,"p",title+" · Fassung "+d.version+" ");
  if(!new RegExp("^"+key+"/[a-zA-Z0-9/_-]+[.]pdf$").test(d.path))return;
  const a=add(line,"a","PDF ansehen");a.href=bklLegalUrl({storage_path:d.path});a.target="_blank";a.rel="noopener noreferrer";
 }
 if(!data.editable){add(host,"p","Während des laufenden BKL nicht bearbeitbar.");return;}
 function area(label,value){
  const wrapper=add(host,"label",label);wrapper.style.display="block";wrapper.style.marginBlock=".7rem";const input=add(wrapper,"textarea");input.className="text-field";input.rows=4;input.maxLength=12000;input.value=value||"";return input;
 }
 const risks=area("Gesundheit, Freiwilligkeit und Eigenverantwortung",data.risks);
 const alcohol=area("Mindestalter und verantwortungsvoller Umgang mit Alkohol",data.alcohol);
 const confirm=add(host,"label");confirm.style.display="block";confirm.style.marginBlock=".7rem";const check=add(confirm,"input");check.type="checkbox";
 add(confirm,"span"," Ich habe die Texte und beide PDF-Fassungen geprüft und gebe sie für diesen BKL frei.");
 const save=add(host,"button","ERKLÄRUNGEN FREIGEBEN");save.type="button";save.className="btn btn-orange";
 const sync=()=>{save.disabled=!risks.value.trim()||!alcohol.value.trim()||!check.checked;};
 risks.oninput=alcohol.oninput=()=>{check.checked=false;sync();};check.onchange=sync;sync();
 save.onclick=async()=>{
  if(!live()||save.disabled)return;
  save.disabled=true;state.textContent="Freigabe wird gespeichert …";
  try{
   const {data:result,error}=await window.bklSupabase.rpc("bkl_master_consent_declarations",{p_event:ev,p_expected:docs,p_risks:risks.value,p_alcohol:alcohol.value});
   if(!live())return;if(error)throw error;if(!result?.revision||result.event_id!==ev)throw Error("Freigabe nicht bestätigt");
   await bklRenderConsentApproval();
  }catch(e){if(live()){state.textContent="Freigabe nicht bestätigt: "+e.message;check.checked=false;sync();}}
 };
}


;(()=>{
// Local UI candidate. Requires the coordinated regular-registration API.
// No fallback may manufacture a statement or submit through the old flags-only RPC.
function mountConsentView({root, context, loadDocuments, saveDocuments, resolvePdf, onSaved}) {
 const title=root.querySelector('[data-consent-event]');
 const status=root.querySelector('[data-consent-status]');
 const form=root.querySelector('form');
 const submit=form.querySelector('button[type="submit"]');
 const retry=root.querySelector('[data-consent-retry]');
 const fields=['terms','rules','privacy','risks','alcohol','accuracy'];
 const controls=Object.fromEntries([...fields,'photo'].map(key=>[key,form.elements.namedItem(key)]));
 const documents=fields.slice(0,-1);
 const sources=Object.fromEntries(documents.map(key=>[key,root.querySelector('[data-consent-source="'+key+'"]')]));
 let revision=null, proof={}, owner=null, generation=0, busy=false;
 const same=(a,b)=>a&&b&&a.userId===b.userId&&a.eventId===b.eventId;
 const current=(token,subject)=>token===generation&&same(subject,context());
 function buttons(){
  submit.disabled=busy||!revision||!same(owner,context())||documents.some(k=>!proof[k])||fields.some(k=>!controls[k].checked);
  retry.disabled=busy;
 }
 function reset(){
  for(const control of Object.values(controls))control.checked=false;
  for(const source of Object.values(sources))source.replaceChildren();
  title.textContent='Teilnehmeranmeldung';
  owner=null;revision=null;proof={};
 }
 function node(tag,text){const el=root.ownerDocument.createElement(tag);el.textContent=text;return el;}
 function pdf(key,document){
  if(typeof document?.path!=='string'||!document.path.startsWith(key+'/')||
     !/^[a-zA-Z0-9/_-]+\.pdf$/.test(document.path)||!Number.isInteger(document.version)||document.version<1)return null;
  let url;
  try{const u=new URL(resolvePdf(document.path));if(u.protocol!=='https:')return null;url=u.href;}catch{return null;}
  return [JSON.stringify([document.path,document.version]),()=>{const a=node('a','PDF öffnen · Fassung '+document.version);a.href=url;a.target='_blank';a.rel='noopener noreferrer';return a;}];
 }
 function inline(key,document){
  const entries=key==='rules'?document?.entries:typeof document?.text==='string'?[document.text]:null;
  if(!['number','string'].includes(typeof document?.version)||!String(document.version).trim()||
     !Array.isArray(entries)||!entries.length||entries.some(t=>typeof t!=='string'||!t.trim()))return null;
  return [JSON.stringify([String(document.version),entries]),()=>{
   const details=node('details','');
   details.append(node('summary','Fassung '+document.version+' lesen'));
   if(key==='rules'){
    const ol=node('ol','');for(const entry of entries)ol.append(node('li',entry));details.append(ol);
   }else{details.append(node('p',entries[0]));}
   return details;
  }];
 }
 function apply(subject,data){
  if(data?.event_id!==subject.eventId||typeof data.event_name!=='string'||!data.event_name.trim())return false;
  title.textContent=data.event_name;
  const next={};
  for(const key of documents){
   const part=['terms','privacy'].includes(key)?pdf(key,data[key]):inline(key,data[key]);
   if(!part||proof[key]!==part[0])controls[key].checked=false;
   next[key]=part?.[0]??null;
   sources[key].replaceChildren(part?part[1]():node('span','Noch nicht hinterlegt'));
  }
  proof=next;revision=data;
  return true;
 }
 async function refresh(reason=''){
  const subject=context(); const token=++generation;
  if(!same(subject,owner))reset();
  if(!subject?.userId||!subject?.eventId){busy=false;status.textContent='Keine Veranstaltung zur Anmeldung verfügbar.';buttons();return;}
  owner={...subject};busy=true;revision=null;buttons();
  status.textContent='Teilnahmeunterlagen werden geladen …';
  try{
   const data=await loadDocuments(subject.eventId);
   if(!current(token,subject))return;
   if(!apply(subject,data))throw new Error('Nicht für diese Veranstaltung verfügbar');
   status.textContent=reason||(documents.some(key=>!proof[key])?'Die Teilnahmeunterlagen sind noch nicht vollständig.':'Bitte prüfe die Unterlagen und bestätige die Pflichtangaben.');
  }catch{
   if(!current(token,subject))return;
   status.textContent='Teilnahmeunterlagen konnten nicht geladen werden. Bitte versuche es erneut.';
  }finally{if(current(token,subject)){busy=false;buttons();}}
 }
 async function submitForm(event){
  event.preventDefault();
  buttons();if(submit.disabled)return;
  const token=generation,subject=owner,snapshot=revision;
  busy=true;buttons();status.textContent='Bestätigungen werden gespeichert …';
  const accepted=Object.fromEntries([...fields,'photo'].map(k=>[k,controls[k].checked]));
  try{
   await saveDocuments({eventId:subject.eventId,snapshot,accepted});
   if(!current(token,subject))return;
   status.textContent='Deine persönlichen Bestätigungen wurden gespeichert.';
   // Do not repeatedly submit this snapshot after a successful save.
   revision=null;
   onSaved?.();
  }catch(error){
   if(!current(token,subject))return;
   if(error?.code==='PT409'){await refresh('Teilnahmeunterlagen wurden geändert. Bitte bestätige die neue Fassung.');return;}
   status.textContent='Nicht gespeichert. Bitte versuche es erneut.';
  }finally{if(current(token,subject)){busy=false;buttons();}}
 }
 function invalidate(){
  ++generation;busy=false;reset();buttons();status.textContent='';
 }
 retry.addEventListener('click',()=>void refresh());
 form.addEventListener('change',buttons);
 form.addEventListener('submit',submitForm);
 buttons();
 return {refresh,invalidate};
}

(() => {
 const root=$("regularConsent");
 if(!root)return;
 let renewal=null;
 const photo=root.querySelector('[name="photo"]');
 function photoUI(active){
  const label=photo?.closest('label');
  const heading=label?.previousElementSibling;
  if(label)label.style.display=active?'none':'';
  const note=root.querySelector('.photo-note');
  if(note)note.style.display=active?'none':'';
  if(heading)heading.style.display=active?'none':'';
  if(photo){photo.disabled=active;if(active)photo.checked=false;}
 }
 function context(){
  if(!$("participantRegistrationPage").classList.contains("active-page")||
     !demoLoggedIn||!currentAuthUser?.id||isOrganizerRole()||
     currentProfile?.account_locked)return null;
  if(renewal)return renewal.userId===currentAuthUser.id?renewal:null;
  if(!publicParticipantAgeEligible())return null;
  const event=publicEvent();
  return event?._dbId?{userId:currentAuthUser.id,eventId:event._dbId}:null;
 }
 function api(){if(!window.bklSupabase)throw new Error("Unterlagen nicht verfügbar.");return window.bklSupabase;}
 async function canRenew(eventId){
  const {data,error}=await api().rpc("bkl_my_registration_status",{p_event_id:eventId});
  if(error)throw error;
  return data?.access==="ok"&&data.renewal_allowed===true;
 }
 const view=mountConsentView({root,context,
  loadDocuments:async eventId=>{
   if(renewal&&!(await canRenew(eventId)))throw new Error("Erneute Bestätigung nicht mehr verfügbar.");
   const {data,error}=await api().rpc("bkl_participant_documents",{p_event_id:eventId});
   if(error)throw error;
   return data;
  },
  saveDocuments:async ({eventId,snapshot,accepted})=>{
   const {data,error}=await api().rpc("bkl_participant_register_versioned",{
    p_event_id:eventId,p_documents:snapshot,p_terms:accepted.terms,p_rules:accepted.rules,
    p_privacy:accepted.privacy,p_risks:accepted.risks,p_alcohol:accepted.alcohol,
    p_accuracy:accepted.accuracy,p_photo:accepted.photo
   });
   if(error)throw error;
   if(data?.ok!==true)throw new Error("Bestätigung konnte nicht gespeichert werden.");
  },
  resolvePdf:path=>bklLegalUrl({storage_path:path}),
  onSaved:()=>{
   void window.bklMyRegistration?.refreshTile();
   showModal("Anmeldung gespeichert","Deine persönlichen Bestätigungen wurden gespeichert. Deinen Teilnahmestatus findest du unter „Meine Anmeldung“.",[
    {label:"ZU MEINEM TEAM",action:()=>{modal.close();showPage("team");void refreshRealTeam();}},
    {label:"OK"}
   ]);
  }
 });
 let ownerKey=null;
 function refresh(force=false){
  if(!$("participantRegistrationPage").classList.contains("active-page"))return;
  const subject=context(), next=subject?JSON.stringify([subject.userId,subject.eventId]):"unavailable";
  if(force||next!==ownerKey){ownerKey=next;void view.refresh();}
 }
 async function openRenewal(eventId,userId,isCurrent){
  const live=()=>isCurrent()&&demoLoggedIn&&currentAuthUser?.id===userId&&!isOrganizerRole()&&!currentProfile?.account_locked;
  if(!live()||!eventId)return;
  try{
   if(!(await canRenew(eventId))){if(live())void window.bklMyRegistration?.open(true);return;}
   if(!live())return;
   view.invalidate();
   renewal={eventId,userId};
   photoUI(true);
   showPage("participant-registration");
   fillParticipantProfile();
   refresh(true);
  }catch{
   if(live())showModal("Status nicht abrufbar","Versuch es mit „Status aktualisieren“ erneut.",[{label:"OK"}]);
  }
 }
 window.bklRegularConsent={refresh,openRenewal,invalidate:()=>{
  ownerKey=null;renewal=null;photoUI(false);view.invalidate();
 }};
})();

})();

;(() => {
 let generation=0;let current=null;let pending=false;
 const panel=()=>$("eventMailStatusPanel");
 const live=()=>{
  const selected=eventFormTarget?._dbId;
  return selected&&selected===eventData?._dbId&&demoLoggedIn&&currentAuthUser?.id&&isOrganizerRole()&&!currentProfile?.account_locked&&
   eventData?.type==="regular"&&eventData?.historicalEntry!==true&&["published","registration-open","registration-closed","running"].includes(eventData?.status)&&
   $("adminPage")?.classList.contains("active-page")&&!$("eventAdminPanel")?.classList.contains("hidden")
   ?{event:selected,actor:currentAuthUser.id,role:demoRole}:null;
 };
 const same=(saved,seq)=>{const a=live();return !!a&&seq===generation&&a.event===saved.event&&a.actor===saved.actor&&a.role===saved.role;};
 const call=async(name,args)=>{
  const {data,error}=await window.bklSupabase.rpc(name,args);
  if(error)throw error;
  if(!data||typeof data!=="object"||data.event_id!==args.p_event)throw Error("Versandstatus nicht bestätigt");
  return data;
 };
 function render(data,scope){
  if(!data.available){panel()?.classList.add("hidden");return;}
  const enabled=data.system_enabled===true&&data.capture_active===true&&data.dispatch_active===true;
  $("eventMailState").textContent=enabled&&data.scheduler_ready===true?"Automatische Änderungsmails aktiv.":data.system_enabled===true?(data.scheduler_ready===true?"Für diesen BKL noch nicht freigeschaltet.":"Automatischer Versanddienst nicht verfügbar."):"Automatischer Versand noch nicht freigegeben.";
  const count=v=>Number.isSafeInteger(Number(v))&&Number(v)>=0?String(Number(v)):"–";
  $("eventMailCounts").textContent=count(data.revisions)+" Änderungen · "+count(data.pending)+" ausstehend · "+count(data.sent)+" Versandannahmen · "+count(data.held)+" zu klären";
  const btn=$("eventMailToggle");
  btn.classList.toggle("hidden",scope.role!=="master"||data.system_enabled!==true||(!enabled&&data.scheduler_ready!==true));
  btn.disabled=pending;
  btn.textContent=enabled?"ÄNDERUNGSMAILS STOPPEN":"ÄNDERUNGSMAILS FREISCHALTEN";
  current={scope,data,enabled};
 }
 async function refresh(){
  const seq=++generation,scope=live();
  current=null;
  panel()?.classList.toggle("hidden",!scope);
  if(!scope)return;
  $("eventMailState").textContent="Versandstatus wird geladen …";
  $("eventMailCounts").textContent="";
  $("eventMailToggle").classList.add("hidden");
  try{
   const data=await call("bkl_event_change_mail_status",{p_event:scope.event});
   if(same(scope,seq))render(data,scope);
  }catch(e){if(same(scope,seq))$("eventMailState").textContent="Versandstatus konnte nicht geprüft werden.";}
 }
 $("eventMailToggle")?.addEventListener("click",()=>{
  const snapshot=current,seq=generation;
  if(pending||!snapshot||snapshot.scope.role!=="master"||!same(snapshot.scope,seq))return;
  const enable=!snapshot.enabled;
  const name=eventData?.name||"dieser BKL";
  showModal(enable?"Änderungsmails freischalten?":"Änderungsmails stoppen?",enable?
    `Wesentliche Änderungen an „${name}“ (Datum, Startzeit, Ort oder Regeln/Strafen) werden danach automatisch per E-Mail an berechtigte BKL-Konten einschließlich Zuschauer gemeldet. Keine rückwirkenden E-Mails.`:
    "Neue Änderungsmails für diesen BKL werden nicht mehr eingeplant. Noch nicht versandte Aufträge bleiben zurückgehalten.",
    [{label:"ABBRECHEN"},{label:enable?"FREISCHALTEN":"STOPPEN",action:async()=>{
     modal.close();if(pending||!same(snapshot.scope,seq))return;
     pending=true;$("eventMailToggle").disabled=true;
     try{
      const data=await call("bkl_event_change_mail_release",{p_event:snapshot.scope.event,p_enable:enable});
      if(!same(snapshot.scope,seq))return;
      if(enable&&(data.dispatch_active!==true||data.capture_active!==true))throw Error("Freigabe nicht bestätigt");
      if(!enable&&(data.dispatch_active===true||data.capture_active===true))throw Error("Stopp nicht bestätigt");
      render(data,snapshot.scope);
     }catch(e){if(same(snapshot.scope,seq))$("eventMailState").textContent="Änderung nicht bestätigt. Bitte Status erneut prüfen.";}
     finally{pending=false;if(same(snapshot.scope,seq))await refresh();}
    }}]);
 });
 window.bklEventChangeMail={refresh};
})();

// Append to latest app JS as one IIFE, wire calls described in the integration notes.
;(()=>{
const node=(tag,value,cls)=>{const x=document.createElement(tag);if(value!=null)x.textContent=String(value);if(cls)x.className=cls;return x;};
const call=async(name,args={})=>{if(!window.bklSupabase)throw Error("Nicht verbunden");const {data,error}=await window.bklSupabase.rpc(name,args);if(error)throw error;return data;};
const mailLabels={queued:"Ersatz-E-Mail vorgemerkt (noch nicht versandt).",sent:"Ersatz-E-Mail vom Maildienst angenommen.",error:"Ersatz-E-Mail noch nicht erfolgreich versandt; Versandstand prüfen.",unknown:"Versandstand der Ersatz-E-Mail unklar."};
const statuses={pending:"Bestätigung ausstehend",accepted:"Zugestimmt",completed:"Abgeschlossen",expired:"Abgelaufen / Unterlagen geändert"};
function mountAdmin(host,t,subject,still,reload){
 if(!host||!still()||eventData?.type==="test"||t.status!=="participation_confirmed")return;
 const section=node("section",null,"payment-card"), info=node("p","Teilnehmerwechsel: Ersatzkonto bestätigt persönlich die aktuellen Unterlagen. Startgeld und bereits bestätigter Teamstatus bleiben bestehen.","payment-meta"), title=node("h3","TEILNEHMERWECHSEL","admin-section-title"), state=node("p",null,"payment-meta");
 state.setAttribute("role","status");
 const options=(t.members||[]).filter(m=>m.membership==="active"&&!m.captain);
 const select=node("select");for(const m of options){const o=node("option",m.alias||[m.first_name,m.last_name].filter(Boolean).join(" ")||"Teilnehmer");o.value=m.id;select.append(o);}
 const email=node("input");email.type="email";email.placeholder="E-Mail des Ersatzkontos";email.autocomplete="off";
 const reason=node("input");reason.type="text";reason.maxLength=300;reason.placeholder="Grund des Wechsels";
 const create=node("button","ERSATZ ANFRAGEN","btn btn-outline"), list=node("div");create.type="button";create.disabled=!options.length;
 const refresh=node("button","ANFRAGEN AKTUALISIEREN","btn btn-outline");refresh.type="button";
 section.append(title,info);
 if(options.length)section.append(node("label","Zu ersetzendes Mitglied"),select,node("label","Registriertes Ersatzkonto"),email,node("label","Grund"),reason,create);
 else section.append(node("p","Kein austauschbares Mitglied vorhanden. Kapitänswechsel ist ausgeschlossen."));
 section.append(refresh,state,list);host.append(section);
 const active=()=>still()&&section.isConnected;
 async function invoke(p_action,extra={}){return call("bkl_orga_replacement",{p_event:subject.event,p_team:t.id,p_action,...extra});}
 async function draw(){
  if(!active())return;list.textContent="Anfragen werden geladen …";
  try{
   const rows=await invoke("list");if(!active())return;if(!Array.isArray(rows))throw Error("Ungültige Antwort");
   list.replaceChildren();if(!rows.length)list.append(node("p","Keine Ersatzanfrage."));
   for(const r of rows){
    const row=node("div",null,"payment-card");row.append(node("p",r.incoming_name||"Ersatzkonto"),node("small",statuses[r.status]||"Unbekannter Status"));
    if(r.status==="completed")row.append(node("p",mailLabels[r.mail_status]||mailLabels.unknown,"payment-meta"));
    if(r.status==="accepted"){
     const b=node("button","WECHSEL VERBINDLICH SPEICHERN","btn btn-orange");b.type="button";
     b.onclick=()=>showModal("Teilnehmer ersetzen", "Das Ersatzkonto hat zugestimmt. Der Wechsel wird verbindlich gespeichert; bestehendes Startgeld bleibt erhalten.",[{label:"ABBRECHEN"},{label:"WECHSEL SPEICHERN",action:async()=>{
      if(!active()||b.disabled)return;modal.close();b.disabled=true;state.textContent="Wird gespeichert …";
      try{const x=await invoke("complete",{p_offer:r.id});if(!x?.ok)throw Error("Wechsel nicht bestätigt");if(active()){state.textContent="Teilnehmerwechsel gespeichert. "+(mailLabels[x.mail_status]||mailLabels.unknown);await reload();}}
      catch(e){if(active())state.textContent=e.message||"Wechsel nicht bestätigt – Anfrage aktualisieren.";}
      finally{if(active())b.disabled=false;}
     }}]);
     row.append(b);
    }list.append(row);
   }
  }catch{if(active())list.textContent="Anfragen nicht verfügbar.";}
 }
 refresh.onclick=()=>void draw();
 create.onclick=async()=>{if(!active()||create.disabled||!email.checkValidity()||!email.value.trim()||!reason.value.trim()){state.textContent="Registrierte E-Mail und Grund angeben.";return;}create.disabled=true;state.textContent="Anfrage wird gespeichert …";
 try{const r=await invoke("create",{p_outgoing:select.value,p_email:email.value.trim(),p_reason:reason.value.trim()});if(!r?.ok)throw Error("Anfrage nicht bestätigt");
 if(active()){email.value="";reason.value="";state.textContent="Ersatzanfrage gespeichert. Das Konto findet sie unter Konto.";await draw();}}
 catch(e){if(active())state.textContent=e.message||"Anfrage konnte nicht gespeichert werden.";}finally{if(active())create.disabled=false;}
 };
 void draw();
}
let serial=0, renderedKey=null, renderedOwner=null;
function accountHost(){let h=$("bklReplacementAccount");if(!h){const anchor=$("bklAccountInvitations");if(!anchor)return null;h=node("section",null,"payment-card");h.id="bklReplacementAccount";anchor.after(h);}return h;}
async function refreshAccount(){
 const token=++serial,host=accountHost(),viewer=currentAuthUser?.id,ev=publicEvent()?._dbId;
 if(!host)return;const owner=JSON.stringify([viewer,ev]);
 if(renderedOwner!==owner||!viewer||!demoLoggedIn||isOrganizerRole()||currentProfile?.account_locked){host.hidden=true;host.replaceChildren();renderedKey=null;renderedOwner=owner;}
 if(!viewer||!demoLoggedIn||isOrganizerRole()||currentProfile?.account_locked)return;
 const still=()=>token===serial&&host.isConnected&&currentAuthUser?.id===viewer&&demoLoggedIn&&!isOrganizerRole()&&!currentProfile?.account_locked&&publicEvent()?._dbId===ev;
 let offer,notices;
 try{[offer,notices]=await Promise.all([ev?call("bkl_my_replacement_offer",{p_event_id:ev}):null,call("bkl_my_replacement_notices")]);}catch{return;}
 if(!still())return;
 const key=JSON.stringify([owner,offer,notices]);   const hasReplacement=!!offer&&offer.event_id===ev&&offer.status==="pending";
 if(hasReplacement){
  const dot=$("bklInviteDot");if(dot)dot.hidden=false;
  $("bklBottomAccount")?.setAttribute("aria-label","Konto, offene Ersatzanfrage");
  if(key!==renderedKey&&$("bklInviteAnnouncement"))$("bklInviteAnnouncement").textContent="Du hast eine Ersatzanfrage. Du findest sie unter Konto.";
 }
 if(key===renderedKey)return; renderedKey=key;host.hidden=true;host.replaceChildren();
 if(Array.isArray(notices)&&notices.length){host.append(node("h3","MITTEILUNGEN","admin-section-title"));for(const n of notices){host.append(node("strong",n.title),node("p",n.message));}host.hidden=false;}
 if(!offer||offer.event_id!==ev||!offer.documents)return;
 host.hidden=false;host.append(node("h3","ERSATZTEILNAHME","admin-section-title"),node("p","Team: "+offer.team_name));
 if(offer.status==="accepted"){host.append(node("p","Zugestimmt. Die Orga muss den Wechsel verbindlich abschließen."));return;}
 const d=offer.documents,form=node("div"),checkRows=[],status=node("p",null,"payment-meta");status.setAttribute("role","status");
 function check(label,key){const row=node("label"),c=node("input");c.type="checkbox";row.className="checkbox-row";row.append(c,node("span",label));form.append(row);checkRows.push([key,c]);}
 function pdf(key,label){const x=d[key];if(!x||!x.path)return false;const a=node("a",label+" (Fassung "+x.version+")");a.href=bklLegalUrl({storage_path:x.path});a.target="_blank";a.rel="noopener noreferrer";form.append(a);return true;}
 if(!pdf("terms","Teilnahmebedingungen öffnen")||!pdf("privacy","Datenschutz öffnen")||!Array.isArray(d.rules?.entries)||!d.risks?.text||!d.alcohol?.text){host.append(node("p","Teilnahmeunterlagen fehlen."));return;}
 check("Ich akzeptiere die Teilnahmebedingungen.","terms");check("Ich habe den Datenschutz gelesen und bestätige ihn.","privacy");
 form.append(node("h4","Regelwerk"));for(const r of d.rules.entries)form.append(node("p",r));check("Ich bestätige das Regelwerk.","rules");
 form.append(node("p",d.risks.text));check("Ich bestätige diesen Hinweis.","risks");
 form.append(node("p",d.alcohol.text));check("Ich bestätige die Hinweise zu Alkohol und Alter.","alcohol");
 check("Meine Angaben sind richtig.","accuracy");check("Ich willige freiwillig in Foto-/Videoaufnahmen ein (Gruppenaufnahmen können ausgenommen sein).","photo");
 const button=node("button","ERSATZTEILNAHME BESTÄTIGEN","btn btn-orange");button.type="button";form.append(button,status);host.append(form);
 const liveForm=()=>renderedOwner===owner&&renderedKey===key&&host.isConnected&&form.isConnected&&currentAuthUser?.id===viewer&&demoLoggedIn&&!isOrganizerRole()&&!currentProfile?.account_locked&&publicEvent()?._dbId===ev;
 button.onclick=async()=>{if(!liveForm()||button.disabled)return;const checked=Object.fromEntries(checkRows.map(([k,c])=>["p_"+k,c.checked]));if(["terms","privacy","rules","risks","alcohol","accuracy"].some(k=>!checked["p_"+k])){status.textContent="Bitte alle Pflichtangaben bestätigen.";return;}
 button.disabled=true;try{const ok=await call("bkl_accept_replacement_offer",{p_event:ev,p_offer:offer.id,p_documents:d,...checked});if(ok!==true)throw Error("Bestätigung nicht mehr gültig. Bitte neu laden.");if(liveForm())await refreshAccount();}catch(e){if(liveForm()){status.textContent=e.message;button.disabled=false;}}};
}
window.bklReplacement={mountAdmin,refreshAccount};
})();



/** Captain controls only appear on the exact server-authorized own-team view.
 * The server rechecks actor, revision, event, team, membership and phase. */
function mountBklCaptainControls(host,{team,event,scope,returnToTest=false}){
 const actor=currentAuthUser?.id;
 if(!host||!actor||!event?._dbId||team?.captain_id!==actor||team.status!=="forming"||team.membership_status!=="active"||!team.captain_control_revision)return;
 const targets=(team.members||[]).filter(m=>m.control_id&&m.control_revision&&["active","requested"].includes(m.status));
 if(!targets.length)return;
 const section=document.createElement("section");section.className="bkl-own-team-exit";
 const title=document.createElement("h3");title.textContent="Teamverwaltung";section.append(title);
 for(const member of targets){
  const button=document.createElement("button"),transfer=member.status==="active";
  button.type="button";button.className="btn btn-outline full-btn";
  button.textContent=(member.alias||"Mitglied")+": "+(transfer?"Kapitänsamt übertragen":"Beitrittsanfrage ablehnen");
  button.onclick=()=>{
   if(!section.isConnected||!scope()||currentAuthUser?.id!==actor)return;
   const alias=member.alias||"Mitglied";
   const reopen=()=>{modal.close();if(returnToTest)void openBklRehearsalTeams(event._dbId);};
   showModal(transfer?"Kapitänsamt übertragen?":"Beitrittsanfrage ablehnen?",
    transfer?"„"+alias+"“ übernimmt das Kapitänsamt. Du bleibst Mitglied und kannst das Team danach vor der Einreichung verlassen.":"Die Anfrage von „"+alias+"“ wird abgelehnt. Die Person kann danach einem anderen Team beitreten oder erneut eine Anfrage stellen.",
    [{label:transfer?"AMT ÜBERTRAGEN":"ANFRAGE ABLEHNEN",action:async()=>{
     const actions=$("modalActions"),submit=actions.querySelector("button");
     if(!submit||submit.disabled||!modal.open||!scope()||currentAuthUser?.id!==actor)return;
     submit.disabled=true;submit.textContent="WIRD GESPEICHERT …";
     const live=()=>modal.open&&actions.contains(submit)&&scope()&&currentAuthUser?.id===actor;
     try{
      const {data,error}=await window.bklSupabase.rpc("bkl_team_captain_control",{
       p_event_id:event._dbId,p_team_id:team.id,p_action:transfer?"transfer_captain":"reject_request",
       p_member_id:member.control_id,p_member_revision:member.control_revision,p_team_revision:team.captain_control_revision});
      if(error||data?.ok!==true)throw error||Error("Aktion nicht bestätigt.");
      if(!live())return;
      if(returnToTest){reopen();void refreshRehearsalTeamNotices();}
      else{showModal(transfer?"Kapitänsamt übertragen":"Anfrage abgelehnt",data.message||"Änderung gespeichert.",[{label:"OK"}]);await refreshRealTeam();}
     }catch(e){if(live())showModal("Änderung nicht bestätigt",e?.message||"Bitte lade die Teamübersicht erneut.",[{label:"NEU LADEN",action:()=>{reopen();if(!returnToTest)void refreshRealTeam();}}]);}
    }},{label:"ABBRECHEN",action:reopen}]);
  };
  section.append(button);
 }
 host.append(section);
}
/** Obtain a fresh own-team roster before submission. The server still enforces
 * the existing two-to-four active-member requirement and full confirmations. */
async function bklSubmitWithTeamSize({team,event,scope,read,perform,returnToTest=false}){
 const actor=currentAuthUser?.id;
 if(!actor||!scope())return false;
 const snapshot=await read();
 if(!scope()||currentAuthUser?.id!==actor)return false;
 const own=snapshot?.team;
 if(!own||own.id!==team.id||own.captain_id!==actor||own.status!=="forming"||own.membership_status!=="active"||!Array.isArray(own.members)||!own.members.some(m=>m.self&&m.status==="active"))
  throw Error("Aktuelle Teamübersicht nicht verfügbar oder geändert. Bitte neu laden.");
 const activeCount=own.members.filter(m=>m.status==="active").length;
 if(activeCount!==2&&activeCount!==3){await perform();return true;}
 const back=()=>{modal.close();if(returnToTest)void openBklRehearsalTeams(event._dbId);};
 showModal("Hinweis zur Teamgröße","Ihr seid "+activeCount+" aktive Teilnehmer. Beim Bierkistenlauf verteilt sich die Belastung durch die Kiste und die Strecke auf weniger Personen. Bitte schätzt die Belastung realistisch ein. Ihr könnt euer Team trotzdem zur Prüfung einreichen.",[
  {label:"HINWEIS VERSTANDEN · EINREICHEN",action:async()=>{
   const actions=$("modalActions"),submit=actions.querySelector("button");
   if(!submit||submit.disabled||!modal.open||!scope()||currentAuthUser?.id!==actor)return;
   submit.disabled=true;submit.textContent="WIRD EINGEREICHT …";
   const live=()=>modal.open&&actions.contains(submit)&&scope()&&currentAuthUser?.id===actor;
   try{
    // Do not accept a stale confirmation if roster size/team has changed.
    const latest=(await read())?.team;
    if(!live())return;
    if(!latest||latest.id!==team.id||latest.captain_id!==actor||latest.status!=="forming"||latest.membership_status!=="active"||!Array.isArray(latest.members)||latest.members.filter(m=>m.status==="active").length!==activeCount)
     throw Error("Teamgröße oder Status hat sich geändert. Bitte lade das Team erneut und bestätige den aktuellen Stand.");
    await perform();
    if(returnToTest&&live())back();
   }catch(e){if(live())showModal("Einreichen nicht möglich",e?.message||"Bitte prüfe dein Team.",[{label:"ZURÜCK",action:back}]);}
  }},
  {label:"ABBRECHEN",action:back}
 ]);
 return false;
}


// Personal profile photo: private to this account, no external image URLs or browser storage.
;(()=>{
  const transition=$("bklProfilePhotoTransition"),transitionInfo=$("bklProfilePhotoTransitionInfo");
  const input=$("bklProfilePhotoInput"),save=$("bklProfilePhotoSave"),cancel=$("bklProfilePhotoCancel"),remove=$("bklProfilePhotoRemove"),status=$("bklProfilePhotoStatus"),choose=$("bklProfilePhotoChoose");
  if(!input||!save||!cancel||!remove||!status||!choose)return;
  let owner=null,epoch=0,saved=null,savedVisible=false,draft=null,ready=false,busy=false;
  const valid=value=>typeof value==="string"&&value.length<=196608&&value.length%4===0&&value.startsWith("/9j/")&&/^[A-Za-z0-9+/]+={0,2}$/.test(value);
  function paint(id,value){
    const host=$(id);if(!host)return;
    const img=host.querySelector("img"),icon=host.querySelector("span");
    if(valid(value)){img.src="data:image/jpeg;base64,"+value;img.hidden=false;icon.hidden=true;}
    else{img.hidden=true;img.removeAttribute("src");icon.hidden=false;}
  }
  function draw(){
    paint("bklAccountAvatar",saved);paint("bklProfileAvatar",draft||saved);
    choose.disabled=busy||!owner||!ready;input.disabled=choose.disabled;
    save.disabled=busy||!draft||!owner;cancel.disabled=busy||!draft;
    remove.disabled=busy||!saved||!owner||!ready;
    save.hidden=!draft;cancel.hidden=!draft;remove.hidden=!saved;
    const oldPhoto=!!saved&&!savedVisible&&!draft;
    if(transition&&transitionInfo){transition.hidden=!oldPhoto;transitionInfo.hidden=!oldPhoto;transition.disabled=busy||!owner||!ready||!oldPhoto;}
  }
  function sessionChanged(){
    const next=demoLoggedIn?currentAuthUser?.id||null:null;
    if(next===owner)return;
    owner=next;++epoch;saved=null;savedVisible=false;draft=null;ready=false;busy=false;input.value="";status.textContent="";draw();
  }
  const current=(id,version)=>owner===id&&currentAuthUser?.id===id&&demoLoggedIn&&epoch===version;
  const table=()=>window.bklSupabase.from("bkl_profile_photos");
  async function refresh(force=false){
    sessionChanged();
    if(!owner||!window.bklSupabase||busy||draft||(!force&&ready))return;
    if(!$("accountPage")?.classList.contains("active-page")&&!$("profileDataPage")?.classList.contains("active-page"))return;
    const id=owner,version=++epoch;busy=true;status.textContent="Profilbild wird geladen …";draw();
    try{
      const {data,error}=await table().select("jpeg_base64,master_visible").eq("profile_id",id).maybeSingle();
      if(!current(id,version))return;
      if(error)throw error;
      if(data&&!valid(data.jpeg_base64))throw Error("Ungültiges Bild");
      saved=data?.jpeg_base64||null;savedVisible=data?.master_visible===true;ready=true;status.textContent="";
    }catch(_){if(current(id,version)){ready=false;status.textContent="Profilbild konnte nicht geladen werden. Öffne die Seite erneut.";}}
    finally{if(current(id,version)){busy=false;draw();}}
  }
  async function convert(file){
    if(!file||file.size>20*1024*1024||file.size===0)throw Error("Bitte wähle ein Bild bis 20 MB.");
    if(file.type&&!/^image\/(jpeg|png|webp|gif|heic|heif|avif|bmp|tiff)$/i.test(file.type))throw Error("Bitte wähle eine Fotodatei, z. B. JPG oder PNG.");
    const url=URL.createObjectURL(file);
    try{
      const img=new Image();
      await new Promise((resolve,reject)=>{img.onload=resolve;img.onerror=()=>reject(Error("Dieses Foto kann nicht geöffnet werden. Bitte wähle JPG oder PNG."));img.src=url;});
      const w=img.naturalWidth,h=img.naturalHeight;
      if(!w||!h||w*h>60000000)throw Error("Das Bild ist zu groß. Bitte wähle ein kleineres Foto.");
      const size=Math.min(w,h),canvas=document.createElement("canvas");
      canvas.width=canvas.height=384;const ctx=canvas.getContext("2d",{alpha:false});
      if(!ctx)throw Error("Bildbearbeitung nicht verfügbar.");
      ctx.fillStyle="#151515";ctx.fillRect(0,0,384,384);
      ctx.drawImage(img,(w-size)/2,(h-size)/2,size,size,0,0,384,384);
      for(const q of [.85,.7,.55,.4]){
        const value=canvas.toDataURL("image/jpeg",q).split(",")[1];
        if(valid(value))return value;
      }
      throw Error("Das Foto konnte nicht verkleinert werden.");
    }finally{URL.revokeObjectURL(url);}
  }
  choose.addEventListener("click",()=>input.click());
  input.addEventListener("change",async()=>{
    sessionChanged();const file=input.files?.[0];input.value="";if(!owner||!file||busy||!ready)return;
    const id=owner,version=++epoch;busy=true;draft=null;status.textContent="Foto wird vorbereitet …";draw();
    try{const photo=await convert(file);if(current(id,version)){draft=photo;status.textContent="Vorschau – erst mit Speichern wird das Foto übernommen.";}}
    catch(e){if(current(id,version))status.textContent=e.message||"Foto konnte nicht geöffnet werden.";}
    finally{if(current(id,version)){busy=false;draw();}}
  });
  cancel.addEventListener("click",()=>{if(busy)return;draft=null;status.textContent="";draw();});
  async function savePhoto(legacy=false){
    sessionChanged();if(!owner||busy||!ready||(legacy?(!saved||savedVisible||draft):!draft))return;
    // New voluntary uploads are also available to the role-checked Master account view.
    // Existing private images are never migrated by this client.
    const id=owner,version=++epoch,photo=legacy?saved:draft;busy=true;status.textContent="Profilbild wird gespeichert …";draw();
    try{
      // The new disclosure takes effect only after the revised privacy PDF is published.
      // No previously private photo can be made visible just by opening the account.
      let visible=false;
      try{
        const docs=await bklLegalList();
        const privacy=docs.find(x=>x.document_type==="privacy");
        const verifiedPrivacyRevision=privacy?.storage_path==="privacy/6ad6b068-7281-4f36-a5ab-d5196c91fd14.pdf"&&Number(privacy.version)===2;
        visible=!!privacy?.storage_path&&Number(privacy.version)>=2&&(verifiedPrivacyRevision||/^BKL-Datenschutz-V1\.1(?: ?\(\d+\))?\.pdf$/i.test(privacy.original_filename||""));
      }catch(_){}
      if(!current(id,version))return;
      if(legacy&&!visible){status.textContent="Die aktualisierte Datenschutzerklärung ist noch nicht verfügbar. Bitte später erneut versuchen.";return;}
      const {data,error}=await table().upsert({profile_id:id,jpeg_base64:photo,master_visible:visible},{onConflict:"profile_id"}).select("profile_id,master_visible").single();
      if(!current(id,version))return;if(error||data?.profile_id!==id||data.master_visible!==visible)throw Error("Speicherung nicht bestätigt");
      saved=photo;savedVisible=visible;draft=null;status.textContent="Profilbild gespeichert.";
    }catch(_){if(current(id,version))status.textContent="Profilbild konnte nicht gespeichert werden. Bitte erneut versuchen.";}
    finally{if(current(id,version)){busy=false;draw();}}
  }
  save.addEventListener("click",()=>void savePhoto());
  transition?.addEventListener("click",()=>void savePhoto(true));
  remove.addEventListener("click",async()=>{
    sessionChanged();if(!owner||!saved||busy||!ready)return;
    const id=owner,version=++epoch;busy=true;status.textContent="Profilbild wird entfernt …";draw();
    try{
      const {error}=await table().delete().eq("profile_id",id).select("profile_id");
      if(!current(id,version))return;if(error)throw error;
      const check=await table().select("jpeg_base64").eq("profile_id",id).maybeSingle();
      if(!current(id,version))return;if(check.error||check.data)throw Error("Entfernen nicht bestätigt");
      saved=null;savedVisible=false;draft=null;status.textContent="Profilbild entfernt.";
    }catch(_){if(current(id,version))status.textContent="Entfernen konnte nicht bestätigt werden. Bitte erneut versuchen.";}
    finally{if(current(id,version)){busy=false;draw();}}
  });
  window.bklProfilePhoto={sessionChanged,refresh,convert};draw();
})();


// Team photo is separate from the personal avatar. Only the exact team can read it.
;(()=>{
 const panels=new Set();
 const valid=x=>typeof x==="string"&&x.length<=196608&&x.length%4===0&&x.startsWith("/9j/")&&/^[A-Za-z0-9+/]+={0,2}$/.test(x);
 function clear(rehearsal=null){
  for(const entry of panels)if(!entry.root.isConnected||rehearsal===null||entry.rehearsal===rehearsal){entry.root.remove();panels.delete(entry);}
 }
 function mount(host,{team,event,scope,rehearsal=false}){
  if(!host||team?.membership_status!=="active"||!event?._dbId||!scope()||!currentAuthUser?.id)return;
  clear(rehearsal);
  const viewer=currentAuthUser.id;
  const root=document.createElement("section");root.className="public-profile-form bkl-team-photo-panel";
  const entry={root,rehearsal};panels.add(entry);
  const el=(tag,copy="",cls="")=>{const n=document.createElement(tag);n.textContent=copy;if(cls)n.className=cls;root.append(n);return n;};
  el("h3","TEAMFOTO");
  const avatar=el("div","","profile-avatar bkl-photo-avatar bkl-photo-preview");
  const icon=document.createElement("span");icon.textContent="👥";icon.setAttribute("aria-hidden","true");avatar.append(icon);
  const img=document.createElement("img");img.alt="Teamfoto";img.hidden=true;avatar.append(img);
  el("p","Nur aktive Teammitglieder sehen dieses Foto. Verwende nur Bilder, mit deren Nutzung alle abgebildeten Personen einverstanden sind.","payment-meta");
  const input=el("input");input.type="file";input.accept="image/*";input.hidden=true;
  const button=(copy,cls)=>{const b=el("button",copy,"btn "+cls+" full-btn");b.type="button";b.hidden=true;b.disabled=true;return b;};
  const choose=button("TEAMFOTO AUSWÄHLEN","btn-outline"),save=button("TEAMFOTO SPEICHERN","btn-orange"),cancel=button("ABBRECHEN","btn-outline"),remove=button("TEAMFOTO ENTFERNEN","btn-outline");
  const status=el("p","Teamfoto wird geladen …");status.setAttribute("role","status");status.setAttribute("aria-live","polite");
  let saved=null,draft=null,editable=false,busy=false;
  const current=()=>root.isConnected&&demoLoggedIn&&currentAuthUser?.id===viewer&&scope();
  function draw(){
   const value=draft||saved;
   if(valid(value)){img.src="data:image/jpeg;base64,"+value;img.hidden=false;icon.hidden=true;}
   else{img.hidden=true;img.removeAttribute("src");icon.hidden=false;}
   choose.hidden=!editable;choose.disabled=busy||!editable;input.disabled=choose.disabled;
   save.hidden=!editable||!draft;save.disabled=busy||!editable||!draft;
   cancel.hidden=!editable||!draft;cancel.disabled=busy||!draft;
   remove.hidden=!editable||!saved;remove.disabled=busy||!editable||!saved;
  }
  async function rpc(action,jpeg=null){
   if(!current())throw Error("Bitte öffne dein Team erneut.");
   const {data,error}=await window.bklSupabase.rpc("bkl_team_photo",{p_event_id:event._dbId,p_team_id:team.id,p_action:action,p_jpeg:jpeg});
   if(!current())throw Error("Team gewechselt.");
   if(error||data?.ok!==true||data.team_id!==team.id||typeof data.can_edit!=="boolean"||(data.jpeg_base64!==null&&!valid(data.jpeg_base64)))throw Error("Teamfoto nicht verfügbar.");
   return data;
  }
  async function load(){
   busy=true;draw();
   try{const data=await rpc("get");saved=data.jpeg_base64;editable=data.can_edit;status.textContent=editable?"":"Nur der Teamkapitän kann das Foto bearbeiten.";}
   catch(_){if(current())status.textContent="Teamfoto konnte nicht geladen werden. Öffne dein Team erneut.";}
   finally{if(current()){busy=false;draw();}}
  }
  choose.onclick=()=>input.click();
  input.onchange=async()=>{
   const f=input.files?.[0];input.value="";if(!current()||!editable||busy||!f)return;
   busy=true;draft=null;status.textContent="Foto wird vorbereitet …";draw();
   try{const value=await window.bklProfilePhoto.convert(f);if(current()){draft=value;status.textContent="Vorschau – erst mit Speichern wird das Foto übernommen.";}}
   catch(e){if(current())status.textContent=e.message||"Foto konnte nicht geöffnet werden.";}
   finally{if(current()){busy=false;draw();}}
  };
  cancel.onclick=()=>{if(current()&&!busy){draft=null;status.textContent="";draw();}};
  async function mutate(action){
   if(!current()||busy||!editable||(action==="save"&&!draft)||(action==="remove"&&!saved))return;
   busy=true;status.textContent=action==="save"?"Teamfoto wird gespeichert …":"Teamfoto wird entfernt …";draw();
   try{
    const data=await rpc(action,action==="save"?draft:null);
    if((action==="save"&&data.jpeg_base64!==draft)||(action==="remove"&&data.jpeg_base64!==null))throw Error("Änderung nicht bestätigt.");
    saved=data.jpeg_base64;editable=data.can_edit;draft=null;status.textContent=action==="save"?"Teamfoto gespeichert.":"Teamfoto entfernt.";
   }catch(_){if(current())status.textContent="Änderung nicht bestätigt. Bitte öffne dein Team erneut.";}
   finally{if(current()){busy=false;draw();}}
  }
  save.onclick=()=>void mutate("save");remove.onclick=()=>void mutate("remove");
  if(rehearsal)host.append(root);else if(host.querySelector("h2"))host.querySelector("h2").after(root);else host.prepend(root);
  void load();
 }
 window.bklTeamPhoto={clear,mount};
})();

modal.addEventListener("close",()=>window.bklTeamPhoto?.clear(true));

// Only explicitly released photos can be requested by the existing Master account view.
;(()=>{
 let epoch=0,zoomEpoch=0;
 const dialog=$("bklMasterPhotoDialog"),large=$("bklMasterPhotoLarge"),title=$("bklMasterPhotoTitle"),status=$("bklMasterPhotoDialogStatus");
 function eraseZoom(){++zoomEpoch;large.hidden=true;large.removeAttribute("src");status.textContent="";title.textContent="PROFILBILD";}
 function closeZoom(){eraseZoom();if(dialog.open)dialog.close();}
 dialog?.addEventListener("close",()=>{if(!dialog.open)eraseZoom();});
 dialog?.addEventListener("click",e=>{if(e.target===dialog){const r=dialog.getBoundingClientRect();if(e.clientX<r.left||e.clientX>r.right||e.clientY<r.top||e.clientY>r.bottom)closeZoom();}});
 $("bklMasterPhotoClose")?.addEventListener("click",closeZoom);
 async function openZoom(el,still){
  if(!still()||el.disabled||!el.isConnected||!dialog||dialog.open)return;
  const target=el.dataset.bklMasterPhotoId,version=++zoomEpoch;
  title.textContent=el.closest(".bkl-admin-photo-header")?.querySelector(".account-admin-main strong")?.textContent||"PROFILBILD";
  status.textContent="Profilbild wird geladen …";dialog.showModal();
  try{
   const {data,error}=await window.bklSupabase.rpc("bkl_master_profile_photos",{p_ids:[target]});
   if(!still()||version!==zoomEpoch||!dialog.open||!el.isConnected){if(version===zoomEpoch)closeZoom();return;}
   const row=Array.isArray(data)&&data.find(r=>r.profile_id===target&&valid(r.jpeg_base64));
   if(error||!row){status.textContent="Profilbild ist nicht mehr verfügbar.";return;}
   large.src="data:image/jpeg;base64,"+row.jpeg_base64;large.hidden=false;status.textContent="";
  }catch(_){if(still()&&version===zoomEpoch&&dialog.open)status.textContent="Profilbild konnte nicht geladen werden.";}
 }
 const valid=x=>typeof x==="string"&&x.length<=196608&&x.length%4===0&&x.startsWith("/9j/")&&/^[A-Za-z0-9+/]+={0,2}$/.test(x);
 function clear(){
  ++epoch;closeZoom();
  document.querySelectorAll("[data-bkl-master-photo-id]").forEach(el=>{
   const img=el.querySelector("img"),icon=el.querySelector("span");
   if(img){img.hidden=true;img.removeAttribute("src");}if(icon)icon.hidden=false;el.disabled=true;el.onclick=null;
  });
 }
 async function load(list){
  clear();
  const id=currentAuthUser?.id,version=epoch;
  const still=()=>id&&currentAuthUser?.id===id&&demoLoggedIn&&demoRole==="master"&&version===epoch&&list.isConnected&&$("adminPage")?.classList.contains("active-page")&&!$("accountsAdminPanel")?.classList.contains("hidden");
  if(!still())return;
  const slots=[...list.querySelectorAll("[data-bkl-master-photo-id]")];
  const map=new Map(slots.map(el=>[el.dataset.bklMasterPhotoId,el]));
  const ids=[...map.keys()].filter(bklPublicEventId);
  for(let i=0;i<ids.length;i+=50){
   if(!still())return;
   const batch=ids.slice(i,i+50);
   try{
    const {data,error}=await window.bklSupabase.rpc("bkl_master_profile_photos",{p_ids:batch});
    if(!still()||error||!Array.isArray(data))return;
    for(const row of data){
     if(!batch.includes(row.profile_id)||!valid(row.jpeg_base64))continue;
     const el=map.get(row.profile_id);if(!el?.isConnected)continue;
     const img=el.querySelector("img"),icon=el.querySelector("span");
     img.src="data:image/jpeg;base64,"+row.jpeg_base64;img.hidden=false;icon.hidden=true;el.disabled=false;el.onclick=()=>void openZoom(el,still);
    }
   }catch(_){return;}
  }
 }
 window.bklMasterPhotos={clear,load};
})();
