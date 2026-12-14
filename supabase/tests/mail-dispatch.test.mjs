import test from 'node:test';
import assert from 'node:assert/strict';
import {PGlite} from '@electric-sql/pglite';
import {readFile} from 'node:fs/promises';

test('test scheduler is off by default and dispatches only an authorized queued test send',async()=>{
 const db=new PGlite();
 try{
  await db.exec(`create role anon;create role authenticated;create role service_role;
    create schema bkl_mail_internal;
    create table bkl_mail_internal.outbox(recipient text, sent_at timestamptz, claim uuid,
      next_attempt_at timestamptz default now(),last_error text,first_attempt_at timestamptz);
    create schema vault;
    create table vault.decrypted_secrets(name text,decrypted_secret text);
    create schema net;
    create table net.requests(id bigint generated always as identity,url text,headers jsonb,body jsonb,timeout_ms int);
    create function net.http_post(url text, headers jsonb, body jsonb, timeout_milliseconds int)
    returns bigint language sql as $$insert into net.requests(url,headers,body,timeout_ms)
      values($1,$2,$3,$4) returning id$$;
  `);
  await db.exec(await readFile(new URL('../setup/bkl-mail-test-dispatch.sql',import.meta.url),'utf8'));
  const invoke=async()=> (await db.query('select bkl_mail_dispatch.request_test_delivery() as id')).rows[0].id;
  await db.exec("insert into bkl_mail_internal.outbox(recipient) values('other@example.invalid')");
  assert.equal(await invoke(),null);
  await db.exec("update bkl_mail_dispatch.gate set enabled=true");
  assert.equal(await invoke(),null);
  await db.exec("insert into bkl_mail_internal.outbox(recipient) values('test@example.invalid')");
  assert.equal(await invoke(),null);
  const token='test_worker_fixture_01234567890123';
  await db.query("insert into vault.decrypted_secrets values('bkl_test_mail_gateway_jwt','fake.test.token'),('bkl_test_mail_worker_token',$1),('bkl_test_mail_recipient','test@example.invalid')",[token]);
  assert.equal(Number(await invoke()),1);
  const r=(await db.query('select url,headers,body from net.requests')).rows[0];
  assert.equal(r.url,'https://loacebumjvljocdzjmip.supabase.co/functions/v1/bkl-confirmation-mail');
  assert.equal(r.headers.Authorization,'Bearer fake.test.token');
  assert.equal(r.headers['x-bkl-worker-token'],token);
  assert.deepEqual(r.body,{});
  await db.exec("update bkl_mail_internal.outbox set sent_at=now() where recipient='test@example.invalid'");
  assert.equal(await invoke(),null);
  await db.exec('set role authenticated');
  await assert.rejects(invoke,/permission denied/);
 }finally{await db.close();}
});
