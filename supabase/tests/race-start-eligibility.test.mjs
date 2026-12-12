import {PGlite} from '@electric-sql/pglite';
import {readFile} from 'node:fs/promises';
import {runInNewContext} from 'node:vm';
import assert from 'node:assert/strict';

const db=new PGlite();
const id=n=>'62000000-0000-0000-0000-'+String(n).padStart(12,'0');
await db.exec(`
create schema auth;
create function auth.uid() returns uuid language sql stable as $$
 select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid
$$;
create function public.is_admin() returns boolean language sql as $$ select true $$;
create function public.bkl_race_auto_link(uuid) returns text language sql as $$ select 'linked'::text $$;
create table bkl_event_state(id uuid primary key);
create table events(id uuid primary key);
create table teams(id uuid primary key,event_id uuid,name text,status text,participation_confirmed_at timestamptz);
create table bkl_race_settings(event_id uuid primary key,teams_event_id uuid,
 start_mode text default 'mass',updated_at timestamptz);
create table bkl_race_groups(id uuid primary key default gen_random_uuid(),event_id uuid,name text,started_at timestamptz);
create table bkl_race_assignments(event_id uuid,team_id uuid,group_id uuid,primary key(event_id,team_id));
create table bkl_race_audit(event_id uuid,team_id uuid,actor_id uuid,action text,detail jsonb);
create table team_race_times(event_id uuid,team_id uuid,start_at timestamptz,
 provisional_finish_at timestamptz,finish_source text,manual_finish_by uuid,
 updated_at timestamptz,primary key(event_id,team_id));
select set_config('request.jwt.claim.sub','${id(1)}',false);
`);
await db.exec(await readFile(new URL('../setup/bkl-race-start-eligibility.sql',import.meta.url),'utf8'));

const sql=async(q,args=[]) => (await db.query(q,args)).rows;
const manage=async(e,action,mode=null,team=null,group=null,name=null) =>
  (await sql('select bkl_race_manage($1,$2,$3,$4,$5,$6) r',[id(e),action,mode,team,group,name]))[0].r;
for(const e of [100,200,300]){
  await sql('insert into bkl_event_state values($1)',[id(e)]);
  await sql('insert into events values($1)',[id(e+1)]);
  await sql('insert into bkl_race_settings(event_id,teams_event_id) values($1,$2)',[id(e),id(e+1)]);
  for(const [delta,status,confirmed] of [
    [10,'participation_confirmed',true],[11,'submitted',false],[12,'forming',true],
    [13,'participation_confirmed',false],[14,'payment_open',false],[15,'participation_confirmed',true]
  ]){
    await sql('insert into teams values($1,$2,$3,$4,case when $5::bool then now() else null end)',
      [id(e+delta),id(e+1),status,status,confirmed]);
  }
}
await sql("insert into team_race_times(event_id,team_id,start_at) values($1,$2,'2026-01-01T10:00:00Z')",[id(101),id(115)]);
assert.equal((await manage(100,'start')).changed,1);
assert.deepEqual((await sql('select team_id from team_race_times where event_id=$1 order by team_id',[id(101)])).map(t=>t.team_id),[id(110),id(115)]);
assert.equal(new Date((await sql('select start_at from team_race_times where team_id=$1',[id(115)]))[0].start_at).toISOString(),'2026-01-01T10:00:00.000Z');
await assert.rejects(manage(100,'start'),/Keine startberechtigten/);

await manage(200,'mode','group'); await manage(200,'add_group',null,null,null,'Probe');
const group=(await sql('select id from bkl_race_groups')).at(0).id;
await assert.rejects(manage(200,'assign',null,id(211),group),/nicht für den Start bestätigt/);
await manage(200,'distribute');
assert.deepEqual((await sql('select team_id from bkl_race_assignments order by team_id')).map(r=>r.team_id),[id(210),id(215)]);
await sql("update teams set status='submitted' where id=$1",[id(215)]); // eligibility can change after assignments
assert.equal((await manage(200,'start',null,null,group)).changed,1);
assert.deepEqual((await sql('select team_id from team_race_times where event_id=$1',[id(201)])).map(r=>r.team_id),[id(210)]);

await manage(300,'mode','individual');
for(const n of [311,312,313,314]) await assert.rejects(manage(300,'start',null,id(n)),/Keine startberechtigten/);
assert.equal((await manage(300,'start',null,id(310))).changed,1);
const result=(await sql('select bkl_race_admin_state($1) r',[id(300)]))[0].r;
assert.equal(result.teams.length,6);
assert.deepEqual(result.teams.filter(x=>x.start_eligible).map(x=>x.id).sort(),[id(310),id(315)]);
await db.close();

const render={innerHTML:'',querySelectorAll:()=>[]};
const panel={children:[],appendChild(){},scrollIntoView(){},classList:{remove(){}}};
const input={addEventListener(){}};
const mockDocument={readyState:'complete',
  getElementById:k=>({raceAdminPanel:panel,race987:render,r987mode:input,r987reload:input,r987mass:input}[k]),
  createElement:()=>render};
const mockWindow={bklSupabase:{rpc:async()=>({data:result})}};
const errors=[];
runInNewContext(await readFile(new URL('../../race-v0987.js',import.meta.url),'utf8'),{
  document:mockDocument,window:mockWindow,eventData:{_dbId:id(300)},
  alert:e=>errors.push(e),setInterval:()=>1,clearInterval(){}
});
async function open(){mockWindow.openRaceAdmin(); await new Promise(resolve=>setImmediate(resolve));}
await open();
assert.deepEqual(errors,[]);
assert.match(render.innerHTML,new RegExp('data-startteam="'+id(315)+'"'));
assert.doesNotMatch(render.innerHTML,new RegExp('data-startteam="'+id(311)+'"'));
assert.match(render.innerHTML,/Teilnahme noch nicht bestätigt/);
result.mode='mass';
await open();
assert.doesNotMatch(render.innerHTML,/<button[^>]+r987mass[^>]+disabled/);
result.teams=result.teams.filter(t=>!t.start_eligible);
await open();
assert.match(render.innerHTML,/<button[^>]+r987mass[^>]+disabled/);
console.log('Rennstart: Massen-, Gruppen- und Einzelstart, veraltete Zuteilung, unveränderte Startzeit und Oberfläche geprüft.');
