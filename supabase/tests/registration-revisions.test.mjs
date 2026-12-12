import {PGlite} from '@electric-sql/pglite';
import {readFile} from 'node:fs/promises';
import assert from 'node:assert/strict';
const db=new PGlite();
const member='76210100-0000-0000-0000-000000000001',event='76210100-0000-0000-0000-000000000010';
await db.exec(`
create role anon;
create role authenticated;
create schema auth;
create table auth.users(id uuid primary key);
create function auth.uid() returns uuid language sql stable as $$
 select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid $$;
create table public.bkl_event_state(id uuid primary key,app_data jsonb);
create table public.bkl_legal_documents(document_type text primary key,title text,storage_path text,version int);
create table public.bkl_participant_consents(event_id uuid,user_id uuid,photo boolean,primary key(event_id,user_id));
grant all on public.bkl_participant_consents to authenticated;
create or replace function public.bkl_participant_register(p_event_id uuid,p_terms boolean,p_rules boolean,p_risks boolean,p_accuracy boolean,p_photo boolean default false)
returns jsonb language plpgsql security definer as $$
begin
 if not (p_terms and p_rules and p_risks and p_accuracy) then raise exception 'Missing agreement';end if;
 insert into public.bkl_participant_consents values(p_event_id,auth.uid(),p_photo)
 on conflict (event_id,user_id) do update set photo=excluded.photo;
 return jsonb_build_object('ok',true);
end $$;
insert into auth.users values('${member}');
insert into public.bkl_event_state values('${event}','{"name":"BKL Probe","status":"registration-open","rulesDocument":{"rules":["Regel 1"],"version":2}}');
insert into public.bkl_legal_documents values('terms','Teilnahmebedingungen','terms/one.pdf',1);
`);
await db.exec(await readFile(new URL('../setup/bkl-registration-revisions.sql',import.meta.url),'utf8'));
async function asRole(sql,args=[],role='authenticated'){
 await db.exec(`set role ${role}; select set_config('request.jwt.claim.sub','${member}',false);`);
 try{return (await db.query(sql,args)).rows;}finally{await db.exec('reset role');}
}
async function docs(){return (await asRole('select public.bkl_registration_documents($1) as d',[event]))[0].d;}
async function register(d,photo=false){
 return (await asRole('select public.bkl_participant_register_versioned($1,$2,$3,$4,true,true,true,true,$5) as r',
 [event,d.terms_path,d.terms_version,d.rules_revision,photo]))[0].r;
}
await assert.rejects(asRole('select public.bkl_registration_documents($1)',[event],'anon'),/permission denied/);
await assert.rejects(asRole('select public.bkl_participant_register($1,true,true,true,true,false)',[event]),/permission denied/);
await assert.rejects(asRole('insert into public.bkl_participant_consents values($1,$2,true)',[event,member]),/permission denied/);
const old=await docs();
assert.deepEqual(old.rules,['Regel 1']);
assert.equal((await register(old)).ok,true);
await db.exec(`update public.bkl_legal_documents set storage_path='terms/two.pdf',version=2`);
await assert.rejects(register(old),/BKL_REGISTRATION_DOCUMENTS_CHANGED/);
const afterTerms=await docs();
await db.exec(`update public.bkl_event_state set app_data=jsonb_set(app_data,'{rulesDocument,rules}','["Regel 2"]')`);
await assert.rejects(register(afterTerms),/BKL_REGISTRATION_DOCUMENTS_CHANGED/);
const current=await docs();
assert.equal((await register(current,true)).ok,true);
const {rows}=await db.query('select terms_version,rules_shown,photo_opt_in from bkl_registration_internal.attestations order by accepted_at');
assert.deepEqual(rows,[{terms_version:1,rules_shown:['Regel 1'],photo_opt_in:false},{terms_version:2,rules_shown:['Regel 2'],photo_opt_in:true}]);
await db.exec('delete from public.bkl_legal_documents');
assert.equal(await docs(),null);
await assert.rejects(register(current),/nicht veröffentlicht/);
await db.close();
console.log('Teilnahmeanmeldung: exakte Versionen, unveränderte Altbelege, veraltetes Formular, fehlende Dokumente und freiwillige Foto-Option geprüft.');
