import test from 'node:test';
import assert from 'node:assert/strict';
import { renderAppMail as mail } from '../functions/bkl-confirmation-mail/templates.mjs';
test('payment with escaped data, team price, and free registration',()=>{
 const row={team_name:'Team & Co',event_name:'<BKL>',paid_amount:'25.00'};
 assert.match(mail(row).html,/Team &amp; Co/);
 assert.match(mail(row).html,/&lt;BKL&gt;/);
 assert.match(mail(row).text,/25,00/);
 assert.match(mail({...row,paid_amount:0}).text,/kein Startgeld/);
 assert.throws(()=>mail({...row,paid_amount:null}));
});
test('individual replacement confirmation',()=>{
 assert.match(mail({kind:'replacement_confirmed',team_name:'Testteam',event_name:'Test-BKL'}).text,/Testteam/);
});
test('all four event changes, audience-specific reacceptance',()=>{
 const row={kind:'event_changed',event_name:'Test-BKL',changes:['date','start_time','venue','rules'],reaccept_rules:true};
 assert.match(mail(row).text,/Datum, Startzeit, Veranstaltungsort, Regelwerk/);
 assert.doesNotMatch(mail(row).text,/erneut/);
 assert.match(mail({...row,active_participant:true}).text,/erneut/);
 assert.throws(()=>mail({...row,changes:['cosmetic']}));
});
test('deletion notice and app-only event rejected',()=>{
 assert.match(mail({kind:'account_deleted'}).text,/erfolgreich gelöscht/);
 assert.doesNotMatch(mail({kind:'account_deleted'}).text,/https:/);
 assert.throws(()=>mail({kind:'team_invitation'}));
});
