import {PGlite} from '@electric-sql/pglite';
import {readFile} from 'node:fs/promises';
import assert from 'node:assert/strict';
const db=new PGlite();
const id=n=>'10000000-0000-0000-0000-'+String(n).padStart(12,'0');
const q=n=>"'"+id(n)+"'";
await db.exec(`
create role anon;
create role authenticated;
create schema auth;
create function auth.uid() returns uuid language sql stable as $$
 select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid
$$;
create table profiles(id uuid primary key,alias text,first_name text,email text,account_locked bool);
create table bkl_event_state(id uuid primary key,app_data jsonb);
create table bkl_race_settings(event_id uuid primary key,teams_event_id uuid);
create table teams(id uuid primary key,event_id uuid,name text,status text,captain_id uuid);
create table team_members(id uuid default gen_random_uuid(),team_id uuid,event_id uuid,
 user_id uuid,status text,removed_at timestamptz,created_at timestamptz default now());
create table bkl_participant_consents(event_id uuid,user_id uuid,terms_accepted bool,rules_accepted bool,risks_accepted bool,accuracy_confirmed bool);
insert into profiles values
 (${q(1)},'Kapitän','Privat','private@example.invalid',false),(${q(2)},'Mitglied','Privat','private@example.invalid',false),
 (${q(3)},'Anfrage',null,null,false),(${q(4)},'Nicht im Team',null,null,false),
 (${q(5)},'Gesperrt',null,null,true),(${q(6)},'Entfernt',null,null,false),(${q(7)},'Andere Ausgabe',null,null,false);
insert into bkl_event_state values
 (${q(10)},'{"status":"registration-closed"}'),
 (${q(11)},'{"status":"registration-open","type":"test"}'),
 (${q(12)},'{"status":"running"}');
insert into bkl_race_settings values (${q(10)},${q(13)});
insert into teams values
 (${q(20)},${q(13)},'Eigenes Team','submitted',${q(1)}),
 (${q(21)},${q(11)},'Testteam','forming',${q(1)}),
 (${q(22)},${q(12)},'Andere Ausgabe','participation_confirmed',${q(7)});
insert into team_members(team_id,event_id,user_id,status,removed_at) values
 (${q(20)},${q(13)},${q(1)},'active',null),(${q(20)},${q(13)},${q(2)},'active',null),
 (${q(20)},${q(13)},${q(3)},'requested',null),(${q(20)},${q(13)},${q(5)},'invited',null),
 (${q(20)},${q(13)},${q(6)},'active',now()),
 (${q(21)},${q(11)},${q(1)},'active',null),(${q(22)},${q(12)},${q(7)},'active',null);
insert into bkl_participant_consents values (${q(10)},${q(1)},true,true,true,true),(${q(10)},${q(2)},true,true,false,true);
`);
await db.exec(await readFile(new URL('../setup/bkl-team-overview.sql',import.meta.url),'utf8'));
async function view(user,event,role='authenticated'){
  await db.exec(`set role ${role};select set_config('request.jwt.claim.sub',${user?q(user):"''"},false);`);
  try{return (await db.query('select public.bkl_my_team_overview($1) as data',[id(event)])).rows[0].data.team;}
  finally{await db.exec('reset role');}
}
const captain=await view(1,10);
assert.equal(captain.status,'submitted');
assert.deepEqual(captain.members.map(x=>[x.alias,x.ready]),[['Kapitän',true],['Anfrage',null],['Gesperrt',null],['Mitglied',false]]);
assert.ok(!JSON.stringify(captain).includes('private@example.invalid')&&!JSON.stringify(captain).includes('Privat')&&!JSON.stringify(captain).includes('Entfernt'));
const active=await view(2,10);
assert.equal(active.captain_id,null);
assert.deepEqual(active.members.map(x=>[x.alias,x.ready]),[['Kapitän',null],['Mitglied',null]]);
assert.deepEqual((await view(3,10)).members,[]);
for(const [user,event] of [[4,10],[5,10],[6,10],[1,11],[1,12],[0,10]])assert.equal(await view(user,event),null);
await assert.rejects(()=>view(1,10,'anon'),/permission denied/);
await db.close();
console.log('Teamübersicht: Rollen, Status, Datenschutz und Veranstaltungsgrenzen geprüft');
const app=await readFile(new URL('../../app.js',import.meta.url),'utf8');
const {runInNewContext}=await import('node:vm');
const start=app.indexOf('const bklTeamStatusLabels='),end=app.indexOf('async function loadBklOwnTeam',start);
assert.ok(start>=0&&end>start);
const viewHtml=runInNewContext(app.slice(start,end)+'bklTeamRosterHtml', {
  escapeHtml:s=>String(s).replace(/[&<>"]/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;'}[c]))
});
assert.match(viewHtml([{alias:'<team>',self:true,status:'active',ready:false}]),/&lt;team&gt;.*Du.*Bestätigungen ausstehend/);
assert.match(viewHtml([]),/erst nach dem Beitritt/);
assert.equal(viewHtml(undefined),'');
