import {PGlite} from '@electric-sql/pglite';
import {readFile} from 'node:fs/promises';
import assert from 'node:assert/strict';
const db=new PGlite();
const id=n=>'62000000-0000-0000-0000-'+String(n).padStart(12,'0');
const q=n=>"'"+id(n)+"'";
await db.exec(`
create role anon;
create role authenticated;
create schema auth;
create function auth.uid() returns uuid language sql stable as $$
 select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid
$$;
create function public.is_admin() returns boolean language sql as $$
select auth.uid() in (${q(1)},${q(2)},${q(3)})
$$;
create table profiles(id uuid primary key,account_locked bool);
create table bkl_event_state(id uuid primary key,app_data jsonb);
create table bkl_race_settings(event_id uuid primary key,teams_event_id uuid);
create table teams(id uuid primary key,event_id uuid,status text);
create table team_race_times(event_id uuid,team_id uuid,start_at timestamptz not null,
 provisional_finish_at timestamptz,finish_confirmed_at timestamptz,
 finish_source text check(finish_source in ('qr','manual')),manual_finish_reason text,
 manual_finish_by uuid,updated_at timestamptz,primary key(event_id,team_id));
create table bkl_race_audit(event_id uuid,team_id uuid,actor_id uuid,action text,detail jsonb);
insert into profiles values (${q(1)},false),(${q(2)},false),(${q(3)},true),(${q(4)},false);
insert into bkl_event_state values (${q(10)},'{"status":"running"}'),
 (${q(11)},'{"status":"completed"}'),(${q(12)},'{"status":"running"}');
insert into bkl_race_settings values (${q(10)},${q(20)}),(${q(11)},${q(20)}),(${q(12)},${q(21)});
insert into teams values (${q(30)},${q(20)},'participation_confirmed'),
 (${q(31)},${q(20)},'participation_confirmed'),(${q(32)},${q(20)},'participation_confirmed'),
 (${q(33)},${q(20)},'submitted'),(${q(34)},${q(20)},'participation_confirmed'),
 (${q(35)},${q(21)},'participation_confirmed');
insert into team_race_times(event_id,team_id,start_at,provisional_finish_at,finish_source)
values (${q(20)},${q(30)},'2025-05-24 13:15Z',null,null),
 (${q(20)},${q(31)},'2025-05-24 13:00Z','2025-05-24 14:02Z','qr'),
 (${q(20)},${q(33)},'2025-05-24 13:00Z',null,null),
 (${q(20)},${q(34)},'2025-05-24 13:00Z',null,null),
 (${q(21)},${q(35)},'2025-05-24 13:00Z',null,null);
set timezone to 'America/Los_Angeles';
`);
await db.exec(await readFile(new URL('../setup/bkl-manual-finish.sql',import.meta.url),'utf8'));
async function finish(user,event,team,reason='Ausfall',time='2025-05-24T16:01:07',role='authenticated'){
  await db.exec(`set role ${role};select set_config('request.jwt.claim.sub',${user?q(user):"''"},false);`);
  try{return (await db.query('select public.bkl_race_manual_finish($1,$2,$3,$4) as r',[id(event),id(team),reason,time])).rows[0].r;}
  finally{await db.exec('reset role');}
}
await assert.rejects(finish(null,10,30,'Ausfall',null,'anon'),/permission denied/);
await assert.rejects(finish(4,10,30),/Nur freigeschaltete/);
await assert.rejects(finish(3,10,30),/Nur freigeschaltete/);
await assert.rejects(finish(1,11,30),/läuft nicht/);
await assert.rejects(finish(1,12,30),/nicht als bestätigt/);
await assert.rejects(finish(1,10,33),/nicht als bestätigt/);
await assert.rejects(finish(1,10,30,' \t\n '),/Begründung/);
await assert.rejects(finish(1,10,30,'a'.repeat(501)),/Begründung/);
await assert.rejects(finish(1,10,30,'Ausfall','2080-01-01T00:00:00'),/Zukunft/);
await assert.rejects(finish(1,10,30,'Ausfall','2025-05-24T15:00:00'),/vor dem Start/);
await assert.rejects(finish(1,10,30,'Ausfall','2025-03-30T02:30:00'),/Zeitumstellung/);
await assert.rejects(finish(1,10,30,'Ausfall','2025-10-26T02:30:00'),/Zeitumstellung/);
await assert.rejects(finish(1,10,32),/nicht gestartet/);
await assert.rejects(finish(1,10,31),/bereits vorhanden/);
const saved=await finish(1,10,30,'  Netz ausgefallen  ');
assert.equal(new Date(saved.finish_at).toISOString(),'2025-05-24T14:01:07.000Z');
await assert.rejects(finish(2,10,30),/bereits vorhanden/);
assert.equal((await finish(2,10,34,'Am Ziel erfasst',null)).ok,true);
const {rows}=await db.query('select * from bkl_race_audit order by team_id');
assert.equal(rows.length,2);
assert.equal(rows[0].actor_id,id(1));
assert.equal(rows[0].action,'manual_finish');
assert.equal(rows[0].detail.reason,'Netz ausgefallen');
assert.equal(rows[1].actor_id,id(2));
const qr=await db.query('select finish_source from team_race_times where team_id=$1',[id(31)]);
assert.equal(qr.rows[0].finish_source,'qr');
await db.close();
console.log('Manuelle Zielzeit: Rollen, Zeitgrenzen, Berliner Zeit, Duplikat- und QR-Schutz, Audit bestanden.');

