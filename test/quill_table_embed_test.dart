import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:note/widgets/quill_table_embed.dart';

void main() {
  group('TableData', () {
    test('creates header row and empty body cells', () {
      final data = TableData.create(rowCount: 3, colCount: 2);
      expect(data.rowCount, 3);
      expect(data.colCount, 2);
      expect(data.rows[0], ['Cột 1', 'Cột 2']);
      expect(data.rows[1], ['', '']);
    });

    test('round-trips through JSON and supports edits', () {
      var data = TableData.create(rowCount: 2, colCount: 2);
      data = data.copyWithCell(1, 0, 'Xin chào').addRow().addColumn();

      final jsonStr = jsonEncode(data.toJson());
      final restored = TableData.fromJsonString(jsonStr);

      expect(restored.rowCount, 3);
      expect(restored.colCount, 3);
      expect(restored.rows[1][0], 'Xin chào');
      expect(restored.rows[0][2], 'Cột 3');
    });

    test('handles malformed JSON gracefully', () {
      final fallback = TableData.fromJsonString('not-valid-json');
      expect(fallback.rowCount, 2);
      expect(fallback.colCount, 2);
    });

    test('guards minimum 1x1 table dimensions', () {
      final oneByOne = TableData.create(rowCount: 1, colCount: 1);
      expect(oneByOne.removeLastRow().rowCount, 1);
      expect(oneByOne.removeLastColumn().colCount, 1);
    });
  });
}
