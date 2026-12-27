// 特別発注のセキュリティルールのテスト。
//   cd test/firestore-rules && npm install && npm test
const fs = require('fs');
const path = require('path');
const { test, before, beforeEach, after } = require('node:test');
const {
  initializeTestEnvironment,
  assertSucceeds,
  assertFails,
} = require('@firebase/rules-unit-testing');
const {
  doc, collection, getDoc, getDocs, setDoc, updateDoc, deleteDoc,
  query, where, serverTimestamp, deleteField, writeBatch,
} = require('firebase/firestore');

const SUPER = 're.start.niigata@gmail.com';
const MAIN = 'inventory_shared_v1/org_o1__special_orders';
let env;

const as = (uid, email = `${uid}@example.com`) =>
  env.authenticatedContext(uid, { email, firebase: { sign_in_provider: 'password' } }).firestore();
const staff = () => as('staff');
const admin = () => as('orgadmin');
const superAdmin = () => as('boss', SUPER);

const order = (over = {}) => ({
  id: 'c1', kind: 'homeCare', itemId: 'i1', lotKey: 'k', itemCode: '1641',
  itemName: 'セット', customerCode: '100', customerName: '顧客', storeId: 's1',
  storeName: '本店', staffName: '担当', qty: 1, lottery: 'undecided',
  reserved: false, delivered: false, paid: false, orderedAt: new Date(),
  ...over,
});

const newOrder = (over = {}) => order({
  id: 'n1', orderedAt: serverTimestamp(),
  createdBy: 'staff', createdByName: 'すたっふ', ...over,
});

const turnOn = (flag, over = {}) => ({
  [flag]: true,
  [`${flag}By`]: 'staff',
  [`${flag}ByName`]: 'すたっふ',
  [`${flag}At`]: serverTimestamp(),
  ...over,
});

const ref = (db, id) => doc(db, `${MAIN}/customer_orders/${id}`);

before(async () => {
  env = await initializeTestEnvironment({
    projectId: 'demo-special-orders',
    firestore: {
      rules: fs.readFileSync(path.join(__dirname, '../../firestore.rules'), 'utf8'),
    },
  });
});

after(async () => env.cleanup());

beforeEach(async () => {
  await env.clearFirestore();
  await env.withSecurityRulesDisabled(async (context) => {
    const db = context.firestore();
    const user = (uid, role, storeIds, nickname) =>
      setDoc(doc(db, `users/${uid}`), { orgId: 'o1', role, storeIds, nickname });
    await user('staff', 'member', ['s1'], 'すたっふ');
    await user('orgadmin', 'admin', [], 'かんり');
    await setDoc(doc(db, MAIN), { items: [] });
    await setDoc(ref(db, 'c1'), order());
    await setDoc(ref(db, 'c2'), order({ id: 'c2', storeId: 's2' }));
    await setDoc(ref(db, 'lost'), order({ id: 'lost', lottery: 'lost' }));
    await setDoc(ref(db, 'done'), order({ id: 'done', reserved: true, delivered: true, paid: true }));
  });
});

test('スタッフは所属店舗の希望だけを読める', async () => {
  const orders = collection(staff(), `${MAIN}/customer_orders`);
  await assertSucceeds(getDocs(query(orders, where('storeId', 'in', ['s1']))));
  await assertSucceeds(getDoc(ref(staff(), 'c1')));
  await assertFails(getDoc(ref(staff(), 'c2')));
  await assertFails(getDocs(orders));
  await assertFails(getDocs(query(orders, where('storeId', 'in', ['s1', 's2']))));
});

test('組織adminと統括管理者は全店舗の希望を読める', async () => {
  await assertSucceeds(getDocs(collection(admin(), `${MAIN}/customer_orders`)));
  await assertSucceeds(getDocs(collection(superAdmin(), `${MAIN}/customer_orders`)));
});

