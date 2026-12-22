/* BKL V0.9.8.8 | bestehende team_race_times als einzige Rennzeitquelle */
(()=>{'use strict';
const el=id=>document.getElementById(id),sb=()=>window.bklSupabase;
const esc=x=>String(x??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const canStart=t=>t.start_eligible===true&&!t.started_at;
const berlinTime=value=>new Date(value).toLocaleTimeString('de-DE',{timeZone:'Europe/Berlin'});
const id=()=>typeof eventData!=='undefined'?eventData?._dbId:null;
const dur=ms=>{let n=Math.floor(Math.max(0,ms)/1000);return [Math.floor(n/3600),Math.floor(n%3600/60),n%60].map(x=>String(x).padStart(2,'0')).join(':');};
const review=t=>'<small>'+(t.finish_source==='manual'?'Manuelle Zielzeit':'QR-Zielzeit')+
  ' · Strafzeit '+dur(Number(t.active_penalty_seconds||0)*1000)+
  ' · Bonus '+dur(Number(t.bonus_seconds||0)*1000)+'</small>';
let adminTimer=null,myTimer=null,loadRevision=0;
const rpc=async(name,args)=>{const {data,error}=await sb().rpc(name,args);if(error)throw Error(error.message);return data;};
const msg=e=>alert('BKL Rennverwaltung: '+(e.message||e));
async function load(){const ev=id(),host=el('race987');if(!ev||!host||!sb())return;
const revision=++loadRevision;
const d=await rpc('bkl_race_admin_state',{p_event_id:ev}),teams=d.teams||[],groups=d.groups||[];
const outcomes=d.race_running?await rpc('bkl_race_finalize',{p_event_id:ev,p_action:'state'}).catch(()=>null):null;
const archived=['completed','archived'].includes(eventData?.status);
const master=typeof demoRole!=='undefined'&&demoRole==='master';
const reopen=archived&&master?await rpc('bkl_race_reopen',{p_event_id:ev,p_action:'check'}).catch(e=>({can_reopen:false,reason:e.message})):null;

if(revision!==loadRevision||ev!==id())return;
const byTeam=new Map((outcomes||[]).map(t=>[String(t.id),t]));
const outcome=t=>byTeam.get(String(t.id))?.outcome;
const pending=(outcomes||[]).filter(t=>!t.outcome&&!t.confirmed).length;
const disposition=t=>{
 if(!d.race_running||!Array.isArray(outcomes)||!byTeam.has(String(t.id)))return '';
 const key=outcome(t);
 if(key)return '<small>'+esc(key==='dq'?'Disqualifiziert':'Ausgeschieden')+
   ' · '+esc(byTeam.get(String(t.id)).reason||'')+'</small><button class="mini-action" data-disposition="restore" data-team="'+esc(t.id)+'">WERTUNG ZURÜCKSETZEN</button>';
 return '<button class="mini-action" data-disposition="dnf" data-team="'+esc(t.id)+'">AUSFALL</button> <button class="mini-action danger-lite" data-disposition="dq" data-team="'+esc(t.id)+'">DISQUALIFIZIEREN</button>';
};
const blocked=!!d.start_block_reason;
const firstStartAt=d.start_available_at?new Date(d.start_available_at).toLocaleString('de-DE',{timeZone:'Europe/Berlin'}):'';
const reviewable=new Map(teams.filter(t=>d.race_running&&t.start_eligible&&t.finished_at&&!t.confirmed_at&&!outcome(t)&&['qr','manual'].includes(t.finish_source)).map(t=>[String(t.id),t]));

host.innerHTML=`<div class="r987-heading"><h3>RENNVERWALTUNG</h3><p class="r987-note">Anzeige in Polcher Ortszeit. Vorhandene Rennzeiten bleiben erhalten.</p></div>
${reopen?'<section class="admin-subcard"><h4>ABGESCHLOSSENER BKL</h4>'+ (reopen.can_reopen?'<p>Die ursprünglichen Betriebsdaten sind vollständig nachgewiesen. Die Rangliste wird bei Wiederöffnung vorübergehend zurückgezogen.</p><button class="btn btn-outline" id="r987reopen">BKL WIEDER ÖFFNEN</button>':'<p>'+esc(reopen.reason||'Nur Archivkorrektur möglich.')+'</p>')+'</section>':''}

${d.link_status==='ambiguous'?'<p class="payment-meta">Die Team-Zuordnung ist nicht eindeutig. Bitte identische Veranstaltungstitel und Daten prüfen.</p>':d.link_status==='missing'?'<p class="payment-meta">Für diese Veranstaltung existiert noch kein passender Team-Datensatz. Sobald dieser mit demselben Namen und Datum angelegt ist, werden Teams automatisch angezeigt.</p>':''}
<div class="r987-settings"><div class="r987-mode-field"><label for="r987mode">Startverfahren</label><select id="r987mode"><option value="mass" ${d.mode==='mass'?'selected':''}>Massenstart</option><option value="group" ${d.mode==='group'?'selected':''}>Gruppenstart</option><option value="individual" ${d.mode==='individual'?'selected':''}>Einzelstart</option></select></div>
<button type="button" class="btn btn-outline" id="r987reload">ANSICHT AKTUALISIEREN</button></div>
${blocked?`<p class="r987-start-note">${esc(d.start_block_reason)}${firstStartAt?` Freigabezeit: ${esc(firstStartAt)} (Polcher Ortszeit).`:''}</p>`:''}
${d.mode==='group'?`<section class="r987-start-area" aria-labelledby="r987StartTitle"><h4 id="r987StartTitle">RENNSTART</h4><div class="race-actions"><button class="mini-action" id="r987add">+ GRUPPE</button><button class="mini-action" id="r987distribute">GLEICHMÄSSIG VERTEILEN</button></div>${groups.map(g=>`<div class="finish-card"><strong>${esc(g.name)}</strong><button class="mini-action" data-startgroup="${g.id}" ${g.started_at||blocked?'disabled':''}>${g.started_at?'GESTARTET':'GRUPPE STARTEN'}</button></div>`).join('')}</section>`:''}
${d.mode==='mass'?`<section class="r987-start-area" aria-labelledby="r987StartTitle"><h4 id="r987StartTitle">RENNSTART</h4><button type="button" class="btn btn-orange" id="r987mass" ${blocked||(d.race_running&&!teams.some(canStart))?'disabled':''}>${teams.some(canStart)?'ALLE STARTEN':'BKL STARTEN'}</button></section>`:''}
${d.mode!=='mass'&&!d.race_running?'<button type="button" class="btn btn-orange" id="r987event" '+(blocked?'disabled':'')+'>BKL STARTEN</button>':''}
<h3 class="r987-teams-heading">TEAMS (${teams.length})</h3><div class="r987-team-list">${teams.map(t=>`<div class="finish-card"><div><b>${esc(t.name)}</b><small>${t.started_at?'Start '+berlinTime(t.started_at):t.start_eligible?'Nicht gestartet':t.rule_renewal_ready===false?'Erneute Regel-Zustimmung fehlt':'Teilnahme noch nicht bestätigt'} · ${t.finished_at?'Ziel '+berlinTime(t.finished_at):'Nicht im Ziel'} <strong data-start="${t.started_at||''}" data-end="${t.finished_at||''}"></strong></small></div><div>${d.mode==='group'&&canStart(t)?`<select data-teamgroup="${t.id}"><option value="">Gruppe wählen</option>${groups.map(g=>`<option value="${g.id}" ${t.group_id===g.id?'selected':''}>${esc(g.name)}</option>`).join('')}</select>`:''}${d.mode==='individual'&&canStart(t)?`<button class="mini-action" data-startteam="${t.id}" ${blocked?'disabled':''}>STARTEN</button>`:''}${d.race_running&&t.start_eligible&&t.started_at&&!t.finished_at&&!outcome(t)?`<details><summary>Zielzeit manuell erfassen</summary><form data-finishteam="${t.id}"><label>Gemessene Zielzeit (Polcher Ortszeit) <input name="finish" type="datetime-local" step="1"></label><small>Leer lassen, um die aktuelle Serverzeit zu verwenden.</small><label>Grund <textarea name="reason" required maxlength="500" rows="2"></textarea></label><button class="mini-action" type="submit">ZIELZEIT SPEICHERN</button></form></details>`:''}${t.finished_at&&['qr','manual'].includes(t.finish_source)?review(t):''}${d.race_running&&t.start_eligible&&t.started_at&&t.finished_at&&!outcome(t)?`<details><summary>Technische Zielzeitkorrektur (Ausnahme)</summary><form data-correctteam="${esc(t.id)}"><p>Nur bei einem technischen Fehler. Alter Wert bleibt im Audit. Erneute Bestätigung erforderlich.</p><label>Gemessene korrigierte Zielzeit (Polcher Ortszeit) <input name="finish" type="datetime-local" step="1" required></label><label>Technische Begründung <textarea name="reason" required maxlength="500" rows="2"></textarea></label><button class="mini-action" type="submit">ZIELZEIT KORRIGIEREN</button></form></details>`:''}${t.confirmed_at&&!outcome(t)?'<small>Zieleinlauf bestätigt</small>':''}${reviewable.has(String(t.id))?`<button class="mini-action" data-reviewteam="${esc(t.id)}">ZIELEINLAUF BESTÄTIGEN</button>` :''}${disposition(t)}</div></div>`).join('')||'<p>Keine Teams in der zugeordneten Datenbank-Veranstaltung.</p>'}</div>
${d.race_running&&Array.isArray(outcomes)?'<p>Offene Wertungen: '+pending+'</p><button class="btn btn-orange" id="r987close" '+(pending?'disabled':'')+'>'+(outcomes.length?'BKL ABSCHLIESSEN':'BKL OHNE WERTUNG BEENDEN')+'</button>':''}`;
const action=async(a,p={},question)=>{
  if(ev!==id()||revision!==loadRevision||((a==='start'||a==='start_event')&&blocked)||question&&!confirm(question))return;
  try{await rpc('bkl_race_manage',{p_event_id:ev,p_action:a,...p});}
  catch(e){msg(e);return;}
  if(ev!==id())return;
  try{
    if((a==='start'||a==='start_event')&&typeof loadSharedEventData==='function'){
      await loadSharedEventData();
      if(typeof syncEventOverview==='function')syncEventOverview();
    }
    await load();
  }catch(e){msg(Error('Gespeichert. Aktualisierung fehlgeschlagen: '+e.message));}
};

el('r987reopen')?.addEventListener('click',async()=>{
 if(!reopen?.can_reopen||ev!==id()||revision!==loadRevision)return;
 const reason=prompt('Begründung für versehentlichen Abschluss');if(!reason?.trim()||!confirm('BKL wieder öffnen? Die alte Rangliste wird vorübergehend unveröffentlicht; ihre bisherige Fassung bleibt gesichert.'))return;
 const button=el('r987reopen');button.disabled=true;
 try{await rpc('bkl_race_reopen',{p_event_id:ev,p_action:'reopen',p_reason:reason.trim()});
 if(ev===id()&&typeof loadSharedEventData==='function')await loadSharedEventData();
 if(ev===id()&&typeof syncEventOverview==='function')syncEventOverview();
 if(ev===id()&&typeof loadAdminEventManager==='function')await loadAdminEventManager();
 if(ev===id())await load();}catch(e){button.disabled=false;msg(e);}
});
host.querySelectorAll('[data-correctteam]').forEach(form=>form.onsubmit=async e=>{
 e.preventDefault();if(ev!==id()||revision!==loadRevision)return;
 const t=teams.find(t=>String(t.id)===form.dataset.correctteam);
 const reason=form.elements.reason.value.trim(), value=form.elements.finish.value, button=form.querySelector('button');
 if(!t?.finished_at||!reason||!value||button.disabled){msg(Error('Korrigierte Zielzeit und technische Begründung sind erforderlich.'));return;}
 if(!confirm('Technischen Zeitfehler korrigieren? Die alte Zielzeit bleibt protokolliert. Der Zieleinlauf muss anschließend erneut bestätigt werden.'))return;
 button.disabled=true;
 try{await rpc('bkl_race_correct_finish',{p_event_id:ev,p_team_id:t.id,p_expected_finish:t.finished_at,p_expected_confirmed:t.confirmed_at||null,p_local_finish:value,p_reason:reason});if(ev===id())await load();}
 catch(err){button.disabled=false;msg(err);}
});
el('r987mode').onchange=e=>action('mode',{p_mode:e.target.value});el('r987reload').onclick=()=>load().catch(msg);
el('r987add')?.addEventListener('click',()=>{const n=prompt('Name der Startgruppe');if(n?.trim())action('add_group',{p_name:n.trim()});});
el('r987distribute')?.addEventListener('click',()=>action('distribute',{},'Bestätigte, noch nicht gestartete Teams gleichmäßig verteilen?'));
el('r987mass')?.addEventListener('click',()=>action('start',{},teams.some(canStart)?'BKL und alle bestätigten, noch nicht gestarteten Teams jetzt starten?':'BKL jetzt ohne bestätigte Teams starten?'));
el('r987event')?.addEventListener('click',()=>action('start_event',{},'BKL jetzt starten? Teams starten separat.'));
host.querySelectorAll('[data-startgroup]').forEach(b=>b.onclick=()=>action('start',{p_group_id:b.dataset.startgroup},'Gruppe jetzt starten?'));
host.querySelectorAll('[data-startteam]').forEach(b=>b.onclick=()=>action('start',{p_team_id:b.dataset.startteam},'Team jetzt starten?'));
host.querySelectorAll('[data-finishteam]').forEach(form=>form.onsubmit=async e=>{
  e.preventDefault();
  const reason=form.elements.reason.value.trim(), value=form.elements.finish.value;
  if(!reason){msg(Error('Bitte eine Begründung angeben.'));return;}
  if(!confirm(value?'Gemessene Zielzeit in Polcher Ortszeit speichern?':'Aktuelle Serverzeit als Zielzeit speichern?'))return;
  const submit=form.querySelector('button');submit.disabled=true;
  try{
    await rpc('bkl_race_manual_finish',{p_event_id:ev,p_team_id:form.dataset.finishteam,p_reason:reason,p_local_finish:value||null});
  }catch(err){submit.disabled=false;msg(err);return;}
  try{await load();}catch(err){msg(Error('Zielzeit gespeichert. Aktualisierung fehlgeschlagen: '+err.message));}
});
host.querySelectorAll('[data-reviewteam]').forEach(button=>button.onclick=async()=>{
  const t=reviewable.get(button.dataset.reviewteam);
  if(!t||ev!==id()||revision!==loadRevision||button.disabled||
     !confirm('Zieleinlauf bestätigen? Die erfasste Zielzeit bleibt unverändert.'))return;
  button.disabled=true;
  try{
    await rpc('bkl_race_confirm_finish',{p_event_id:ev,p_team_id:t.id,p_recorded_finish:t.finished_at});
  }catch(err){button.disabled=false;msg(err);return;}
  if(ev!==id())return;
  try{await load();}catch(err){msg(Error('Zieleinlauf bestätigt. Aktualisierung fehlgeschlagen: '+err.message));}
});
el('r987close')?.addEventListener('click',()=>window.closeBklRaceWithResults(ev,outcomes.length===0));
host.querySelectorAll('[data-disposition]').forEach(b=>b.onclick=async()=>{
 if(ev!==id()||revision!==loadRevision||b.disabled)return;
 const name=b.dataset.disposition==='dq'?'Disqualifikation':b.dataset.disposition==='dnf'?'Ausfall':'Korrektur';
 const reason=prompt('Begründung: '+name);if(!reason?.trim())return;
 b.disabled=true;
 try{await rpc('bkl_race_finalize',{p_event_id:ev,p_action:b.dataset.disposition,p_team_id:b.dataset.team,p_reason:reason.trim()});if(ev===id())await load();}
 catch(err){b.disabled=false;msg(err);}
});
host.querySelectorAll('[data-teamgroup]').forEach(s=>s.onchange=()=>s.value&&action('assign',{p_team_id:s.dataset.teamgroup,p_group_id:s.value}));
clearInterval(adminTimer);const tick=()=>host.querySelectorAll('[data-start]').forEach(x=>x.textContent=x.dataset.start?' · '+dur((x.dataset.end?Date.parse(x.dataset.end):Date.now())-Date.parse(x.dataset.start)):'');tick();adminTimer=setInterval(tick,1000);
}
let raceClosing=false;
window.closeBklRaceWithResults=async function(ev=id(),empty=false){
 if(!ev||ev!==id()||raceClosing||!confirm(empty?'BKL beenden? Es wurde kein Team gestartet. Es wird keine Rangliste erstellt. QR-/Checkpoint-/Bonus-Betriebsdaten werden endgültig entfernt.':'BKL abschließen und Rangliste erstellen? QR-/Checkpoint-/Bonus-Betriebsdaten werden endgültig entfernt. Eine Wiederöffnung ist anschließend nicht mehr möglich; Rangliste, Galerie und Streckenkarte bleiben. Test-Ergebnisse bleiben bei der Orga.'))return;
 raceClosing=true;
 try{
  const result=await rpc('bkl_race_finalize',{p_event_id:ev,p_action:'close'});
  if(!result?.ok)throw Error('Abschluss wurde nicht bestätigt.');
  if(ev===id()){
   if(typeof loadSharedEventData==='function')await loadSharedEventData();
   if(typeof syncEventOverview==='function')syncEventOverview();
   if(typeof loadAdminEventManager==='function')await loadAdminEventManager();
   if(ev===id())await load();
  }
  alert(result.already_closed?'Dieser BKL war bereits abgeschlossen.':result.teams===0?'BKL ohne Wertung beendet.':'BKL abgeschlossen. Die Rangliste wurde erstellt.');
 }catch(err){msg(err);}finally{raceClosing=false;}
};
function init(){const panel=el('raceAdminPanel');if(!panel)return;
[...panel.children].forEach(x=>x.style.display='none');const host=document.createElement('section');host.id='race987';panel.appendChild(host);
// Die Funktion wird von app.js im globalen Scope definiert. Eine eigene globale
// Funktion verhindert den alten localStorage-Rennstart.
window.openRaceAdmin=function(){if(typeof closeAdminPanels==='function')closeAdminPanels();panel.classList.remove('hidden');host.textContent='Lade Rennverwaltung …';load().catch(msg);panel.scrollIntoView({behavior:'smooth'});};
const originalNav=el('adminPage');if(originalNav){originalNav.addEventListener('click',e=>{if(e.target.closest('[data-admin-module="race"]'))setTimeout(()=>{if(!panel.classList.contains('hidden'))load().catch(msg);},50);});}
const team=el('teamPage');if(team){const box=document.createElement('section');box.className='admin-subcard hidden';box.innerHTML='<h3>MEINE TEAM-STOPPUHR</h3><strong id="r987clock">Noch kein Start</strong><p class="payment-meta">Nur für Mitglieder deines Teams.</p><button class="mini-action" id="r987clockrefresh">AKTUALISIEREN</button>';team.appendChild(box);
const update=async()=>{const ev=typeof publicEvent==='function'?publicEvent():null;if(!ev?._dbId||!sb()){box.classList.add('hidden');return;}try{const rows=await rpc('bkl_race_my_time',{p_event_id:ev._dbId});const r=rows?.[0];if(!r){box.classList.add('hidden');return;}box.classList.remove('hidden');const start=r.started_at?Date.parse(r.started_at):null,end=r.finished_at?Date.parse(r.finished_at):null,offset=Date.parse(r.server_now)-Date.now();clearInterval(myTimer);const tick=()=>el('r987clock').textContent=start?dur((end||Date.now()+offset)-start):'Noch nicht gestartet';tick();myTimer=setInterval(tick,1000);}catch(e){box.classList.add('hidden');}};
el('r987clockrefresh').onclick=update;
const oldShow=window.showPage; if(typeof oldShow==='function')window.showPage=function(p){oldShow(p);if(p==='team')update();else{clearInterval(myTimer);box.classList.add('hidden');}};
}}
if(document.readyState==='loading')document.addEventListener('DOMContentLoaded',init);else init();
})();