// Exercise the active admin script, including the payload and refresh on success.
// The synthetic DOM/RPC isolate this from the live event and production accounts.
const {runInNewContext}=await import('node:vm');
const calls=[];
const button={disabled:false};
const form={elements:{reason:{value:'   '},finish:{value:'2025-05-24T16:01:07'}},
  dataset:{finishteam:id(30)},querySelector:()=>button};
const render={innerHTML:'',querySelectorAll:s=>s==='[data-finishteam]'?[form]:[]};
const panel={children:[],appendChild(){},scrollIntoView(){},classList:{remove(){}}};
const input={};
const mockDocument={readyState:'complete',
  getElementById:k=>({raceAdminPanel:panel,race987:render,r987mode:input,r987reload:input}[k]),
  createElement:()=>render};
const mockWindow={bklSupabase:{rpc:async(name,args)=>{
  calls.push({name,args});
  if(name==='bkl_race_admin_state')return {data:{teams:[{id:id(30),name:'Probe',start_eligible:true,
    started_at:'2025-05-24T13:15:00Z',
    finished_at:calls.length===1?null:'2025-05-24T14:01:07Z'}]}};
  return {data:{ok:true}};
}}};
const alerts=[];
runInNewContext(await readFile(new URL('../../race-v0987.js',import.meta.url),'utf8'),{
  document:mockDocument,window:mockWindow,eventData:{_dbId:id(10)},
  confirm:()=>true,alert:s=>alerts.push(s),setInterval:()=>1,clearInterval(){}
});
mockWindow.openRaceAdmin();
await new Promise(r=>setImmediate(r));
assert.match(render.innerHTML,/type="datetime-local"/);
await form.onsubmit({preventDefault(){}});
assert.match(alerts[0],/Begründung/);
assert.equal(calls.length,1);
form.elements.reason.value='  Kein Netz  ';
await form.onsubmit({preventDefault(){}});
assert.equal(calls[1].name,'bkl_race_manual_finish');
assert.deepEqual({...calls[1].args},{p_event_id:id(10),p_team_id:id(30),
  p_reason:'Kein Netz',p_local_finish:'2025-05-24T16:01:07'});
assert.equal(calls[2].name,'bkl_race_admin_state');
assert.match(render.innerHTML,/Ziel 16:01:07/);
assert.doesNotMatch(render.innerHTML,/data-finishteam/);
console.log('Aktives Rennmodul: Pflichtgrund, RPC-Felder und Aktualisierung mit Ortszeit geprüft.');
