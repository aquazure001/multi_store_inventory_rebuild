@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:multi_store_inventory_rebuild/core/master_guard.dart';

/// Re,stArt AI の functions/testdata/master_key_vectors.json と同じ内容の例。
void main() {
  final vectors =
      jsonDecode(
            File('test/fixtures/master_key_vectors.json').readAsStringSync(),
          )
          as Map<String, dynamic>;
  for (final (kind, key) in [
    ('code', normalizeMasterCode),
    ('name', normalizeMasterName),
  ]) {
    test('$kind: Re,stArt AIと共通の例', () {
      for (final p in vectors[kind]['same'] as List) {
        expect(key(p[0] as String), key(p[1] as String), reason: '$p');
      }
      for (final p in vectors[kind]['different'] as List) {
        expect(key(p[0] as String), isNot(key(p[1] as String)), reason: '$p');
      }
    });
  }
}
