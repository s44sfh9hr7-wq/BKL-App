import {PGlite} from '@electric-sql/pglite';
import {readFile} from 'node:fs/promises';
import assert from 'node:assert/strict';
const db=new PGlite(),id=i=>'76820000-0000-0000-0000-'+String(i).padStart(12,'0'),q=i=>"'"+id(i)+"'";
await db.exec(`
create role anon;
create role authenticated;
create schema auth;
create function auth.uid() returns uuid language sql stable as $$
select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid $$;
create table auth.users(id uuid primary key,email_confirmed_at timestamptz);
create table public.profiles(id uuid primary key,alias text,date_of_birth date,account_locked bool);
create table public.admin_memberships(user_id uuid,status text,admin_role text);
create function public.is_admin() returns boolean language sql stable as $$
 select exists (select 1 from public.admin_memberships where user_id=auth.uid() and status='active') $$;
create table public.bkl_event_state(id uuid primary key,app_data jsonb);
create table public.bkl_race_settings(event_id uuid primary key,teams_event_id uuid);
create table public.events(id uuid primary key);
create table public.teams(id uuid primary key default gen_random_uuid(),event_id uuid,name text, captain_id uuid,
 status text,submitted_at timestamptz,updated_at timestamptz);
create table public.team_members(team_id uuid,event_id uuid,user_id uuid,status text,is_captain bool,
 joined_at timestamptz,removed_at timestamptz,created_at timestamptz default now(),primary key(team_id,user_id));
create table public.bkl_participant_consents(event_id uuid,user_id uuid,terms_accepted bool,rules_accepted bool,
 risks_accepted bool,accuracy_confirmed bool,photo_consent bool,accepted_at timestamptz default now(),primary key(event_id,user_id));
insert into public.bkl_event_state values
 (${q(10)},'{"status":"published","date":"2027-05-22","regOpen":"2020-12-25T00:00","regClose":"2080-01-01T00:00","teamLimit":2}'),
 (${q(11)},'{"status":"registration-closed","date":"2027-05-22","regOpen":"2020-01-01T00:00","teamLimit":2}'),
 (${q(12)},'{"status":"published","type":"test","date":"2027-05-22","regOpen":"2020-01-01T00:00","teamLimit":2}');
insert into public.events values (${q(20)}),(${q(21)});
insert into public.bkl_race_settings values (${q(10)},${q(20)}),(${q(11)},${q(21)});
insert into public.profiles values (${q(1)},'A','2000-01-01',false),(${q(2)},'B','2000-01-01',false),(${q(3)},'C','2000-01-01',false),(${q(4)},'D','2000-01-01',false),(${q(5)},'E','2000-01-01',false);
insert into auth.users select id,now() from public.profiles;
insert into public.teams(id,event_id,name,captain_id,status) values
 (${q(30)},${q(20)},'Runners',${q(1)},'forming'),(${q(31)},${q(20)},'Paid',${q(3)},'participation_confirmed'),
 (${q(32)},${q(21)},'Other event',${q(4)},'forming');
insert into public.team_members(team_id,event_id,user_id,status,is_captain) values
 (${q(30)},${q(20)},${q(1)},'active',true),(${q(32)},${q(21)},${q(4)},'active',true);
`);
await db.exec(await readFile(new URL('../setup/bkl-registration-window.sql',import.meta.url),'utf8'));
const state=(data,at)=>db.query('select bkl_registration_internal.effective_status($1::jsonb,$2,$3) as s',[JSON.stringify(data),id(20),at]).then(r=>r.rows[0].s);
const sched={status:'published',regOpen:'2026-12-25T00:00',regClose:'2027-01-01T00:00',teamLimit:10};
assert.equal(await state(sched,'2026-12-24T22:59:59Z'),'published');
assert.equal(await state(sched,'2026-12-24T23:00:00Z'),'registration-open');
assert.equal(await state(sched,'2026-12-31T23:00:00Z'),'registration-closed');
assert.equal(await state({...sched,status:'registration-closed'},'2026-12-25T10:00:00Z'),'registration-closed');
assert.equal(await state({...sched,regOpen:'2026-10-25T02:30'},'2026-12-25T10:00:00Z'),'registration-closed');
assert.equal(await state({...sched,regOpen:'2026-03-29T02:30'},'2026-12-25T10:00:00Z'),'registration-closed');
async function act(user,verb,team=null,event=10,name=null){
 await db.exec(`select set_config('request.jwt.claim.sub','${id(user)}',false);`);
 return (await db.query('select public.bkl_team_action($1,$2,$3,$4) as a',[id(event),verb,team?id(team):null,name])).rows[0].a;
}
await assert.rejects(act(1,'submit',30),/zwei bis vier/);
await assert.rejects(act(1,'submit',32),/Team nicht gefunden/);
await assert.rejects(act(4,'create',null,11,'Not allowed'),/nicht geöffnet/);
await db.exec(`insert into public.team_members(team_id,event_id,user_id,status,is_captain)
 values (${q(30)},${q(20)},${q(2)},'active',false);
 insert into public.bkl_participant_consents(event_id,user_id,terms_accepted,rules_accepted,risks_accepted,accuracy_confirmed)
 values (${q(10)},${q(1)},true,true,true,true);`);
