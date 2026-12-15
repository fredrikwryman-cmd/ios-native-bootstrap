export const schemas={notes:['v','iv','ct','vh','rh','ttl'],open:['v','id','t'],revoke:['v','id','r'],event:['v','e']};
// RN-STATS-8A: a fixed list of names. Anything else is rejected before it reaches a counter.
export const EVENTS=Object.freeze(['share','copy_link','copy_again','lang_switch','theme_switch','note_password_on','note_password_error']);
export const limit=route=>route==='notes'?65536:route==='event'?64:1024;
export const contentType=s=>typeof s==='string'&&/^application\/json(?:\s*;\s*charset\s*=\s*(?:utf-8|"utf-8"))?$/i.test(s);
function b64(s,min,max=min){if(typeof s!=='string'||! /^[A-Za-z0-9_-]+$/.test(s))return false; const b=Buffer.from(s,'base64url');return b.length>=min&&b.length<=max&&b.toString('base64url')===s;}
export function validate(route,raw){
 if(!Object.hasOwn(schemas,route)||!Buffer.isBuffer(raw))return false;
 if(raw.length>limit(route)||raw.subarray(0,3).equals(Buffer.from([239,187,191])))return false;
 try{const x=JSON.parse(new TextDecoder('utf-8',{fatal:true,ignoreBOM:true}).decode(raw));const keys=schemas[route];
 if(!x||Object.getPrototypeOf(x)!==Object.prototype||Object.keys(x).length!==keys.length||!keys.every(k=>Object.hasOwn(x,k))||x.v!==1)return false;
 if(route==='notes'){if(!b64(x.iv,12)||!b64(x.ct,17,40016)||!b64(x.vh,32)||!b64(x.rh,32)||!['1h','24h','7d','30d'].includes(x.ttl))return false;}
 else if(route==='event'){if(!EVENTS.includes(x.e))return false;}
 else if(!b64(x.id,16)||!b64(x[route==='open'?'t':'r'],32))return false;
 return raw.equals(Buffer.from(JSON.stringify(Object.fromEntries(keys.map(k=>[k,x[k]])))));
 }catch{return false;}
}
