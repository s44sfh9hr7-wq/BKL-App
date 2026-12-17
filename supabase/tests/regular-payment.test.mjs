import {PGlite} from '@electric-sql/pglite';
import {readFile} from 'node:fs/promises';
import assert from 'node:assert/strict';
const db=new PGlite();
const sql=(s)=>db.exec(s);
const counts=async()=> (await db.query("select (select count(*)::int from public.payments) as payments,(select count(*)::int from bkl_mail_internal.outbox) as queued,(select count(*)::int from public.participation_approvals) as approvals")).rows[0];
const uid=(n)=>'00000000-0000-0000-0000-'+String(n).padStart(12,'0');
const A=uid(1), U=uid(2), V=uid(3), W=uid(4), E=uid(10), LINK=uid(11), T=uid(20), T2=uid(21), E2=uid(12);
const q=(v)=>"'"+v+"'";
await sql(`
create role anon;
create role authenticated;
create role service_role bypassrls;
create schema auth;
grant usage on schema auth to authenticated;
create function auth.uid() returns uuid language sql stable as $$select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid$$;
create table auth.users(id uuid primary key,email text,email_confirmed_at timestamptz,is_anonymous boolean default false);
create table public.profiles(id uuid primary key,account_locked boolean);
create table public.events(id uuid primary key);
create table public.bkl_event_state(id uuid primary key,app_data jsonb);
create table public.bkl_race_settings(event_id uuid primary key,teams_event_id uuid);
create type public.payment_method as enum ('cash','paypal');
create type public.team_status as enum ('forming','submitted','payment_open','payment_confirmed','participation_confirmed','review_required','withdrawn');
create table public.teams(id uuid primary key,event_id uuid not null references events(id),name text,status team_status,
  payment_confirmed_at timestamptz,participation_confirmed_at timestamptz,updated_at timestamptz);
create table public.team_members(team_id uuid,event_id uuid,user_id uuid,status text,removed_at timestamptz);
create table public.bkl_participant_consents(event_id uuid,user_id uuid,terms_accepted bool,rules_accepted bool,risks_accepted bool,accuracy_confirmed bool);
create table public.payments(id uuid default gen_random_uuid() primary key,event_id uuid,team_id uuid,payment_method payment_method,
 expected_amount numeric,paid_amount numeric,confirmed_by uuid,confirmed_at timestamptz,created_at timestamptz default now());
create table public.participation_approvals(event_id uuid,team_id uuid,approved_by uuid,approved_at timestamptz,
 confirmation_email_sent_at timestamptz,unique (event_id,team_id));
create table public.email_log(user_id uuid,event_id uuid,notification_type text,recipient_email text,subject text,
 delivery_status text,provider_message_id text,sent_at timestamptz);
create function public.is_admin() returns boolean language sql stable as $$select auth.uid()=${q(A)}::uuid$$;
insert into auth.users(id,email,email_confirmed_at) values(${q(A)},'orga@example.invalid',now()),(${q(U)},'u@example.invalid',now()),
  (${q(V)},'v@example.invalid',now()),(${q(W)},'invite@example.invalid',now());
insert into public.profiles values(${q(A)},false),(${q(U)},false),(${q(V)},false),(${q(W)},false);
insert into public.events values(${q(LINK)}),(${q(E2)});
insert into public.bkl_event_state values
 (${q(E)},'{"name":"BKL Testfixture","fee":7.5,"feeMode":"person","status":"registration-open","type":"regular"}'),
 (${q(E2)},'{"name":"BKL zweite Fixture","fee":9.99,"feeMode":"team","status":"registration-closed","type":"regular"}');
insert into public.bkl_race_settings values(${q(E)},${q(LINK)});
insert into public.teams(id,event_id,name,status) values
  (${q(T)},${q(LINK)},'Testteam','submitted'),(${q(T2)},${q(E2)},'Teamtarif','submitted');
insert into public.team_members values(${q(T)},${q(LINK)},${q(U)},'active',null),(${q(T)},${q(LINK)},${q(V)},'active',null),
  (${q(T)},${q(LINK)},${q(W)},'invited',null),(${q(T2)},${q(E2)},${q(U)},'active',null),(${q(T2)},${q(E2)},${q(V)},'active',null);
insert into public.bkl_participant_consents values (${q(E)},${q(U)},true,true,true,true),
  (${q(E2)},${q(U)},true,true,true,true),(${q(E2)},${q(V)},true,true,true,true);
`);
await sql(await readFile(new URL('./fixtures/payment-base.sql',import.meta.url),'utf8'));
await sql('alter table bkl_mail_internal.outbox add column rehearsal boolean default false not null');
await sql(await readFile(new URL('../migrations/20261217090546_bkl_regular_payment_inactive.sql',import.meta.url),'utf8'));
const as=async (role, user='',call)=>{await sql("set role "+role+"; select set_config('request.jwt.claim.sub',"+q(user)+",false);");try{return await call();}finally{await sql("reset role");}};
const book=(e,t,amt,request,user=A)=>as('authenticated',user,async()=>{
  // SQL parameters are intentionally bound rather than concatenated.
  return (await db.query("select public.bkl_regular_payment_admin($1,$2,'cash',$3,$4) as teams",[e,t,amt,request])).rows[0].teams[0];
});
await assert.rejects(()=>book(E,T,15,uid(100),U),/Orga-Berechtigung/);
await assert.rejects(()=>book(E,T,15,uid(100)),/nicht freigegeben/);
await sql(`insert into bkl_mail_internal.regular_booking_release values
 (${q(E)},now()-interval '5 min',now()+interval '5 min'),(${q(E2)},now()-interval '5 min',now()+interval '5 min')`);
