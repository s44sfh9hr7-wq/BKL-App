import test from 'node:test';
import assert from 'node:assert/strict';
import {PGlite} from '@electric-sql/pglite';
import {readFile} from 'node:fs/promises';
test('ranking: signed-in members only, existing Master privileges preserved',async()=>{
 const db=new PGlite();
 try{
  await db.exec(`create role anon; create role authenticated;
   create schema auth; grant usage on schema auth to anon, authenticated;
   create function auth.uid() returns text language sql as $$select nullif(current_setting('bkl.actor',true),'')$$;
   create function auth.jwt() returns jsonb language sql as $$select coalesce(nullif(current_setting('bkl.jwt',true),'')::jsonb,'{}')$$;
   create table bkl_result_events(id int primary key,published boolean);
   create table bkl_result_rows(id int primary key,result_event_id int references bkl_result_events);
   alter table bkl_result_events enable row level security;
   alter table bkl_result_rows enable row level security;
   grant select on bkl_result_events,bkl_result_rows to anon,authenticated;
   grant update on bkl_result_events to authenticated;
   create policy public_read_e on bkl_result_events for select to anon,authenticated using (published);
   create policy public_read_r on bkl_result_rows for select to anon,authenticated using
       (exists(select 1 from bkl_result_events e where e.id=result_event_id and e.published));
   create policy master_e on bkl_result_events for all to authenticated using(auth.uid()='master');
   create policy master_r on bkl_result_rows for all to authenticated using(auth.uid()='master');
   insert into bkl_result_events values (1,true),(2,false);
   insert into bkl_result_rows values (1,1),(2,2);`);
  await db.exec(await readFile(new URL('../setup/bkl-rankings-account-only.sql',import.meta.url),'utf8'));
  const check=async(role,actor,anonymous)=>{
   await db.exec('reset role; set role '+role);
   await db.query("select set_config('bkl.actor',$1,false),set_config('bkl.jwt',$2,false)",[actor,JSON.stringify({is_anonymous:anonymous})]);
   const e=(await db.query('select id from bkl_result_events order by id')).rows.map(r=>r.id);
   const r=(await db.query('select id from bkl_result_rows order by id')).rows.map(r=>r.id);
   return [e,r];
  };
  assert.deepEqual(await check('anon','',false),[[],[]]);
  assert.deepEqual(await check('authenticated','anonymous',true),[[],[]]);
  assert.deepEqual(await check('authenticated','member',false),[[1],[1]]);
  assert.deepEqual((await db.query('update bkl_result_events set published=true where id=2 returning id')).rows,[]);
  assert.deepEqual(await check('authenticated','master',false),[[1,2],[1,2]]);
  assert.deepEqual((await db.query('update bkl_result_events set published=true where id=2 returning id')).rows,[{id:2}]);
 }finally{await db.close();}
});
