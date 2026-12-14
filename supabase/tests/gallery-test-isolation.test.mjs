import test from 'node:test';
import assert from 'node:assert/strict';
import {PGlite} from '@electric-sql/pglite';
import {readFile} from 'node:fs/promises';
test('public gallery accepts regular paths, never test events through metadata or uploads',async()=>{
 const db=new PGlite(),regular='00000000-0000-0000-0000-000000000001',fixture='00000000-0000-0000-0000-000000000002',missing='00000000-0000-0000-0000-000000000003';
 try{
  await db.exec(`create role authenticated; create schema storage; grant usage on schema storage to authenticated;
    create table public.bkl_event_state(id uuid primary key,app_data jsonb);
    create table public.bkl_gallery_media(id int primary key,event_id uuid);
    create table storage.objects(id int primary key,name text,bucket_id text);
    alter table public.bkl_gallery_media enable row level security;
    alter table storage.objects enable row level security;
    grant select,insert,update on public.bkl_gallery_media to authenticated;
    grant insert on storage.objects to authenticated;
    create policy allow_media on public.bkl_gallery_media for all to authenticated using(true) with check(true);
    create function public.bkl_gallery_live_event(object_name text) returns boolean language sql as $$select true$$;
    create policy storage_upload on storage.objects for insert to authenticated with check(true);
    create policy storage_regular on storage.objects as restrictive for insert to authenticated
      with check(case when bucket_id='bkl-gallery' then public.bkl_gallery_live_event(name) else true end);
  `);
  await db.query("insert into public.bkl_event_state values($1,'{}'),($2,'{\"type\":\"test\"}')",[regular,fixture]);
  await db.exec(await readFile(new URL('../setup/bkl-gallery-test-isolation.sql',import.meta.url),'utf8'));
  await db.exec('set role authenticated');
  await db.query('insert into public.bkl_gallery_media values(1,$1)',[regular]);
  await assert.rejects(()=>db.query('insert into public.bkl_gallery_media values(2,$1)',[fixture]),/row-level security/);
  await assert.rejects(()=>db.query('update public.bkl_gallery_media set event_id=$1 where id=1',[fixture]),/row-level security/);
  const object=(id,name,bucket='bkl-gallery')=>db.query('insert into storage.objects values($1,$2,$3)',[id,name,bucket]);
  await object(1,regular+'/user/file.jpg');
  await assert.rejects(()=>object(2,fixture+'/user/file.jpg'),/row-level security/);
  await assert.rejects(()=>object(3,'bad-prefix/user/file.jpg'),/row-level security/);
  await assert.rejects(()=>object(4,missing+'/user/file.jpg'),/row-level security/);
  await object(5,fixture+'/other/file.jpg','unrelated');
 }finally{await db.close();}
});
