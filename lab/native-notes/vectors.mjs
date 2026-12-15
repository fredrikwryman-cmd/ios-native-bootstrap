// Synthetic keys/IVs only. Never use these for actual notes.
import {writeFileSync,readFileSync} from 'node:fs';
import assert from 'node:assert/strict';
import {webcrypto} from 'node:crypto';
if (!globalThis.crypto) Object.defineProperty(globalThis,'crypto',{value:webcrypto});
const p=await import('./reference-protocol.mjs');
const [mode, input, output]=process.argv.slice(2);
const seq=(n,start)=>Uint8Array.from({length:n},(_,i)=>(i+start)%256);
if(mode==='generate'){
 const cases=[
 ['plain','Hello Rabbit/Notes',0,''],
 ['unicode','Åäö 🐇\n漢字 e\u0301',0,''],
 ['protected','Skyddad anteckning',1,'test-password-123'],
 ['nfc','\uFEFFText med NUL \u0000',1,'Cafe\u0301-losenord-123'],
 ['max','🐇'.repeat(10000),0,''],
 ['one','x',0,''],
 ['password-min','min',1,'a'.repeat(12)],
 ['password-max','max',1,'ö'.repeat(256)]
 ];
 const vectors=[];
 for(const [i,[name,text,flag,pw]] of cases.entries()){
   const key=seq(32,i*3),r=seq(32,128+i),id=seq(16,i+30),iv=seq(12,i+16),nativeIV=seq(12,i+80);
   const sealed=await p.seal(text,key,flag,pw,iv);
   const derived=await p.derive(key,flag,pw);
   const nativeExpected=await p.seal(text,key,flag,pw,nativeIV);
   vectors.push({name,text,flag,pw,key:p.b64(key),r:p.b64(r),id:p.b64(id),iv:p.b64(iv),nativeIV:p.b64(nativeIV),ct:p.b64(sealed.ct),vh:p.b64(sealed.vh),t:p.b64(derived.t),rh:p.b64(await p.hash(r)),read:p.link(1,flag,id,key),revoke:p.link(2,0,id,r),nativeExpected:p.b64(nativeExpected.ct)});
 }
 writeFileSync(input,JSON.stringify(vectors));
 console.log('Generated '+vectors.length+' synthetic reference vectors');
}else if(mode==='verify'){
 const vectors=JSON.parse(readFileSync(input,'utf8')),results=JSON.parse(readFileSync(output,'utf8'));
 assert.equal(results.length,vectors.length);
 for(let i=0;i<vectors.length;i++){
   const v=vectors[i],r=results[i];
   assert.equal(r.name,v.name);assert.equal(r.ct,v.nativeExpected);
   assert.equal(r.vh,v.vh);assert.equal(r.read,v.read);assert.equal(r.revoke,v.revoke);
   const l=p.parseLink(r.read,1),rev=p.parseLink(r.revoke,2);
   assert.equal(p.b64(l.id),v.id);assert.equal(p.b64(rev.key),v.r);
   const ct=p.unb64(r.ct,Math.floor(r.ct.length*3/4));
   const plaintext=await p.open(ct,p.unb64(v.nativeIV,12),l.key,l.flag,v.pw);
   assert.equal(plaintext,v.text);
   console.log('PASS: web opens native '+v.name);
 }
}else throw Error('mode');
