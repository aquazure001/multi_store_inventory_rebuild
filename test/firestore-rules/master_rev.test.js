// masterRev を必須にするルールのテスト(旧版の書き方を再現する)。
const fs = require('fs'), path = require('path');
const { test, before, after, beforeEach } = require('node:test');
const { initializeTestEnvironment, assertSucceeds, assertFails } = require('@firebase/rules-unit-testing');
const { doc, setDoc, updateDoc, deleteDoc, arrayUnion, increment } = require('firebase/firestore');
let env;
const P = (s) => `inventory_shared_v1/org_o1__${s}`;
const admin = () => env.authenticatedContext('orgadmin', { email: 'a@example.com', firebase: { sign_in_provider: 'password' } }).firestore();
const superA = () => env.authenticatedContext('boss', { email: 're.start.niigata@gmail.com', firebase: { sign_in_provider: 'password' } }).firestore();
const d = (s, db = admin()) => doc(db, P(s));
const row = (c) => ({ id: c, code: c, name: '架空' + c });
before(async () => { env = await initializeTestEnvironment({ projectId: 'demo-master-rev', firestore: { rules: fs.readFileSync(path.join(__dirname, '../../firestore.rules'), 'utf8') } }); });
after(async () => env.cleanup());
beforeEach(async () => {
  await env.clearFirestore();
  await env.withSecurityRulesDisabled(async (c) => {
    const db = c.firestore();
    await setDoc(doc(db, 'users/orgadmin'), { orgId: 'o1', role: 'admin' });
    for (const s of ['products', 'testers']) await setDoc(doc(db, P(s)), { items: [row('9001')], masterRev: 3 });
    for (const s of ['special_orders', 'stores', 'orders', 'equipments']) await setDoc(doc(db, P(s)), { items: [row('9001')] });
  });
});
test('旧版: update(items) は拒否', async () => { await assertFails(updateDoc(d('products'), { items: [row('9002')] })); });
test('旧版: arrayUnion(merge) は拒否', async () => { await assertFails(setDoc(d('testers'), { items: arrayUnion(row('9002')) }, { merge: true })); });
test('旧版: 丸ごと set は拒否', async () => { await assertFails(setDoc(d('products'), { items: [] })); });
test('新版: masterRev+1 は許可、同じ番号の2回目は拒否', async () => {
  await assertSucceeds(setDoc(d('products'), { items: [row('9002')], masterRev: 4 }, { merge: true }));
  await assertFails(setDoc(d('products'), { items: [row('9003')], masterRev: 4 }, { merge: true }));
});
test('特別発注: items以外の更新は従来通り、旧版のitems更新は拒否', async () => {
  await assertSucceeds(updateDoc(d('special_orders', superA()), { 'homeCareLots.k': { lotSize: 2 } }));
  await assertFails(updateDoc(d('special_orders', superA()), { items: [] }));
  await assertSucceeds(updateDoc(d('special_orders', superA()), { items: [], masterRev: 1 }));
});
test('対象外の文書は影響なし', async () => { for (const s of ['stores', 'orders', 'equipments']) await assertSucceeds(updateDoc(d(s), { items: [] })); });
test('新規作成・削除は影響なし', async () => {
  await env.withSecurityRulesDisabled(async (c) => deleteDoc(doc(c.firestore(), P('products'))));
  await assertSucceeds(setDoc(d('products'), { items: [] }));
  await assertSucceeds(deleteDoc(d('testers')));
});
test('新版: increment(1) は許可。番号のないマスタは1になる', async () => {
  await assertSucceeds(setDoc(d('products'), { items: [row('9002')], masterRev: increment(1) }, { merge: true }));
  await assertSucceeds(updateDoc(d('special_orders', superA()), { items: [], masterRev: increment(1) }));
});
test('限界: masterRevを進めれば重複した内容も通る', async () => { await assertSucceeds(updateDoc(d('products'), { items: [row('9001'), row('9001')], masterRev: 4 })); });
