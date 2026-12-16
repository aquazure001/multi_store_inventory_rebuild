# 特別発注の本番反映手順

営業時間外に、統括管理者の画面を閉じた状態で続けて実行する。
ルール反映からアプリ反映までの間、特別発注の画面は使えない。

1. バックアップ: `cd scripts/firestore-backup && FIRESTORE_ORG_PREFIX=org_ node backup.js`
2. 確認のみ: `node scripts/special-order/migrate.js`
3. ルール反映: `firebase deploy --only firestore:rules`
   （組織への参加・作成の制限と、所属店舗の書き換え禁止も同時に有効になる）
   （ここから旧アプリでの特別発注の書き込みは失敗するので、移行元が変わらない）
4. 移行: `node scripts/special-order/migrate.js --apply`（「照合OK」が2回出ることを確認）
5. アプリ反映: `scripts/build-web-release.sh` のあと `firebase deploy --only hosting`
6. 統括管理者とスタッフでログインして件数と表示を確認

移行は顧客の希望を `customer_orders` へコピーしたあと、顧客情報を含む旧データ
（ホームケア・新商品の希望、お渡し履歴）を `special_orders/private/legacy` へ
内容を変えずに移す（本体はスタッフも読めるため）。移行後の再実行は未作成の分だけを
コピーし、作成済みの分は上書きしない。

戻す場合は `node scripts/special-order/migrate.js --restore` で旧データを元へ戻してから、
アプリとルールを前の版に戻す。移行後に新アプリで入力した内容は
`customer_orders` にだけあり、旧アプリには表示されない。

## 招待コード（同じ反映に含まれる）

ルールとアプリを両方反映するまで、新しい参加はできない（参加済みの人には影響しない）。
反映後、管理者が「組織管理」を開くと新しい招待コードが自動で作られる。
今までの招待コードと組織IDでは参加できなくなるので、参加予定の人には新しいコードを伝える。
