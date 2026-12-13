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
create table bkl_race_settings(event_id uuid primary key,teams_event_id uuid,start_mode text default 'mass');
create table teams(id uuid primary key,event_id uuid,status text,name text,participation_confirmed_at timestamptz);
create table team_race_times(event_id uuid,team_id uuid,start_at timestamptz not null,
 provisional_finish_at timestamptz,finish_confirmed_at timestamptz,finish_confirmed_by uuid,bonus_seconds int,
 finish_source text check(finish_source in ('qr','manual')),manual_finish_reason text,
 manual_finish_by uuid,updated_at timestamptz,primary key(event_id,team_id));
create table bkl_race_audit(event_id uuid,team_id uuid,actor_id uuid,action text,detail jsonb);
insert into profiles values (${q(1)},false),(${q(2)},false),(${q(3)},true),(${q(4)},false);
insert into bkl_event_state values (${q(10)},'{"status":"running"}'),
 (${q(11)},'{"status":"completed"}'),(${q(12)},'{"status":"running"}');
insert into bkl_race_settings(event_id,teams_event_id) values (${q(10)},${q(20)}),(${q(11)},${q(23)}),(${q(12)},${q(21)});
insert into teams(id,event_id,status) values (${q(30)},${q(20)},'participation_confirmed'),
 (${q(31)},${q(20)},'participation_confirmed'),(${q(32)},${q(20)},'participation_confirmed'),
 (${q(33)},${q(20)},'submitted'),(${q(34)},${q(20)},'participation_confirmed'),
 (${q(35)},${q(21)},'participation_confirmed');
insert into team_race_times(event_id,team_id,start_at,provisional_finish_at,finish_source)
values (${q(20)},${q(30)},'2025-05-24 13:15Z',null,null),
 (${q(20)},${q(31)},'2025-05-24 13:00Z','2025-05-24 14:02Z','qr'),
 (${q(20)},${q(33)},'2025-05-24 13:00Z',null,null),
 (${q(20)},${q(34)},'2025-05-24 13:00Z',null,null),
 (${q(21)},${q(35)},'2025-05-24 13:00Z',null,null);