test('他の組織の人は読み書きできない', async () => {
  await env.withSecurityRulesDisabled((c) =>
    setDoc(doc(c.firestore(), 'users/other'), { orgId: 'o2', role: 'admin' }));
  await assertFails(getDoc(ref(as('other'), 'c1')));
  await assertFails(setDoc(ref(as('other'), 'x'), newOrder({ id: 'x', createdBy: 'other' })));
});

test('スタッフは所属店舗の希望を新規登録できる', async () => {
  await assertSucceeds(setDoc(ref(staff(), 'n1'), newOrder()));
});

test('スタッフは他店舗・ONの状態・抽選結果つきでは登録できない', async () => {
  await assertFails(setDoc(ref(staff(), 'n1'), newOrder({ storeId: 's2' })));
  await assertFails(setDoc(ref(staff(), 'n1'), newOrder({ paid: true })));
  await assertFails(setDoc(ref(staff(), 'n1'), newOrder({ lottery: 'won' })));
  await assertFails(setDoc(ref(staff(), 'n1'), newOrder({ qty: 0 })));
  await assertFails(setDoc(ref(staff(), 'n1'), newOrder({ createdBy: 'boss' })));
  await assertFails(setDoc(ref(staff(), 'n1'), newOrder({ orderedAt: new Date(2020, 0, 1) })));
});

test('スタッフは3つのフラグをONにできる（入金はお渡し前でも可）', async () => {
  await assertSucceeds(updateDoc(ref(staff(), 'c1'), turnOn('paid')));
  await assertSucceeds(updateDoc(ref(staff(), 'c1'), turnOn('reserved')));
  await assertSucceeds(updateDoc(ref(staff(), 'c1'), turnOn('delivered')));
});

test('スタッフは取り消し（OFF）できない', async () => {
  for (const flag of ['reserved', 'delivered', 'paid']) {
    await assertFails(updateDoc(ref(staff(), 'done'), turnOn(flag, { [flag]: false })));
    await assertFails(updateDoc(ref(staff(), 'done'), { [flag]: deleteField() }));
  }
});

test('スタッフは実行者の偽装や他の項目の変更ができない', async () => {
  const db = staff();
  await assertFails(updateDoc(ref(db, 'c1'), turnOn('paid', { paidBy: 'boss' })));
  await assertFails(updateDoc(ref(db, 'c1'), turnOn('paid', { paidByName: 'かんり' })));
  await assertFails(updateDoc(ref(db, 'c1'), turnOn('paid', { paidAt: new Date(2020, 0, 1) })));
  await assertFails(updateDoc(ref(db, 'c1'), turnOn('paid', { qty: 9 })));
  await assertFails(updateDoc(ref(db, 'c1'), { qty: 9 }));
  await assertFails(updateDoc(ref(db, 'c1'), { lottery: 'won' }));
  await assertFails(updateDoc(ref(db, 'c2'), turnOn('paid')));
  await assertFails(deleteDoc(ref(db, 'c1')));
});

test('不当選は取り分け・お渡し不可（統括管理者でも）', async () => {
  await assertFails(updateDoc(ref(staff(), 'lost'), turnOn('reserved')));
  await assertFails(updateDoc(ref(staff(), 'lost'), turnOn('delivered')));
  await assertFails(updateDoc(ref(superAdmin(), 'lost'), { delivered: true }));
  await assertFails(updateDoc(ref(superAdmin(), 'done'), { lottery: 'lost' }));
  await assertSucceeds(updateDoc(ref(staff(), 'lost'), turnOn('paid')));
});

test('組織adminもスタッフと同じ操作だけ', async () => {
  await assertFails(updateDoc(ref(admin(), 'done'), { paid: false }));
  await assertFails(updateDoc(ref(admin(), 'c1'), { lottery: 'won' }));
  await assertFails(deleteDoc(ref(admin(), 'c1')));
  await assertFails(setDoc(doc(admin(), MAIN), { items: [] }, { merge: true }));
});

