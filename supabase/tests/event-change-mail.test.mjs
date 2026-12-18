import test from 'node:test';
import assert from 'node:assert/strict';
import {PGlite} from '@electric-sql/pglite';
import {readFile} from 'node:fs/promises';

test('material published event changes enqueue once per account in the same transaction',async()=>{
 const db=new PGlite();
 try{
  await db.exec(`create role anon; create role authenticated; create role service_role;
   create schema auth;
   create table auth.users(id uuid primary key,email text,email_confirmed_at timestamptz,is_anonymous bool);
   create table public.profiles(id uuid primary key, role text, account_locked boolean default false);
   create table public.bkl_event_state(id uuid primary key,app_data jsonb);
   insert into auth.users values
    ('00000000-0000-0000-0000-000000000001','entrant@example.invalid',now(),false),
    ('00000000-0000-0000-0000-000000000002','spectator@example.invalid',now(),false),
    ('00000000-0000-0000-0000-000000000003','unconfirmed@example.invalid',null,false),
    ('00000000-0000-0000-0000-000000000004','anonymous@example.invalid',now(),true);
   insert into public.profiles(id,role) select id,case when right(id::text,1)='1' then 'participant' else 'spectator' end from auth.users;
  `);
  await db.exec(await readFile(new URL('../setup/bkl-event-change-mail.sql',import.meta.url),'utf8'));
  const regular='00000000-0000-0000-0000-000000000011', rehearsal='00000000-0000-0000-0000-000000000012';
  const base={name:'BKL',type:'regular',status:'draft',date:'2027-05-22',startTime:'16:00',location:'Leggewies',navTarget:'Polch',rulesDocument:{version:1,rules:['A und B'],penalties:[{id:'p1',name:'Zeitstrafe',minutes:5}]}};
  const insert=(id,event)=>db.query('insert into public.bkl_event_state values($1,$2)',[id,event]);
  const update=(id,event)=>db.query('update public.bkl_event_state set app_data=$2 where id=$1',[id,event]);
  const rows=async()=> (await db.query('select changes, array_agg(user_id order by user_id) users from bkl_event_mail.revisions r join bkl_event_mail.recipients rr on r.id=rr.revision_id group by r.id')).rows;
  await insert(regular,base);
  await insert(rehearsal,{...base,type:'test',status:'published'});
  const published={...base,status:'published'};
  await update(regular,published);
  await update(rehearsal,{...published,type:'test',date:'2027-05-29'});
  await update(regular,{...published,location:'  Leggewies  ',banner:'new',rulesDocument:{version:1.1,changed:'today',rules:[' A  und B '],penalties:[{id:'new-id',name:' Zeitstrafe ',minutes:'5.0'}],actions:['local audit']}});
  assert.deepEqual(await rows(),[]);
  const material={...published,date:'2027-05-29',startTime:'17:00',navTarget:'Polch West',rulesDocument:{version:1.2,rules:['B']}};
  await update(regular,material);
  assert.deepEqual(await rows(),[]);
  await update(regular,published);
  await db.query("insert into bkl_event_mail.release(event_id,capture_from,expires_at) values($1,now()-interval '2 minutes',now()+interval '2 minutes')",[regular]);
  await db.exec('begin');
  await update(regular,material);
  assert.equal((await rows()).length,1);
  await db.exec('rollback');
  assert.deepEqual(await rows(),[]);
  await update(regular,material);
  await update(regular,material);
  assert.deepEqual(await rows(),[{
   changes:['date','start_time','venue','rules'],
   users:['00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000002'],
  }]);
  assert.equal((await db.query("select has_schema_privilege('authenticated','bkl_event_mail','usage') allowed")).rows[0].allowed,false);
  // The spectator changes address before dispatch. The stale address must not be used.
  await db.exec("update auth.users set email='new-spectator@example.invalid' where email='spectator@example.invalid'");
  await db.exec('set role authenticated');
  await assert.rejects(()=>db.query("select * from public.bkl_claim_event_change_mail($1)",[regular]),/permission denied/);
  await db.exec('reset role; set role service_role;');
  const claim=async (email,event=regular)=>(await db.query('select * from public.bkl_claim_event_change_mail($1,$2)',[event,email])).rows;
  assert.deepEqual(await claim('new-spectator@example.invalid'),[]);
  await db.exec("reset role; update bkl_event_mail.release set dispatch_from=now()-interval '1 minute'; update public.profiles set account_locked=true where role='spectator'; set role service_role;");
  assert.deepEqual(await claim('new-spectator@example.invalid'),[]);
  assert.deepEqual(await claim('entrant@example.invalid',rehearsal),[]);
  await db.exec("reset role; update public.profiles set account_locked=false; set role service_role;");
  assert.deepEqual(await claim('spectator@example.invalid'),[]);
  const [picked]=await claim('new-spectator@example.invalid');
  assert.equal(picked.event_id,regular);
  assert.equal(picked.recipient,'new-spectator@example.invalid');
  assert.deepEqual(await claim('new-spectator@example.invalid'),[]);
  assert.equal((await db.query('select public.bkl_finish_event_change_mail($1,$2,$3,null) as ok',[picked.id,picked.claim,'test-message-id'])).rows[0].ok,true);
  assert.deepEqual(await claim('new-spectator@example.invalid'),[]);
  const [entrant]=await claim('entrant@example.invalid');
  assert.equal(entrant.recipient,'entrant@example.invalid');
  assert.equal((await db.query("select public.bkl_finish_event_change_mail($1,$2,null,'hold_smtp_result_unclear') as ok",[entrant.id,entrant.claim])).rows[0].ok,true);
  await db.exec('reset role; update bkl_event_mail.recipients set next_attempt_at=now(); set role service_role;');
  assert.deepEqual(await claim('entrant@example.invalid'),[]);

 }finally{await db.close();}
});