update teams set name='Probe',participation_confirmed_at=case when status='participation_confirmed' then now() else null end;
create function public.bkl_race_auto_link(uuid) returns text language sql as $$ select 'linked'::text $$;
create table bkl_race_groups(id uuid,event_id uuid,name text,started_at timestamptz);
create table bkl_race_assignments(event_id uuid,team_id uuid,group_id uuid);
create table team_penalties(event_id uuid,team_id uuid,penalty_seconds int,removed_at timestamptz);
update team_race_times set bonus_seconds=42 where team_id=${q(31)};
update team_race_times set provisional_finish_at='2025-05-24 14:01:07.123456Z',finish_source='manual' where team_id=${q(30)};
insert into team_penalties values (${q(20)},${q(31)},15,null),(${q(20)},${q(31)},99,now()),(${q(21)},${q(31)},100,null);
set timezone to 'America/Los_Angeles';
`);
await db.exec(await readFile(new URL('../setup/bkl-race-finish-review.sql',import.meta.url),'utf8'));
async function as(user,sql,params,role='authenticated'){
  await db.exec(`set role ${role};select set_config('request.jwt.claim.sub',${user?q(user):"''"},false);`);
  try{return (await db.query(sql,params)).rows[0].r;}
  finally{await db.exec('reset role');}
}
function verify(user,event,team,finish='2025-05-24T14:02:00Z',role='authenticated'){
  return as(user,'select bkl_race_confirm_finish($1,$2,$3) r',[id(event),id(team),finish],role);
}
await assert.rejects(verify(null,10,31,undefined,'anon'),/permission denied/);
for(const who of [3,4]) await assert.rejects(verify(who,10,31),/Nur freigeschaltete/);
await assert.rejects(verify(1,11,31),/läuft nicht/);
await assert.rejects(verify(1,12,31),/nicht als bestätigt/);
await assert.rejects(verify(1,10,33),/nicht als bestätigt/);
await assert.rejects(verify(1,10,34),/Keine gültige Zielzeit/);
await assert.rejects(verify(1,10,31,'2025-05-24T14:02:01Z'),/erneut prüfen/);
const state=()=>as(1,'select bkl_race_admin_state($1) r',[id(10)]);
const before=await state();
assert.equal(before.race_running,true);
const a=before.teams.find(t=>t.id===id(31));
assert.equal(a.active_penalty_seconds,15); assert.equal(a.bonus_seconds,42);
assert.equal(a.confirmed_at,null); assert.equal(a.finish_source,'qr');
const saved=await verify(1,10,31);
assert.equal(saved.already_confirmed,false);
const retried=await verify(2,10,31);
assert.equal(retried.already_confirmed,true); assert.equal(retried.confirmed_at,saved.confirmed_at);
assert.equal((await verify(2,10,30,'2025-05-24T14:01:07.123456Z')).ok,true);
const data=(await db.query("select finish_confirmed_by,provisional_finish_at='2025-05-24T14:01:07.123456Z'::timestamptz as unchanged from team_race_times where team_id=$1",[id(30)])).rows[0];
assert.deepEqual(data,{finish_confirmed_by:id(2),unchanged:true});
const audit=(await db.query('select actor_id,action,detail from bkl_race_audit order by team_id')).rows;
assert.deepEqual(audit.map(x=>[x.actor_id,x.action,x.detail.source]),[[id(2),'finish_confirmed','manual'],[id(1),'finish_confirmed','qr']]);
const after=await state(); assert.equal(after.teams.find(t=>t.id===id(31)).confirmed_at,saved.confirmed_at);
await db.close();

const reviewButton={dataset:{reviewteam:id(31)},disabled:false};
const render={innerHTML:'',querySelectorAll:s=>s==='[data-reviewteam]'&&render.innerHTML.includes('data-reviewteam=')?[reviewButton]:[]};
const panel={children:[],appendChild(){},scrollIntoView(){},classList:{remove(){}}};
const input={addEventListener(){}};
const mockDocument={readyState:'complete',
  getElementById:k=>({raceAdminPanel:panel,race987:render,r987mode:input,r987reload:input,r987mass:input}[k]),
  createElement:()=>render};
const calls=[], errors=[];
let confirmed=false;
const mockWindow={bklSupabase:{rpc:async(name,args)=>{
  calls.push({name,args});
  if(name==='bkl_race_admin_state')return {data:confirmed?after:before};
  confirmed=true;return {data:saved};
}}};
const {runInNewContext}=await import('node:vm');
runInNewContext(await readFile(new URL('../../race-v0987.js',import.meta.url),'utf8'),{
  document:mockDocument,window:mockWindow,eventData:{_dbId:id(10)},
  confirm:()=>true,alert:e=>errors.push(e),setInterval:()=>1,clearInterval(){}
});
mockWindow.openRaceAdmin(); await new Promise(resolve=>setImmediate(resolve));
assert.match(render.innerHTML,/QR-Zielzeit · Strafzeit 00:00:15 · Bonus 00:00:42/);
assert.match(render.innerHTML,/ZIELEINLAUF BESTÄTIGEN/);
await reviewButton.onclick();
assert.deepEqual(errors,[]);
assert.equal(calls[1].name,'bkl_race_confirm_finish');
assert.equal(calls[1].args.p_recorded_finish,a.finished_at);
assert.match(render.innerHTML,/Zieleinlauf bestätigt/);
assert.doesNotMatch(render.innerHTML,/data-reviewteam=/);
console.log('Zielprüfung: feste QR-/manuelle Zeit, Rollen, gespeicherte Prüfung, Bonus/aktive Strafen, kein Doppel-Audit und UI geprüft.');