await sql(`update public.bkl_event_state set app_data=app_data||'{"historicalEntry":true}' where id=${q(E)}`);
await assert.rejects(()=>book(E,T,15,uid(100)),/nicht freigegeben/);
await sql(`update public.bkl_event_state set app_data=app_data-'historicalEntry' where id=${q(E)}`);
await sql(`insert into public.bkl_race_settings values(${q(E2)},${q(LINK)})`);
await assert.rejects(()=>book(E,T,15,uid(100)),/eindeutige Team-Zuordnung/);
await sql(`delete from public.bkl_race_settings where event_id=${q(E2)}`);
await assert.rejects(()=>book(E,T,15,uid(100)),/Pflichtbestätigungen/);
await assert.rejects(()=>book(E2,T,15,uid(100)),/nicht in dieser Veranstaltung/);
assert.deepEqual(await counts(),{payments:0,queued:0,approvals:0});
await sql(`insert into public.bkl_participant_consents values (${q(E)},${q(V)},true,true,true,true)`);
const partial=await book(E,T,5,uid(101));
assert.equal(partial.status,'payment_open');assert.equal(Number(partial.expected),15);
assert.deepEqual(await counts(),{payments:1,queued:0,approvals:0});
await book(E,T,5,uid(101));
assert.deepEqual(await counts(),{payments:1,queued:0,approvals:0});
const full=await book(E,T,10,uid(102));
assert.equal(full.status,'participation_confirmed');
assert.deepEqual(await counts(),{payments:2,queued:2,approvals:1});
assert.deepEqual((await db.query("select recipient from bkl_mail_internal.outbox order by recipient")).rows.map(x=>x.recipient),['u@example.invalid','v@example.invalid']);
await book(E,T,10,uid(103));
assert.deepEqual(await counts(),{payments:2,queued:2,approvals:1});
await assert.rejects(()=>as('authenticated',U,()=>db.query("select * from public.bkl_claim_regular_confirmation_mail($1)",[E])),/permission denied/);
const claimed=await as('service_role','',async()=>(await db.query("select * from public.bkl_claim_regular_confirmation_mail($1)",[E])).rows);
assert.equal(claimed.length,0);
await sql(`insert into bkl_mail_internal.regular_dispatch_release values(${q(E)},now()-interval '3 min',now()+interval '3 min')`);
const released=await as('service_role','',async()=>(await db.query("select * from public.bkl_claim_regular_confirmation_mail($1)",[E])).rows);
assert.equal(released.length,2);
assert.equal((await as('service_role','',async()=>(await db.query("select * from public.bkl_claim_regular_confirmation_mail($1)",[E])).rows)).length,0);
for(const [i,row] of released.entries()) {
  await as('service_role','',()=>db.query("select public.bkl_finish_confirmation_mail($1,$2,$3,null)",[row.id,row.claim,"provider-"+i]));
}
assert.equal((await db.query("select count(*)::int as n from public.email_log")).rows[0].n,2);
assert.equal((await db.query("select confirmation_email_sent_at is not null as done from public.participation_approvals")).rows[0].done,true);
assert.equal(Number((await book(E2,T2,9.99,uid(104))).expected),9.99);
assert.deepEqual(await counts(),{payments:3,queued:4,approvals:2});
assert.deepEqual((await db.query("select regular_source_event_id, count(*)::int as n from bkl_mail_internal.outbox where rehearsal is false group by 1 order by 1")).rows,[{regular_source_event_id:E,n:2},{regular_source_event_id:E2,n:2}]);
console.log("PASS gated booking + gated dispatch, exact event lineage, consent, partial/full/dedup, two tariffs, no outgoing mail");
await db.close();
