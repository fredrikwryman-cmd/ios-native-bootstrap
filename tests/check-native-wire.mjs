import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {join} from 'node:path';
import {validate} from './reference-validator.mjs';
const dir=process.argv[2];
assert.ok(dir);
for (const route of ['notes','revoke','open']) {
 for(let i=0;i<4;i++) {
  const raw=readFileSync(join(dir,route+'-'+i+'.json'));
  assert.ok(validate(route,raw),'server rejects native '+route+' fixture '+i);
  console.log('PASS: actual server validator accepts native '+route+' '+i);
  const obj=JSON.parse(raw);
  const reversed=Buffer.from(JSON.stringify(Object.fromEntries(Object.entries(obj).reverse())));
  assert.equal(validate(route,reversed),false);
  console.log('PASS: actual server validator rejects reordered '+route+' '+i);
 }
}
