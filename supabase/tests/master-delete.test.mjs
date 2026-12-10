import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { test } from 'node:test';
import vm from 'node:vm';
import { PGlite } from '@electric-sql/pglite';
const sql=readFileSync(new URL('../setup/bkl-master-delete.sql',import.meta.url),'utf8');
const app=readFileSync(new URL('../../app.js',import.meta.url),'utf8');

test('local database: Master only, all statuses, retry, rollback and event isolation',async()=>{
  const db=new PGlite();
  try{
    await db.exec(`
      create role anon; create role authenticated;
      create schema auth; create schema storage;
      create function auth.uid() returns uuid language sql stable as $$
        select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid
      $$;
      create table public.profiles(id uuid primary key,account_locked boolean not null default false);
      create table public.admin_memberships(user_id uuid references public.profiles(id),status text,admin_role text);
      create function public.is_master() returns boolean language sql stable security definer as $$
        select exists(select 1 from public.admin_memberships where user_id=auth.uid() and status='active' and admin_role='master')
      $$;
      create table public.bkl_event_state(id uuid primary key,app_data jsonb not null);
      create table public.events(id uuid primary key);
      create table public.bkl_race_settings(event_id uuid references public.bkl_event_state on delete cascade,teams_event_id uuid references public.events);
      create table public.teams(id uuid primary key,event_id uuid references public.events on delete cascade);
      create table public.bkl_gallery_media(event_id uuid references public.bkl_event_state on delete cascade,storage_path text);
      create table public.gallery_media(event_id uuid references public.events on delete cascade,storage_path text);
      create table public.bkl_participant_consents(event_id uuid references public.bkl_event_state on delete cascade);
      create table public.bkl_result_events(id uuid primary key,source_event_id uuid);
      create table public.bkl_result_rows(result_event_id uuid references public.bkl_result_events on delete cascade,source_team_id uuid references public.teams on delete set null);
      create table public.bkl_qr_tokens(token text primary key,event_id uuid references public.bkl_event_state on delete cascade);
      create table public.bkl_qr_scans(event_id uuid references public.bkl_event_state on delete cascade,team_id uuid,token text references public.bkl_qr_tokens);
      create table public.email_log(event_id uuid references public.events on delete set null);
      create table public.checkpoints(id uuid primary key,event_id uuid references public.events on delete cascade);
      create table public.bonus_stations(id uuid primary key,event_id uuid references public.events on delete cascade,prerequisite_checkpoint_id uuid references public.checkpoints);
      create table public.qr_tokens(id uuid primary key,event_id uuid references public.events on delete cascade,checkpoint_id uuid references public.checkpoints on delete cascade);
      create table public.penalty_catalog(id uuid primary key,event_id uuid references public.events on delete cascade);
      create table public.checkpoint_scans(event_id uuid references public.events on delete cascade,team_id uuid references public.teams on delete cascade,checkpoint_id uuid references public.checkpoints,qr_token_id uuid references public.qr_tokens);
      create table public.bonus_attempts(event_id uuid references public.events on delete cascade,team_id uuid references public.teams on delete cascade,bonus_station_id uuid references public.bonus_stations on delete cascade);
      create table public.team_penalties(event_id uuid references public.events on delete cascade,team_id uuid references public.teams on delete cascade,catalog_penalty_id uuid references public.penalty_catalog);
      create table public.audit_log(event_id uuid references public.events on delete set null,team_id uuid references public.teams on delete set null);
      create table storage.objects(bucket_id text not null,name text not null,primary key(bucket_id,name));
      alter table storage.objects enable row level security;
      grant usage on schema storage,auth to authenticated;
      grant select,insert,delete on storage.objects to authenticated;
      create policy fixture_upload on storage.objects for insert to authenticated with check (true);
      create function public.bkl_event_delete_protection() returns trigger language plpgsql as $$begin return old; end$$;
      create trigger bkl_event_delete_guard before delete on public.bkl_event_state for each row execute function public.bkl_event_delete_protection();
    `);
    for(const table of ['admin_notes','bkl_race_assignments','finish_actions','participant_replacements','participation_approvals','payments','team_members','team_race_times']) {
      const parent=table==='bkl_race_assignments'?'bkl_event_state':'events';
      await db.exec(`create table public.${table}(event_id uuid references public.${parent} on delete cascade, team_id uuid references public.teams on delete cascade)`);
    }
    await db.exec(sql);
    const id=(n)=>'00000000-0000-0000-0000-'+String(n).padStart(12,'0');
    const master=id(11), orga=id(12), member=id(13), locked=id(14);
    await db.exec(`insert into public.profiles values ('${master}',false),('${orga}',false),('${member}',false),('${locked}',true);
      insert into public.admin_memberships values ('${master}','active','master'),('${orga}','active','orga'),('${locked}','active','master');`);
    const fixture=async (event,team,result,status)=>{
      await db.exec(`
        insert into public.bkl_event_state values ('${event}','{"status":"${status}","name":"Fixture"}');
        insert into public.events values ('${event}');
        insert into public.teams values ('${team}','${event}');
        insert into public.payments values ('${event}','${team}');
        insert into public.bkl_race_settings values ('${event}','${event}');
        insert into public.bkl_participant_consents values ('${event}');
        insert into public.bkl_result_events values ('${result}','${event}');
        insert into public.bkl_result_rows values ('${result}','${team}');
        insert into public.bkl_qr_tokens values ('${event}','${event}');
        insert into public.bkl_qr_scans values ('${event}','${team}','${event}');
        insert into public.audit_log values ('${event}','${team}');
        insert into public.email_log values ('${event}');
      `);
    };
    const call=(event)=>`select public.bkl_master_delete_event('${event}') as result`;
    const role=async(name,user)=>db.exec(`reset role; select set_config('request.jwt.claim.sub','${user??''}',false); set role ${name};`);
    const run=async(event)=>(await db.query(call(event))).rows[0].result;
    const keep=id(1), remove=id(2);
    await fixture(keep,id(101),id(201),'published');
    await fixture(remove,id(102),id(202),'archived');
    await db.exec(`insert into storage.objects values ('bkl-gallery','${remove}/explicit.jpg'),('bkl-gallery','${remove}/orphan.jpg'),('bkl-gallery','${keep}/other.jpg'),('bkl-route-maps','${remove}/shared.png');
      insert into public.bkl_gallery_media values ('${remove}','${remove}/explicit.jpg');`);
    for(const user of [orga,member,locked]) {
      await role('authenticated',user);
      await assert.rejects(run(remove),/Nur aktive Master-Admins/);
      await assert.rejects(db.exec('select * from public.bkl_master_pending_deletions()'),/Nur aktive Master-Admins/);
    }
    await role('anon');
    await assert.rejects(run(remove),/permission denied/);
    await role('postgres',master);
    // Even direct SQL with the Master identity cannot partially delete one of the tables.
    await assert.rejects(db.exec(`delete from public.bkl_event_state where id='${remove}'`),/Master-Löschfunktion/);
    await db.exec(`update public.bkl_race_settings set teams_event_id='${remove}' where event_id='${keep}'`);
    await role('authenticated',master);
    await assert.rejects(run(remove),/Team-Verknüpfung/);
    await role('postgres',master);
    assert.equal((await db.query('select count(*)::int as n from public.teams')).rows[0].n,2);
    await db.exec(`update public.bkl_race_settings set teams_event_id='${keep}' where event_id='${keep}'`);
    await db.exec(`create table fixture_block(event_id uuid references public.events);
       insert into fixture_block values ('${remove}')`);
    await role('authenticated',master);
    await assert.rejects(run(remove),/foreign key constraint/);
    await role('postgres',master);
    assert.equal((await db.query('select count(*)::int as n from public.bkl_qr_scans')).rows[0].n,2);
    assert.equal((await db.query('select count(*)::int as n from bkl_delete_internal.retired')).rows[0].n,0);
    await db.exec('drop table fixture_block');
    await role('authenticated',master);
    const first=await run(remove);
    assert.deepEqual(first,{done:false,paths:[`${remove}/explicit.jpg`,`${remove}/orphan.jpg`]});
    assert.deepEqual(await run(remove),first);
    assert.deepEqual((await db.query('select event_id from public.bkl_master_pending_deletions()')).rows,[{event_id:remove}]);
    // Use SQL only to model successful external Storage API removal in the fixture.
    await role('authenticated',orga);
    assert.equal((await db.query('select name from storage.objects')).rows.length,0);
    await assert.rejects(db.exec(`insert into storage.objects values ('bkl-gallery','${remove}/late.jpg')`),/row-level security/);
    await db.exec(`insert into storage.objects values ('bkl-gallery','${keep}/late.jpg')`);
    await role('authenticated',master);
    assert.equal((await db.query('select name from storage.objects')).rows.length,2);
    await db.exec(`delete from storage.objects where bucket_id='bkl-gallery' and name like '${remove}/%'`);
    assert.deepEqual(await run(remove),{done:true,paths:[]});
    assert.equal((await db.query('select * from public.bkl_master_pending_deletions()')).rows.length,0);
    await role('postgres',master);
    assert.deepEqual((await db.query('select id from public.events')).rows,[{id:keep}]);
    assert.deepEqual((await db.query('select source_event_id from public.bkl_result_events')).rows,[{source_event_id:keep}]);
    for(const name of ['teams','payments','email_log','audit_log','bkl_race_settings','bkl_qr_tokens','bkl_qr_scans','bkl_participant_consents'])
      assert.deepEqual((await db.query(`select event_id from public.${name}`)).rows,[{event_id:keep}],name);
    assert.equal((await db.query('select count(*)::int as n from public.profiles')).rows[0].n,4);
    assert.equal((await db.query("select count(*)::int as n from storage.objects where bucket_id='bkl-route-maps'")).rows[0].n,1);
    await assert.rejects(db.exec(`insert into public.bkl_event_state values ('${remove}','{}')`),/endgültig gelöscht/);
    const statuses=['draft','published','registration-open','registration-closed','running','completed','archived'];
    for (const [i,status] of statuses.entries()){
      await role('postgres',master);
      await fixture(id(30+i),id(130+i),id(230+i),status);
      await role('authenticated',master);
      assert.deepEqual(await run(id(30+i)),{done:true,paths:[]},status);
    }
    await assert.rejects(run(id(789)),/nicht gefunden/);
  }finally{await db.close();}
});

