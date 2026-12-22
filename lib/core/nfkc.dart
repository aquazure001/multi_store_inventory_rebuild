// NFKC正規化。ウェブ(本番)はブラウザ標準を使い、Re,stArt AI(Node)と同じ結果にする。
export 'nfkc_vm.dart' if (dart.library.js_interop) 'nfkc_web.dart';
