import {PGlite} from '@electric-sql/pglite';
import {readFile} from 'node:fs/promises';
import {runInNewContext} from 'node:vm';
import assert from 'node:assert/strict';

const db=new PGlite();
const id=n=>'62000000-0000-0000-0000-'+String(n).padStart(12,'0');
await db.exec(`
create role anon;
create role authenticated;
create schema auth;
create function auth.uid() returns uuid language sql stable as $$
 select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid
$$;
create function public.is_admin() returns boolean language sql as $$ select true $$;
create function public.bkl_race_auto_link(uuid) returns text language sql as $$ select 'linked'::text $$;
create table bkl_event_state(id uuid primary key,app_data jsonb,updated_at timestamptz);
create table profiles(id uuid primary key,account_locked bool);
create table team_penalties(event_id uuid,team_id uuid,penalty_seconds int,removed_at timestamptz);
create table events(id uuid primary key);
create table teams(id uuid primary key,event_id uuid,name text,status text,participation_confirmed_at timestamptz);
create table bkl_race_settings(event_id uuid primary key,teams_event_id uuid,
 start_mode text default 'mass',updated_at timestamptz);
create table bkl_race_groups(id uuid primary key default gen_random_uuid(),event_id uuid,name text,started_at timestamptz);
create table bkl_race_assignments(event_id uuid,team_id uuid,group_id uuid,primary key(event_id,team_id));
create table bkl_race_audit(event_id uuid,team_id uuid,actor_id uuid,action text,detail jsonb);
create table team_race_times(event_id uuid,team_id uuid,start_at timestamptz,
 provisional_finish_at timestamptz,finish_confirmed_at timestamptz,bonus_seconds int,finish_source text,manual_finish_by uuid,
 updated_at timestamptz,primary key(event_id,team_id));
create table team_members(team_id uuid,user_id uuid,status text,removed_at timestamptz);
create table bkl_qr_tokens(event_id uuid,token text,kind text,ref_id text,active bool,sequence_no int,prerequisite_ref_id text);
create table bonus_quizzes(bonus_station_id uuid);
create table bonus_stations(id uuid,event_id uuid,prerequisite_checkpoint_id uuid,bonus_seconds int,is_active bool);
create table bkl_qr_scans(event_id uuid,token text,user_id uuid,team_id uuid,kind text,ref_id text,scanned_at timestamptz,accepted bool,message text);
select set_config('request.jwt.claim.sub','${id(1)}',false);
`);
await db.exec(await readFile(new URL('../setup/bkl-race-lifecycle.sql',import.meta.url),'utf8'));
// Optional integration run against the exact hosted scan routine in a synthetic database.
const scannerSource=process.env.BKL_SCAN_FIXTURE;
if(scannerSource)await db.exec(await readFile(scannerSource,'utf8'));
const sql=async(q,args=[]) => (await db.query(q,args)).rows;
const manage=async(e,action,mode=null,team=null,group=null,name=null) =>
  (await sql('select bkl_race_manage($1,$2,$3,$4,$5,$6) r',[id(e),action,mode,team,group,name]))[0].r;
const admin=async(e)=>(await sql('select bkl_race_admin_state($1) r',[id(e)]))[0].r;
const event=async(e)=>(await sql('select app_data from bkl_event_state where id=$1',[id(e)]))[0].app_data;
const scan=async()=>(await sql("select * from bkl_process_scan('test-checkpoint-token')"))[0];
const summer={status:'registration-closed',date:'2027-05-22',startTime:'16:00',type:'regular'};
await sql("set time zone 'America/Los_Angeles'");
const reason=async(local,t)=>(await sql('select bkl_race_start_reason($1,$2) r',[local,t]))[0].r;
assert.match(await reason(summer,'2027-05-22 13:29:59.999Z'),/30 Minuten/);
assert.equal(await reason(summer,'2027-05-22 13:30:00Z'),null);
assert.equal(await reason({...summer,date:'2027-01-22'},'2027-01-22 14:30:00Z'),null);
assert.match(await reason({...summer, status:'completed'},'2027-05-22 16:00:00Z'),/veröffentlicht/);
for(const [e,data] of [
 [100,{...summer,date:'2099-12-01'}],[200,{...summer,date:'2025-05-24'}],
 [300,{...summer,date:'2025-05-24'}],[400,{...summer,date:'2025-05-24',status:'completed'}]
]){
 await sql('insert into bkl_event_state(id,app_data) values($1,$2)',[id(e),data]);
 await sql('insert into events values($1)',[id(e)]);
 await sql('insert into bkl_race_settings(event_id,teams_event_id) values($1,$1)',[id(e)]);
}
for(const [t,e,status] of [[110,100,'participation_confirmed'],[210,200,'participation_confirmed'],
 [211,200,'submitted'],[212,200,'participation_confirmed'],[410,400,'participation_confirmed']]){
 await sql("insert into teams values($1,$2,'Synthetisches Team',$3,case when $3='participation_confirmed' then now() else null end)",[id(t),id(e),status]);
}
await assert.rejects(manage(100,'start'),/30 Minuten/);
assert.equal((await event(100)).status,'registration-closed');
await assert.rejects(manage(300,'start'),/Keine startberechtigten/);
assert.equal((await event(300)).status,'registration-closed');
await assert.rejects(manage(400,'start'),/veröffentlicht/);
assert.equal((await sql('select count(*)::int n from team_race_times'))[0].n,0);
await manage(200,'mode','individual');
assert.equal((await admin(200)).start_block_reason,null);
assert.match((await admin(100)).start_block_reason,/30 Minuten/);
assert.equal((await admin(200)).race_running,false);
if(scannerSource){
  await sql("insert into team_members values($1,$2,'active',null)",[id(210),id(1)]);
  await sql("insert into bkl_qr_tokens(event_id,token,kind,ref_id,active,sequence_no) values($1,'test-checkpoint-token','checkpoint','cp1',true,1)",[id(200)]);
  assert.match((await scan()).message,/läuft nicht/);
}
await assert.rejects(manage(200,'start',null,id(211)),/Keine startberechtigten/);
const a=await manage(200,'start',null,id(210));
const first=await event(200);
assert.equal(first.status,'running');
assert.equal(first.actualStart,a.at);
assert.equal((await admin(200)).race_running,true);
if(scannerSource) assert.equal((await scan()).accepted,true);
assert.equal((await manage(200,'start',null,id(212))).changed,1);
assert.equal((await event(200)).actualStart,first.actualStart);
assert.equal((await sql('select count(*)::int n from team_race_times'))[0].n,2);
await db.close();
console.log('Startfenster: Berliner Sommer/Winterzeit, atomarer Start, unveränderte Erstzeit; Scan-Integration '+(scannerSource?'bestanden':'nicht ausgewählt'));
