import test from 'node:test';
import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';

test('new-address template preserves the official Supabase confirmation link and requested destination',async()=>{
 const html=await readFile(new URL('../templates/email-change.html',import.meta.url),'utf8');
 assert.equal((html.match(/href="\{\{ \.ConfirmationURL \}\}"/g)||[]).length,1);
 assert.equal((html.match(/\{\{ \.NewEmail \}\}/g)||[]).length,1);
 assert.match(html,/lang="de"/);
 assert.match(html,/background:#000000;color:#ffffff/);
 assert.match(html,/width:100%;height:auto/);
 assert.match(html,/BKL-App\/assets\/bkl-logo\.png/);
 assert.match(html,/klicke nicht auf den Link/);
 assert.doesNotMatch(html,/Passwort zurücksetzen|Teilnahme am Bierkistenlauf bestätigt/);
});