test('app deletion handler: success after storage verification, failure and non-Master',async()=>{
  const start=app.indexOf('let bklEventDeletionInProgress=');
  const end=app.indexOf('$("deleteEventBtn")?.addEventListener',start);
  assert.ok(start>0&&end>start);
  for(const mode of ['success','storage error','no progress','orga']){
    const calls=[],modals=[],id='fixture-id';
    const objects=[id+'/file'];
    const context=vm.createContext({
      demoLoggedIn:true,demoRole:mode==='orga'?'orga':'master',
      window:{bklSupabase:{
        rpc:async(name,args)=>{
          calls.push([name,args.p_event_id]);
          return {data:{done:calls.filter(x=>x[0]===name).length>1&&mode==='success',
            paths:calls.filter(x=>x[0]===name).length>1&&mode==='success'?[]:objects}};
        },
        storage:{from:bucket=>({remove:async(paths)=>{
          calls.push([bucket,paths[0]]);
          return {error:mode==='storage error'?new Error('offline'):null};
        }})}
      }},
      localStorage:{getItem:()=>null,removeItem:()=>{}},
      ADMIN_SELECTED_EVENT_KEY:'selected',EVENT_STORAGE_KEY:'event',
      eventData:null,loadSharedEventData:async()=>{},fillEventForm:()=>{},syncEventOverview:()=>{},
      renderPublicEventUI:()=>{},showModal:title=>modals.push(title)
    });
    vm.runInContext(app.slice(start,end),context);
    await context.deleteSelectedEvent({_dbId:id,name:'Test'});
    if(mode==='orga'){assert.equal(calls.length,0);continue;}
    assert.deepEqual(calls.slice(0,2),[['bkl_master_delete_event',id],['bkl-gallery',objects[0]]]);
    assert.equal(modals.at(-1),mode==='success'?'BKL vollständig gelöscht':'Galerie-Bereinigung offen');
  }
});
