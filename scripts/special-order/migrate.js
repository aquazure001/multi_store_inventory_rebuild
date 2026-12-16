// 特別発注の顧客の希望を、マップ形式から customer_orders サブコレクションへコピーする。
// 元のデータは変更も削除もしない。何度実行しても、作成済みの分は飛ばす。
//
//   node migrate.js          … 書き込まずに内容と件数を確認
//   node migrate.js --apply  … コピーして、商品ごとの件数・個数を照合
//
// 本番では ../firestore-backup のサービスアカウント鍵を使う。
// FIRESTORE_EMULATOR_HOST を設定するとエミュレータに対して実行する。
const fs = require('fs');
const os = require('os');
const path = require('path');
const admin = require(path.join(__dirname, '../firestore-backup/node_modules/firebase-admin'));

const PROJECT = 'multi-store-inventory-app';
const KEY_DIR = path.join(os.homedir(), 'Documents/multi_store_inventory_backups');
const BACKUP_DIR = process.env.MIGRATION_BACKUP_DIR || KEY_DIR;
const SOURCES = [
  ['homeCareCustomerOrders', 'homeCare'],
  ['newProductCustomerOrders', 'newProduct'],
];
const apply = process.argv.includes('--apply');

const toInt = (v) => Math.max(0, parseInt(v, 10) || 0);
const normalizeName = (s) => String(s || '').trim().replace(/店$/, '');

function convert(id, o, kind, stores) {
  const store = stores.find((s) => normalizeName(s.name) === normalizeName(o.storeName));
  const doc = {
    id,
    kind,
    itemId: String(o.itemId || ''),
    lotKey: String(o.lotKey || o.key || ''),
    itemCode: String(o.itemCode || o.code || ''),
    itemName: String(o.itemName || o.name || ''),
    customerCode: String(o.customerCode || ''),
    customerName: String(o.customerName || ''),
    storeId: store ? store.id : '',
    storeName: store ? store.name : String(o.storeName || ''),
    staffName: '',
    qty: toInt(o.qty),
    lottery: 'undecided',
    reserved: o.reserved === true,
    delivered: o.delivered === true,
    paid: false,
    orderedAt: o.orderedAt || o.at || null,
    migratedFrom: SOURCES.find((s) => s[1] === kind)[0],
  };
  if (o.deliveredAt) doc.deliveredAt = o.deliveredAt;
  return doc;
}

// 商品（ロット）ごとの件数・個数・状態別の個数。
function summarize(rows) {
  const result = {};
  for (const r of rows) {
    const key = `${r.kind} ${r.itemCode}`;
    const s = (result[key] ||= { count: 0, qty: 0, reserved: 0, delivered: 0 });
    s.count += 1;
    s.qty += toInt(r.qty);
    if (r.reserved === true) s.reserved += toInt(r.qty);
    if (r.delivered === true) s.delivered += toInt(r.qty);
  }
  return Object.fromEntries(Object.entries(result).sort());
}

async function main() {
  if (process.env.FIRESTORE_EMULATOR_HOST) {
    admin.initializeApp({ projectId: PROJECT });
  } else {
    const key = require(path.join(KEY_DIR, '.firebase-adminsdk-key.json'));
    admin.initializeApp({ credential: admin.credential.cert(key) });
  }
  const db = admin.firestore();
  const all = await db.collection('inventory_shared_v1').get();
  const targets = all.docs.filter((d) => d.id.startsWith('org_') && d.id.endsWith('__special_orders'));
  let failed = false;

  for (const doc of targets) {
    const orgPrefix = doc.id.replace(/special_orders$/, '');
    const stores = (all.docs.find((d) => d.id === `${orgPrefix}stores`)?.data().items || [])
      .map((s) => ({ id: String(s.id), name: String(s.name) }));
    const data = doc.data();
    const rows = SOURCES.flatMap(([field, kind]) =>
      Object.entries(data[field] || {}).map(([id, o]) => convert(id, o, kind, stores)));
    const itemIds = new Set((data.items || []).map((i) => i.id));

    console.log(`\n=== ${doc.id}: ${rows.length}件`);
    console.table(summarize(rows));
    const noStore = rows.filter((r) => !r.storeId);
    const noQty = rows.filter((r) => r.qty <= 0);
    console.log(`店舗を特定できない: ${noStore.length}件 / 個数が0以下: ${noQty.length}件 / 期間(itemId)が存在しない: ${rows.filter((r) => !itemIds.has(r.itemId)).length}件`);
    if (noStore.length) console.log(noStore.map((r) => `  ${r.id} 「${r.storeName}」`).join('\n'));
    if (!apply) continue;

    fs.mkdirSync(BACKUP_DIR, { recursive: true });
    const stamp = new Date().toISOString().replace(/[:.]/g, '-');
    const backup = path.join(BACKUP_DIR, `${doc.id}_before_migration_${stamp}.json`);
    fs.writeFileSync(backup, JSON.stringify(data, null, 2), { mode: 0o600 });
    console.log(`移行前の内容を保存: ${backup}`);

    const target = doc.ref.collection('customer_orders');
    const existing = new Set((await target.get()).docs.map((d) => d.id));
    let batch = db.batch();
    let pending = 0;
    for (const row of rows.filter((r) => !existing.has(r.id))) {
      batch.create(target.doc(row.id), row);
      if (++pending === 400) {
        await batch.commit();
        batch = db.batch();
        pending = 0;
      }
    }
    if (pending) await batch.commit();

    const copied = (await target.get()).docs.map((d) => d.data()).filter((d) => d.migratedFrom);
    const before = JSON.stringify(summarize(rows));
    const after = JSON.stringify(summarize(copied));
    console.log(`新規コピー: ${rows.filter((r) => !existing.has(r.id)).length}件 / 移行済みの合計: ${copied.length}件`);
    if (before === after) {
      console.log('照合OK: 商品ごとの件数・個数・取り分け・お渡しが一致');
    } else {
      failed = true;
      console.error('照合NG: 移行前後が一致しません');
      console.table(summarize(copied));
    }
  }
  if (!apply) console.log('\n（確認のみ。書き込んでいません）');
  process.exit(failed ? 1 : 0);
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
