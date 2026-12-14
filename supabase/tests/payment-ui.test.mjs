import test from 'node:test';
import assert from 'node:assert/strict';
import vm from 'node:vm';
import {readFile} from 'node:fs/promises';

test('disabled Beta payment panel never presents or records a simulated booking',async()=>{
 const app=await readFile(new URL('../../app.js',import.meta.url),'utf8');
 const start=app.indexOf('let openBklPaymentPanel;');
 const end=app.indexOf('const RULES_KEY=',start);
 assert.ok(start>=0&&end>start);
 const elements=new Map();
 const element=id=>{
  if(!elements.has(id)){
   const classes=new Set(id==='paymentAdminPanel'?['hidden']:[]);
   elements.set(id,{textContent:'',classList:{add:x=>classes.add(x),remove:x=>classes.delete(x),contains:x=>classes.has(x)}});
  }
  return elements.get(id);
 };
 vm.runInNewContext(app.slice(start,end)+'\nopenPaymentAdmin();',{
  window:{BKL_PAYMENT_MAIL_ENABLED:false},$:element,jumpToOpenAdminModule(){},setTimeout:f=>f(),
  localStorage:{setItem(){assert.fail('no browser-local booking');}}
 });
 assert.equal(element('paymentAdminPanel').classList.contains('hidden'),false);
 assert.equal(element('paymentAdminDetail').classList.contains('hidden'),true);
 assert.match(element('paymentAdminList').textContent,/noch nicht freigeschaltet/);
});