await assert.rejects(act(1,'submit',30),/Nicht alle Mitglieder/);
assert.deepEqual((await act(4,'search')).teams.map(t=>t.name),['Runners']);
await db.exec(`insert into public.bkl_participant_consents(event_id,user_id,terms_accepted,rules_accepted,risks_accepted,accuracy_confirmed)
 values (${q(10)},${q(2)},true,true,true,true);`);
assert.equal((await act(1,'submit',30)).ok,true);
assert.equal((await db.query('select public.bkl_registration_status($1) as status',[id(10)])).rows[0].status,'registration-closed');
await assert.rejects(db.exec(`update public.bkl_event_state set app_data=jsonb_set(app_data,'{teamLimit}','1') where id=${q(10)}`),/bereits angemeldeter Teams/);
await db.exec(`update public.bkl_event_state set app_data=jsonb_set(app_data,'{teamLimit}','3') where id=${q(10)}`);
assert.equal((await db.query('select public.bkl_registration_status($1) as status',[id(10)])).rows[0].status,'registration-open');
assert.equal((await db.query('select public.bkl_registration_status($1) as status',[id(12)])).rows[0].status,null);
await db.close();
console.log('Anmeldung: Polcher Mitternacht, Fristen, manuelle Sperre, Kapazität und Einreichen geprüft.');

// Inspect the same runtime helper used on both public pages.
const {runInNewContext}=await import('node:vm');
const app=await readFile(new URL('../../app.js',import.meta.url),'utf8');
const at=app.indexOf('async function updatePublicRegistration'),end=app.indexOf('function renderPublicEventUI()',at);
assert.ok(at>=0&&end>at);
function element(){return {hidden:null,classList:{toggle(_,v){this.owner.hidden=v;}},textContent:''};}
const detail=element(),home=element(),status=element();
for(const e of [detail,home,status])e.classList.owner=e;
const ev={_dbId:id(10),status:'published'};
let result='published',error=null;
const check=runInNewContext(app.slice(at,end)+'updatePublicRegistration',{
  publicEvent:()=>ev,$:name=>({detailEventActions:detail,detailEventStatus:status}[name]),
  document:{querySelector:()=>home},statusLabel:x=>x,
  window:{bklSupabase:{rpc:async(name,params)=>{
    assert.equal(name,'bkl_registration_status');assert.equal(params.p_event_id,id(10));
    return {data:result,error};
  }}}
});
await check();assert.equal(detail.hidden,true);assert.equal(home.hidden,true);
result='registration-open';await check();assert.equal(detail.hidden,false);assert.equal(home.hidden,false);
result='registration-closed';await check();assert.equal(detail.hidden,true);assert.equal(home.hidden,true);
error=new Error('offline');await check();assert.equal(detail.hidden,true);assert.equal(home.hidden,true);
console.log('Beide Anmelde-Schaltflächen folgen dem Status der Datenbank.');