test('統括管理者は抽選結果・変更・取り消し・削除ができる', async () => {
  const db = superAdmin();
  await assertSucceeds(updateDoc(ref(db, 'c1'), { lottery: 'won', qty: 3 }));
  await assertSucceeds(updateDoc(ref(db, 'done'), { delivered: false, paid: false }));
  await assertSucceeds(deleteDoc(ref(db, 'c2')));
});

test('発注期間・発注数のドキュメントは統括管理者だけが書ける', async () => {
  await assertSucceeds(getDoc(doc(staff(), MAIN)));
  await assertFails(setDoc(doc(staff(), MAIN), { items: [1] }, { merge: true }));
  await assertFails(updateDoc(doc(staff(), MAIN), { homeCareLots: {} }));
  await assertFails(deleteDoc(doc(staff(), MAIN)));
  await assertFails(setDoc(doc(staff(), `${MAIN}/entries/e1`), { a: 1 }));
  await assertSucceeds(setDoc(doc(superAdmin(), MAIN), { items: [] }, { merge: true }));
});

test('組織から外された人は、管理者として戻れない', async () => {
  await env.withSecurityRulesDisabled(async (c) => {
    const db = c.firestore();
    await setDoc(doc(db, 'orgs/o1'), { createdBy: 'boss' });
    await setDoc(doc(db, 'users/removed'), { orgId: '', role: 'admin' });
  });
  const me = doc(as('removed'), 'users/removed');
  await assertFails(updateDoc(me, { orgId: 'o1' }));
  await assertFails(updateDoc(me, { orgId: 'o1', role: 'admin' }));
  await assertFails(updateDoc(me, { orgId: 'o1', role: 'member' }));
  // 退会して作り直しても同じ。
  await assertSucceeds(deleteDoc(me));
  await assertFails(setDoc(me, { orgId: 'o1', role: 'admin' }));
  await assertFails(setDoc(me, { orgId: 'o1', role: 'member' }));
});

test('旧データ（全店舗の顧客情報）は統括管理者だけが扱える', async () => {
  const legacy = (db) => doc(db, `${MAIN}/private/legacy`);
  await assertSucceeds(setDoc(legacy(superAdmin()), { homeCareCustomerOrders: {} }));
  await assertSucceeds(getDoc(legacy(superAdmin())));
  await assertFails(getDoc(legacy(staff())));
  await assertFails(getDoc(legacy(admin())));
  await assertFails(setDoc(legacy(admin()), {}));
});

// ── 招待コード ──
const CODE = 'abcdefgh2345';
const NEXT = 'mnpqrstu6789';
const invite = (orgId) => ({ orgId, createdBy: 'orgadmin', createdAt: serverTimestamp() });

async function seedInvites() {
  await env.withSecurityRulesDisabled(async (c) => {
    const db = c.firestore();
    await setDoc(doc(db, 'orgs/o1'), { createdBy: 'boss' });
    await setDoc(doc(db, 'orgs/o2'), { createdBy: 'boss' });
    await setDoc(doc(db, `org_invites/${CODE}`), invite('o1'));
  });
}

// アプリの参加操作と同じ書き込み。
function join(uid, orgId, code, role = 'member') {
  const db = as(uid);
  const batch = writeBatch(db);
  batch.set(doc(db, `org_joins/${uid}`), { code });
  batch.set(doc(db, `users/${uid}`), { orgId, role, nickname: uid });
  return batch.commit();
}

test('招待コードがないと参加できない', async () => {
  await seedInvites();
  await assertFails(setDoc(doc(as('x'), 'users/x'), { orgId: 'o1', role: 'member' }));
  await assertFails(join('x', 'o1', 'zzzzzzzz9999'));
  await assertFails(join('x', 'o1', 'o1'));
  await assertFails(join('x', 'o2', CODE));
  await assertFails(join('x', 'o1', CODE, 'admin'));
  await assertSucceeds(join('x', 'o1', CODE));
});

