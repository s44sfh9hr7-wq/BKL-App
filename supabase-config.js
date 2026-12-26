// BKL-App V0.9.0 – Supabase-Verbindung
// Nur Project URL + öffentlichen anon-Key eintragen.
// Niemals service_role/Secret-Key oder Datenbankpasswort hier eintragen.
window.BKL_SUPABASE_CONFIG={url:"https://pewwmmkxzpzdidszijmm.supabase.co",anonKey:"eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6InBld3dtbWt4enB6ZGlkc3ppam1tIiwicm9sZSI6ImFub24iLCJpYXQiOjE3OTAxNDg1MjIsImV4cCI6MjEwNTcyNDUyMn0.tEaGoS1oUbpx6E5EDc1K_ZLD-V1PsXaIMpvdBJ98PlY"};
window.bklSupabase=null;
window.BKL_SUPABASE_STATUS="not_configured";
(function(){
 const c=window.BKL_SUPABASE_CONFIG;
 const ok=c&&!c.url.includes("HIER_")&&!c.anonKey.includes("HIER_")&&/^https:\/\/.+\.supabase\.co\/?$/.test(c.url.trim())&&c.anonKey.trim().length>40;
 if(!ok){console.info("BKL Supabase: noch nicht konfiguriert.");return;}
 if(!window.supabase?.createClient){window.BKL_SUPABASE_STATUS="library_missing";console.error("BKL Supabase: Bibliothek fehlt.");return;}
 try{window.bklSupabase=window.supabase.createClient(c.url.trim(),c.anonKey.trim(),{auth:{persistSession:true,autoRefreshToken:true,detectSessionInUrl:true}});window.BKL_SUPABASE_STATUS="client_ready";
 // Capture the verified Supabase recovery notification immediately, before
 // asynchronous app startup / profile reads can consume the initial event.
 const recoveryKey="bkl-password-recovery-session-v1";
 let recoverySession=null;
 function sessionId(session){
   try{
     const raw=session.access_token.split(".")[1].replace(/-/g,"+").replace(/_/g,"/");
     const sid=JSON.parse(atob(raw.padEnd(Math.ceil(raw.length/4)*4,"="))).session_id;
     return typeof sid==="string"&&sid.length<=80?sid:null;
   }catch{return null;}
 }
 // Remember only the session identifier, never the access or refresh token.
 try{
   const saved=JSON.parse(localStorage.getItem(recoveryKey)||"null");
   if(saved?.id&&saved?.sid)recoverySession={id:saved.id,sid:saved.sid,token:null};
 }catch{}
 function recoveryMode(){document.documentElement.classList.toggle("bkl-recovery-pending",!!recoverySession);}
 function clearRecovery(){
   recoverySession=null;
   try{localStorage.removeItem(recoveryKey);}catch{}
   recoveryMode();
 }
 function recoveryMatches(session){
   if(!recoverySession||!session?.user?.id||recoverySession.id!==session.user.id)return false;
   return recoverySession.sid?recoverySession.sid===sessionId(session):!!recoverySession.token&&recoverySession.token===session.access_token;
 }
 recoveryMode();
 window.bklPasswordRecovery={matches:recoveryMatches,pending:()=>!!recoverySession,clear:clearRecovery};
 window.bklSupabase.auth.onAuthStateChange((event,session)=>{
   if(event==="PASSWORD_RECOVERY"&&session?.user?.id&&session.access_token){
     recoverySession={id:session.user.id,sid:sessionId(session),token:session.access_token};
     if(recoverySession.sid){try{localStorage.setItem(recoveryKey,JSON.stringify({id:recoverySession.id,sid:recoverySession.sid}));}catch{}}
     recoveryMode();
   }else if(event==="SIGNED_OUT"||event==="INITIAL_SESSION"&&!session?.user?.id||recoverySession&&session?.user?.id!==recoverySession.id){
     clearRecovery();
   }else if(recoverySession&&event==="TOKEN_REFRESHED"&&!recoverySession.sid&&session?.access_token){
     recoverySession.token=session.access_token;
   }else if(recoverySession&&["INITIAL_SESSION","SIGNED_IN","TOKEN_REFRESHED"].includes(event)&&!recoveryMatches(session)){
     clearRecovery();
   }
 });
 console.info("BKL Supabase: Client bereit.");}
 catch(e){window.BKL_SUPABASE_STATUS="client_error";console.error("BKL Supabase: Initialisierung fehlgeschlagen.",e);}
})();
