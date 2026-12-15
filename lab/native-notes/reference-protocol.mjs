// Isolated prototype, not production code. Protocol document 11 v0.2 §§3–4.
const c = globalThis.crypto;
const s = c?.subtle;
const enc = new TextEncoder();
const bytes = x => enc.encode(x);
const concat = (...xs) => Uint8Array.from(xs.flatMap(x=>Array.from(x)));
export const ITERATIONS = 600000; // candidate, not approved
export const random = n => c.getRandomValues(new Uint8Array(n));
function fixed(x,n){if(!(x instanceof Uint8Array)||x.length!==n) throw Error('length');return x;}
export function b64(x){return btoa(String.fromCharCode(...x)).replace(/\+/g,'-').replace(/\//g,'_').replace(/=+$/,'');}
export function unb64(x,n){if(typeof x!=='string'||! /^[A-Za-z0-9_-]+$/.test(x))throw Error('alphabet');const a=Uint8Array.from(atob(x.replace(/-/g,'+').replace(/_/g,'/')),v=>v.charCodeAt(0));if(a.length!==n||b64(a)!==x)throw Error('canonical');return a;}
function validText(x,min,max){if(typeof x!=='string'||/[\uD800-\uDFFF]/u.test(x)||[...x].length<min||[...x].length>max)throw Error('text');return x;}
export const note = x=>validText(x,1,10000);
export const password = x=>validText(validText(x,0,Infinity).normalize('NFC'),12,256);
export function link(type,flag,id,key){if(![1,2].includes(type)||![0,1].includes(flag)||(type===2&&flag!==0))throw Error('format');return b64(concat(Uint8Array.of(1,type,flag),fixed(id,16),fixed(key,32)));}
export function parseLink(x,type){const a=unb64(x,51);if(![1,2].includes(type)||a[0]!==1||a[1]!==type||a[2]>1||(type===2&&a[2]!==0))throw Error('format');return {flag:a[2],id:a.slice(3,19),key:a.slice(19)};}
async function hkdf(ikm,info,n){const k=await s.importKey('raw',ikm,'HKDF',false,['deriveBits']);return new Uint8Array(await s.deriveBits({name:'HKDF',hash:'SHA-256',salt:new Uint8Array(),info},k,n*8));}
export async function derive(key,flag,pw){fixed(key,32);if(![0,1].includes(flag))throw Error('flag');const salt=await hkdf(key,bytes('rabbitnotes/v1/pw-salt'),16);let kp=new Uint8Array(32);if(flag){const p=await s.importKey('raw',bytes(password(pw)),'PBKDF2',false,['deriveBits']);kp=new Uint8Array(await s.deriveBits({name:'PBKDF2',hash:'SHA-256',salt,iterations:ITERATIONS},p,256));}const ikm=concat(key,kp);const k=await s.importKey('raw',ikm,'HKDF',false,['deriveKey','deriveBits']);const params=label=>({name:'HKDF',hash:'SHA-256',salt:new Uint8Array(),info:concat(bytes(label),Uint8Array.of(flag))});const aes=await s.deriveKey(params('rabbitnotes/v1/enc'),k,{name:'AES-GCM',length:256},false,['encrypt','decrypt']);const t=new Uint8Array(await s.deriveBits(params('rabbitnotes/v1/auth'),k,256));kp.fill(0);ikm.fill(0);return {aes,t};}
export const hash=async x=>new Uint8Array(await s.digest('SHA-256',fixed(x,32)));
const aad=flag=>concat(bytes('rabbitnotes/v1/aad'),Uint8Array.of(1,flag));
export async function seal(text,key,flag,pw,iv=random(12)){const p=bytes(note(text));const {aes,t}=await derive(key,flag,pw);try{const ct=new Uint8Array(await s.encrypt({name:'AES-GCM',iv:fixed(iv,12),additionalData:aad(flag),tagLength:128},aes,p));return {iv,ct,vh:await hash(t)};}finally{p.fill(0);t.fill(0)}}
export async function open(ct,iv,key,flag,pw){if(!(ct instanceof Uint8Array)||ct.length<17||ct.length>40016)throw Error('cipher length');const {aes}=await derive(key,flag,pw);const p=await s.decrypt({name:'AES-GCM',iv:fixed(iv,12),additionalData:aad(flag),tagLength:128},aes,ct);return note(new TextDecoder('utf-8',{fatal:true,ignoreBOM:true}).decode(p));}