test('参加するときに所属店舗を自分で指定できない', async () => {
  await seedInvites();
  const db = as('x');
  const withStores = () => {
    const batch = writeBatch(db);
    batch.set(doc(db, 'org_joins/x'), { code: CODE });
    batch.set(doc(db, 'users/x'), { orgId: 'o1', role: 'member', storeIds: ['s1'] });
    return batch.commit();
  };
  await assertFails(withStores());
  // 無所属のうちに仕込んでから参加することもできない。
  await assertSucceeds(setDoc(doc(db, 'users/x'), { orgId: '', role: 'member', storeIds: ['s1'] }));
  await assertSucceeds(setDoc(doc(db, 'org_joins/x'), { code: CODE }));
  await assertFails(updateDoc(doc(db, 'users/x'), { orgId: 'o1' }));
});

test('脱退した人は有効なコードで戻れる', async () => {
  await seedInvites();
  await assertSucceeds(join('x', 'o1', CODE));
  const me = doc(as('x'), 'users/x');
  await assertSucceeds(updateDoc(me, { orgId: '', role: 'admin' }));
  await assertSucceeds(updateDoc(me, { orgId: 'o1', role: 'member' }));
});

test('招待コードの一覧・作成・削除は自組織の管理者だけ', async () => {
  await seedInvites();
  const list = (db) =>
    getDocs(query(collection(db, 'org_invites'), where('orgId', '==', 'o1')));
  await assertSucceeds(list(admin()));
  await assertSucceeds(list(superAdmin()));
  await assertFails(list(staff()));
  await assertFails(getDocs(collection(admin(), 'org_invites')));
  await assertFails(setDoc(doc(staff(), `org_invites/${NEXT}`), invite('o1')));
  await assertFails(setDoc(doc(admin(), `org_invites/${NEXT}`), invite('o2')));
  await assertFails(setDoc(doc(admin(), 'org_invites/short'), invite('o1')));
  await assertFails(deleteDoc(doc(staff(), `org_invites/${CODE}`)));
  await assertFails(updateDoc(doc(admin(), `org_invites/${CODE}`), { orgId: 'o2' }));
  await assertFails(getDoc(doc(admin(), 'org_joins/orgadmin')));
});

test('メンバーを削除するとコードが変わり、戻れない', async () => {
  await seedInvites();
  await assertSucceeds(join('x', 'o1', CODE));
  const db = admin();
  const batch = writeBatch(db);
  batch.delete(doc(db, `org_invites/${CODE}`));
  batch.set(doc(db, `org_invites/${NEXT}`), invite('o1'));
  batch.update(doc(db, 'users/x'), { orgId: '', role: 'admin' });
  await assertSucceeds(batch.commit());
  // 前回の org_joins が残っていても、古いコードは使えない。
  await assertFails(updateDoc(doc(as('x'), 'users/x'), { orgId: 'o1', role: 'member' }));
  await assertFails(join('x', 'o1', CODE));
});

test('新しい組織は作れる。記号入りのIDや残ったデータの組織IDは使えない', async () => {
  await env.withSecurityRulesDisabled((c) =>
    setDoc(doc(c.firestore(), 'inventory_shared_v1/org_orphan__stores'), { items: [] }));
  const db = as('newbie');
  const create = (id) => setDoc(doc(db, `orgs/${id}`), { createdBy: 'newbie' });
  await assertFails(create('.*'));
  await assertFails(create('o1__x'));
  await assertFails(create('orphan'));
  await assertFails(setDoc(doc(db, 'orgs/mine'), { createdBy: 'boss' }));
  await assertSucceeds(create('mine'));
  await assertSucceeds(setDoc(doc(db, 'users/newbie'), { orgId: 'mine', role: 'admin' }));
});

test('スタッフは自分の所属店舗を増やせない', async () => {
  await assertFails(updateDoc(doc(staff(), 'users/staff'), { storeIds: ['s1', 's2'] }));
  await assertSucceeds(updateDoc(doc(staff(), 'users/staff'), { nickname: '別名' }));
  await assertSucceeds(updateDoc(doc(admin(), 'users/staff'), { storeIds: ['s2'] }));
});
