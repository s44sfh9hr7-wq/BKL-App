import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

const source=readFileSync(new URL("../app.js",import.meta.url),"utf8");
const scanner=source.slice(source.indexOf("// V0.9.9.7 – Kamera-Scanner"),source.indexOf('$("scannerStart")?.addEventListener'));
for(const privateId of [null,"private-fixture"]){
 test(privateId?"private BKL camera":"regular BKL camera",async()=>{
  const example="https://example.test/ordinary-url";
  const location=new URL("https://bkl.test/BKL-App/");
  const tokens=[], messages=[];
  let decode, stops=0, clears=0;
  const capture=(id)=>id==="scannerStatus"?{set textContent(text){messages.push(text)}}:{classList:{contains:()=>true}};
  const window={Html5Qrcode:class{
   async start(_,__,callback){decode=callback;this.isScanning=true;}
   async stop(){stops++;this.isScanning=false;}
   clear(){clears++;}
  },bklSupabase:{from:()=>({select:()=>({eq:(_,id)=>({single:async()=>({data:{id,app_data:{status:"running",type:id==="private-fixture"?"test":"regular"}}})})})}),rpc:async(name,params)=>{
   assert.equal(name,"bkl_process_scan");tokens.push(params.p_token);return {data:{accepted:true}};
  }}};
  const open=new Function("window","location","$","navigator", `
   const demoLoggedIn=true,currentAuthUser={id:"test-account"};
   const isOrganizerRole=()=>true,eventData={_dbId:"private-fixture",type:"test"},adminEventList=[];
   const publicEvent=()=>({_dbId:"regular-fixture"});
   const showModal=()=>{},refreshLiveProgress=async()=>{};
   ${scanner}
   return openBklScanner;
  `)(window,location,capture,{mediaDevices:{getUserMedia(){}}});
  await open(privateId);
  await decode(example);
  await decode("foreign text!");
  assert.equal(stops,0);
  assert.equal(clears,0);
  assert.deepEqual(tokens,[]);
  assert.match(messages.at(-1),/Die Kamera bleibt an/);
  await Promise.all([decode("https://bkl.test/BKL-App/?scan=checkpoint_fixture"),decode("checkpoint_fixture")]);
  await decode("outdated_callback");
  assert.equal(stops,1);
  assert.equal(clears,1);
  assert.deepEqual(tokens,["checkpoint_fixture"]);
 });
}
