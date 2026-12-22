/* BKL V0.9.9.0 - oeffentliche Ranglisten und Master-Ergebnisarchiv */
(()=>{'use strict';
const $=id=>document.getElementById(id),sb=()=>window.bklSupabase;
const esc=x=>String(x??'').replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const fmt=n=>{n=Math.max(0,Math.round(Number(n)||0));return [Math.floor(n/3600),Math.floor(n%3600/60),n%60].map(x=>String(x).padStart(2,'0')).join(':');};
const parse=s=>{s=String(s||'').trim();if(/^\d+$/.test(s))return Number(s);if(!/^(\d{1,4}:)?\d{1,2}:\d{2}$/.test(s))throw Error('Zeitformat HH:MM:SS verwenden');const a=s.split(':').map(Number);return a.length===3?a[0]*3600+a[1]*60+a[2]:a[0]*60+a[1];};
let evs=[],rows=[],master=false,adminMode=false,selectedBkl=null,regularArchiveLinks=new Set();
async function query(table,columns='*'){const {data,error}=await sb().from(table).select(columns);if(error)throw Error(error.message);return data||[];}
async function reload(){if(!sb())throw Error('Supabase nicht verbunden');
 const [e,r]=await Promise.all([query('bkl_result_events'),query('bkl_result_rows')]);
 evs=e.sort((a,b)=>String(b.event_date||'').localeCompare(String(a.event_date||'')));rows=r;
 regularArchiveLinks=new Set();
 // Only the confirmed historical 2026 archive spans linked and legacy records.
 if(!adminMode){
  const legacyEdition=evs.filter(x=>x.event_date==='2026-05-30'&&String(x.title||'').trim().toLocaleLowerCase('de')==='bierkistenlauf 2026'&&x.published);
  const links=[...new Set(legacyEdition.map(x=>x.source_event_id).filter(Boolean))];
  if(links.length&&legacyEdition.some(x=>!x.source_event_id)){
   const {data}=await sb().rpc('bkl_public_event_metadata',{p_event_id:null});
   const regular=(data||[]).filter(x=>links.includes(x.id)&&x.app_data?.type==='regular');
   if(regular.length===1)regularArchiveLinks.add(regular[0].id);
  }
 }
 if(adminMode){const id=localStorage.getItem('bkl-v0985-admin-selected-event');if(!id)throw Error('Bitte zuerst einen BKL in der Veranstaltungsverwaltung auswählen.');
 const {data,error}=await sb().from('bkl_event_state').select('id,app_data').eq('id',id).single();if(error)throw Error(error.message);
 selectedBkl=data;const found=evs.find(x=>x.source_event_id===id);
 if(!found){const {data:created,error:err}=await sb().rpc('bkl_results_ensure_event',{p_bkl_id:id});if(err)throw Error(err.message+' – bitte das beiliegende SQL im Supabase SQL-Editor ausführen.');
 const {data:record,error:readErr}=await sb().from('bkl_result_events').select('*').eq('id',created).single();if(readErr)throw Error(readErr.message);evs.unshift(record);}
 }
}
// Die 2026er Archivwertung zaehlt nach einem Gleichstand ohne Platzluecke weiter.
const usesDenseArchivePlaces=e=>e.event_date==='2026-05-30'&&e.source_event_id==='c40990b8-f322-4b70-b77c-145aae31b7da';
function rank(arr,dense=false){let place=0,previous=null;return arr.map((r,i)=>{if(r.result_status==='finished'){if(previous!==r.final_seconds)place=dense?place+1:i+1;previous=r.final_seconds;}return {...r,place:r.result_status==='finished'?place:r.result_status.toUpperCase()};});}
// Verknüpfte Veranstaltungen nach ihrer Identität trennen. Nur alte Archive
// ohne Veranstaltungs-ID werden weiterhin nach Datum und Titel zusammengefasst.
function displayGroups(){
 const visible=adminMode?evs.filter(e=>e.source_event_id===selectedBkl?.id):evs.filter(e=>e.published && (!window.BKLArchiveResultsEventId || e.source_event_id===window.BKLArchiveResultsEventId));
 const groups=new Map();
 for(const e of visible){
  const archiveKey='archiv:'+String(e.event_date||'')+'|'+String(e.title||'').trim().toLocaleLowerCase('de');
  const historicMatch=!adminMode&&archiveKey==='archiv:2026-05-30|bierkistenlauf 2026'&&regularArchiveLinks.has(e.source_event_id);
  const key=e.source_event_id&&!historicMatch?'bkl:'+e.source_event_id:archiveKey;
  if(!groups.has(key))groups.set(key,[]);
  groups.get(key).push(e);
 }
 return [...groups.values()].map(group=>{
  const primary=[...group].sort((a,b)=>{
   const count=x=>rows.filter(r=>r.result_event_id===x.id).length;
   return count(b)-count(a)||Number(!!b.published)-Number(!!a.published);
  })[0];
  return {event:primary,items:rows.filter(r=>group.some(e=>e.id===r.result_event_id))};
 });
}
function render(){const host=$(adminMode?'bklResults991Admin':'bklResults990');if(!host)return;host.innerHTML=`<div class="results990-top"><h1>ERGEBNISSE & RANGLISTE</h1><p>Alle BKL-Ergebnisse</p>${master&&adminMode?'<p>Die Rangliste gehört zum aktuell verwalteten BKL. Änderungen sind auch nach Veranstaltungsende möglich.</p>':''}</div>`+
(displayGroups().map(({event:e,items})=>{items.sort((a,b)=>(a.result_status==='finished'?0:1)-(b.result_status==='finished'?0:1)||a.final_seconds-b.final_seconds||a.team_name.localeCompare(b.team_name));return `<section class="r990-event"><h2>${esc(e.title)} <small>${new Date(e.event_date+'T12:00:00').toLocaleDateString('de-DE')}</small></h2>${master&&adminMode?`<div class="r990-actions"><button class="mini-action" data-addrow="${e.id}">+ TEAM / ERGEBNIS</button><button class="mini-action" data-editevent="${e.id}">VERÖFFENTLICHUNG</button></div>`:''}<div class="r990-scroll"><table class="r990-table"><thead><tr><th>PLATZ</th><th>TEAM</th><th>LAUFZEIT</th><th>STRAFZEIT</th><th>BONUSZEIT</th><th>GESAMTZEIT</th>${master&&adminMode?'<th>AKTION</th>':''}</tr></thead><tbody>${rank(items,usesDenseArchivePlaces(e)).map(r=>`<tr><td>${esc(r.place)}</td><td>${esc(r.team_name)}</td><td>${fmt(r.raw_seconds)}</td><td>+${fmt(r.penalty_seconds)}</td><td>−${fmt(r.bonus_seconds)}</td><td><b>${r.result_status==='finished'?fmt(r.final_seconds):'—'}</b></td>${master&&adminMode?`<td><button class="mini-action" data-editrow="${r.id}">BEARBEITEN</button> <button class="mini-action" data-deleterow="${r.id}">LÖSCHEN</button></td>`:''}</tr>`).join('')||`<tr><td colspan="${master&&adminMode?7:6}">Noch keine Ergebnisse eingetragen.</td></tr>`}</tbody></table></div></section>`}).join('')||'<p>Noch keine veröffentlichten Ranglisten vorhanden.</p>');
if(!master||!adminMode)return;

host.querySelectorAll('[data-addrow]').forEach(b=>b.onclick=()=>editRow(b.dataset.addrow));host.querySelectorAll('[data-editrow]').forEach(b=>{const r=rows.find(x=>x.id===b.dataset.editrow);b.onclick=()=>editRow(r.result_event_id,r);});host.querySelectorAll('[data-deleterow]').forEach(b=>{const r=rows.find(x=>x.id===b.dataset.deleterow);b.onclick=()=>deleteRow(r);});host.querySelectorAll('[data-editevent]').forEach(b=>b.onclick=()=>editEvent(evs.find(x=>x.id===b.dataset.editevent)));
}
async function write(table,payload,id){const q=id?sb().from(table).update(payload).eq('id',id):sb().from(table).insert(payload);const {error}=await q;if(error)throw Error(error.message);}
async function deleteRow(r){if(!r||!confirm('Ergebnis von '+r.team_name+' endgültig löschen?'))return;const {error}=await sb().from('bkl_result_rows').delete().eq('id',r.id);if(error){alert('Löschen fehlgeschlagen: '+error.message);return;}await open();}
function dialog(title,fields,submit,del){const d=$('r990dialog');d.innerHTML=`<form method="dialog" class="r990-form"><h2>${esc(title)}</h2>${fields}<div class="r990-actions"><button type="button" class="mini-action" id="r990cancel">ABBRECHEN</button><button type="submit" class="btn btn-orange">SPEICHERN</button>${del?'<button type="button" class="mini-action" id="r990delete">LÖSCHEN</button>':''}</div><p id="r990error" role="alert"></p></form>`;d.showModal();let busy=false;const form=d.querySelector('form'),save=form.querySelector('[type="submit"]'),cancel=$('r990cancel'),remove=$('r990delete');const setBusy=value=>{busy=value;save.disabled=value;cancel.disabled=value;if(remove)remove.disabled=value;save.textContent=value?'SPEICHERT …':'SPEICHERN';};cancel.onclick=()=>{if(!busy)d.close();};form.onsubmit=async ev=>{ev.preventDefault();if(busy)return;setBusy(true);try{await submit(new FormData(form));d.close();await open();}catch(e){if(d.open)$('r990error').textContent=e.message;else alert('Gespeichert, aber die Rangliste konnte nicht neu geladen werden: '+e.message);}finally{setBusy(false);}};if(del)remove.onclick=async()=>{if(busy||!confirm('Diesen Eintrag endgültig löschen?'))return;setBusy(true);try{await del();d.close();await open();}catch(e){if(d.open)$('r990error').textContent=e.message;else alert(e.message);}finally{setBusy(false);}};}
function editEvent(e){dialog(e?'VERÖFFENTLICHUNG':'RANGLISTE ANLEGEN',`<label>Name<input required name="title" maxlength="150" value="${esc(e?.title||'')}"></label><label>Veranstaltungsdatum<input required type="date" name="date" value="${esc(e?.event_date||'')}"></label><label><input type="checkbox" name="published" ${!e||e.published?'checked':''}> Für BKL-Konten sichtbar</label>`,async f=>write('bkl_result_events',{title:String(f.get('title')).trim(),event_date:f.get('date'),published:f.has('published')},e?.id),null);}
function editRow(eventId,r){dialog(r?'ERGEBNIS BEARBEITEN':'TEAMERGEBNIS HINZUFÜGEN',`<label>Teamname<input required maxlength="150" name="team" value="${esc(r?.team_name||'')}"></label><label>Laufzeit (HH:MM:SS)<input required name="raw" value="${fmt(r?.raw_seconds||0)}"></label><label>Strafzeit (HH:MM:SS)<input required name="penalty" value="${fmt(r?.penalty_seconds||0)}"></label><label>Bonuszeit (HH:MM:SS)<input required name="bonus" value="${fmt(r?.bonus_seconds||0)}"></label><label>Status<select name="status"><option value="finished" ${!r||r.result_status==='finished'?'selected':''}>Im Ziel</option><option value="dnf" ${r?.result_status==='dnf'?'selected':''}>Nicht im Ziel (DNF)</option><option value="dq" ${r?.result_status==='dq'?'selected':''}>Disqualifiziert (DQ)</option></select></label>`,async f=>write('bkl_result_rows',{result_event_id:eventId,team_name:String(f.get('team')).trim(),raw_seconds:parse(f.get('raw')),penalty_seconds:parse(f.get('penalty')),bonus_seconds:parse(f.get('bonus')),result_status:f.get('status')},r?.id),r?async()=>{const {error}=await sb().from('bkl_result_rows').delete().eq('id',r.id);if(error)throw Error(error.message);}:null);}
const loginNotice='Bitte melde dich mit deinem BKL-Konto an, um die Rangliste zu sehen.';
let requestVersion=0;
async function open(){
 const host=$(adminMode?'bklResults991Admin':'bklResults990');if(!host)return;
 const version=++requestVersion;
 host.textContent='Ranglisten werden geladen …';
 try{
  master=false;
  if(!sb())throw Error('Supabase nicht verbunden');
  const {data:sessionData,error:sessionError}=await sb().auth.getSession();
  if(version!==requestVersion)return;
  if(sessionError)throw sessionError;
  if(!sessionData?.session?.user||sessionData.session.user.is_anonymous){host.textContent=loginNotice;return;}
  const {data}=await sb().rpc('is_master');
  if(version!==requestVersion)return;
  master=data===true;
  await reload();
  if(version===requestVersion)render();
 }catch(e){if(version===requestVersion)host.textContent='Ergebnisse konnten nicht geladen werden: '+e.message;}
}
function init(){const host=document.createElement('section');host.id='bklResults990';host.className='r990-wrap';host.setAttribute('aria-label','Ergebnisse und Rangliste');const page=document.createElement('section');page.id='results990Page';page.className='page';page.appendChild(host);document.body.appendChild(page);const admin=document.createElement('section');admin.id='bklResults991Admin';admin.className='r990-wrap admin-workspace hidden';document.querySelector('#adminPage')?.appendChild(admin);const d=document.createElement('dialog');d.id='r990dialog';document.body.appendChild(d);
sb()?.auth.onAuthStateChange((event,session)=>{
 if(event==='SIGNED_OUT'||!session){
  requestVersion++;master=false;
  host.textContent=loginNotice;admin.textContent='';
  if(d.open){d.close();d.replaceChildren();}
 }
});
// Delegierter Seitenwechsel, ohne andere Navigationsfunktionen zu ueberschreiben.
document.addEventListener('click',e=>{const b=e.target.closest('[data-page="results"]');if(!b)return;if(!window.BKLArchiveOpening)window.BKLArchiveResultsEventId=null;e.preventDefault();e.stopImmediatePropagation();if(typeof closeMenu==='function')closeMenu();document.querySelectorAll('.page').forEach(x=>x.classList.remove('active-page'));adminMode=false;page.classList.add('active-page');window.scrollTo(0,0);open();},true);
document.addEventListener('click',e=>{if(!e.target.closest('[data-admin-module="results991"]'))return;e.preventDefault();e.stopImmediatePropagation();if(typeof demoRole!=='undefined'&&demoRole!=='master'){alert('Nur Master-Admins dürfen Ergebnisse verwalten.');return;}adminMode=true;if(typeof closeAdminPanels==='function')closeAdminPanels();admin.classList.remove('hidden');admin.scrollIntoView({block:'start'});open();},true);
}
if(document.readyState==='loading')document.addEventListener('DOMContentLoaded',init);else init();
})();
