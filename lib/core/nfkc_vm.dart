import 'package:unorm_dart/unorm_dart.dart' as unorm;

/// テストなどウェブ以外で使う代替。新しい一部の文字はウェブ版と結果が違うことがある。
String nfkc(String value) => unorm.nfkc(value);
