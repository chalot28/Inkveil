import 'dart:convert';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:note/services/document_parser_service.dart';

Uint8List _zipFiles(Map<String, String> entries) {
  final archive = Archive();
  for (final e in entries.entries) {
    final bytes = utf8.encode(e.value);
    archive.addFile(ArchiveFile(e.key, bytes.length, bytes));
  }
  return Uint8List.fromList(ZipEncoder().encode(archive)!);
}

void main() {
  group('DocumentParserService - DOCX', () {
    test('Parses headings, Vietnamese paragraphs, bullets, and tables', () {
      const docXml = '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
  <w:body>
    <w:p>
      <w:pPr><w:pStyle w:val="Heading1"/></w:pPr>
      <w:r><w:t>Báo cáo tổng kết quý 3</w:t></w:r>
    </w:p>
    <w:p>
      <w:r><w:t>Doanh thu đạt 12,5 tỷ đồng trong quý 3.</w:t></w:r>
    </w:p>
    <w:p>
      <w:pPr><w:numPr><w:ilvl w:val="0"/></w:numPr></w:pPr>
      <w:r><w:t>Tối ưu tốc độ đồng bộ</w:t></w:r>
    </w:p>
    <w:tbl>
      <w:tr>
        <w:tc><w:p><w:r><w:t>Hạng mục</w:t></w:r></w:p></w:tc>
        <w:tc><w:p><w:r><w:t>Chi phí</w:t></w:r></w:p></w:tc>
      </w:tr>
      <w:tr>
        <w:tc><w:p><w:r><w:t>Server</w:t></w:r></w:p></w:tc>
        <w:tc><w:p><w:r><w:t>5.000.000đ</w:t></w:r></w:p></w:tc>
      </w:tr>
    </w:tbl>
  </w:body>
</w:document>''';

      final bytes = _zipFiles({'word/document.xml': docXml});
      final parsed = DocumentParserService.parseDocxBytes(bytes);

      expect(parsed.blocks.length, 4);
      expect(parsed.blocks[0].type, DocxBlockType.heading1);
      expect(parsed.blocks[0].text, 'Báo cáo tổng kết quý 3');
      expect(parsed.blocks[1].type, DocxBlockType.paragraph);
      expect(parsed.blocks[2].type, DocxBlockType.bullet);
      expect(parsed.blocks[3].type, DocxBlockType.table);
      expect(parsed.blocks[3].rows.length, 2);
      expect(parsed.blocks[3].rows[1][1], '5.000.000đ');
      expect(parsed.chunks, isNotEmpty);
      expect(parsed.chunks.first.heading, 'Báo cáo tổng kết quý 3');
      expect(parsed.chunks.first.content, contains('5.000.000đ'));
    });

    test('Throws FormatException on invalid DOCX archive', () {
      final invalidBytes = _zipFiles({'random.txt': 'hello'});
      expect(
        () => DocumentParserService.parseDocxBytes(invalidBytes),
        throwsFormatException,
      );
    });
  });

  group('DocumentParserService - XLSX', () {
    test('Parses multiple sheets, shared strings, numbers, and sparse columns', () {
      const wbXml = '''<?xml version="1.0" encoding="UTF-8"?>
<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"
          xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
  <sheets>
    <sheet name="DoanhThu" sheetId="1" r:id="rId1"/>
    <sheet name="NhanSu" sheetId="2" r:id="rId2"/>
  </sheets>
</workbook>''';

      const relsXml = '''<?xml version="1.0" encoding="UTF-8"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Target="worksheets/sheet1.xml"/>
  <Relationship Id="rId2" Target="worksheets/sheet2.xml"/>
</Relationships>''';

      const sstXml = '''<?xml version="1.0" encoding="UTF-8"?>
<sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
  <si><t>Tháng</t></si>
  <si><t>Doanh thu</t></si>
  <si><t>Ghi chú</t></si>
  <si><t>Tháng 9</t></si>
  <si><t>Đạt KPI</t></si>
  <si><t>Họ tên</t></si>
  <si><t>Nguyễn Văn A</t></si>
</sst>''';

      const sheet1Xml = '''<?xml version="1.0" encoding="UTF-8"?>
<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
  <sheetData>
    <row r="1">
      <c r="A1" t="s"><v>0</v></c>
      <c r="B1" t="s"><v>1</v></c>
      <c r="D1" t="s"><v>2</v></c>
    </row>
    <row r="2">
      <c r="A2" t="s"><v>3</v></c>
      <c r="B2"><v>15000000</v></c>
      <c r="D2" t="s"><v>4</v></c>
    </row>
  </sheetData>
</worksheet>''';

      const sheet2Xml = '''<?xml version="1.0" encoding="UTF-8"?>
<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
  <sheetData>
    <row r="1">
      <c r="A1" t="s"><v>5</v></c>
    </row>
    <row r="2">
      <c r="A2" t="s"><v>6</v></c>
    </row>
  </sheetData>
</worksheet>''';

      final bytes = _zipFiles({
        'xl/workbook.xml': wbXml,
        'xl/_rels/workbook.xml.rels': relsXml,
        'xl/sharedStrings.xml': sstXml,
        'xl/worksheets/sheet1.xml': sheet1Xml,
        'xl/worksheets/sheet2.xml': sheet2Xml,
      });

      final parsed = DocumentParserService.parseXlsxBytes(bytes);

      expect(parsed.sheets.length, 2);
      expect(parsed.sheets[0].name, 'DoanhThu');
      expect(parsed.sheets[0].columnCount, 4); // A..D sparse handled properly
      expect(parsed.sheets[0].rows[1][0], 'Tháng 9');
      expect(parsed.sheets[0].rows[1][1], '15000000');
      expect(parsed.sheets[0].rows[1][2], ''); // empty C column preserved
      expect(parsed.sheets[0].rows[1][3], 'Đạt KPI');

      expect(parsed.sheets[1].name, 'NhanSu');
      expect(parsed.sheets[1].rows[1][0], 'Nguyễn Văn A');

      expect(parsed.chunks.any((c) => c.pageOrSheet.contains('DoanhThu')), isTrue);
      expect(parsed.chunks.any((c) => c.pageOrSheet.contains('NhanSu')), isTrue);
    });

    test('Stress test: parses 3000-row XLSX cleanly and fast', () {
      final rowsXml = StringBuffer();
      rowsXml.writeln(
        '<row r="1"><c r="A1" t="inlineStr"><is><t>ID</t></is></c>'
        '<c r="B1" t="inlineStr"><is><t>Sản phẩm</t></is></c>'
        '<c r="C1" t="inlineStr"><is><t>Giá</t></is></c></row>',
      );
      for (var i = 2; i <= 3000; i++) {
        rowsXml.writeln(
          '<row r="$i"><c r="A$i"><v>$i</v></c>'
          '<c r="B$i" t="inlineStr"><is><t>Mặt hàng $i</t></is></c>'
          '<c r="C$i"><v>${i * 1000}</v></c></row>',
        );
      }

      final sheetXml =
          '<?xml version="1.0" encoding="UTF-8"?>'
          '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
          '<sheetData>$rowsXml</sheetData></worksheet>';

      final bytes = _zipFiles({'xl/worksheets/sheet1.xml': sheetXml});

      final sw = Stopwatch()..start();
      final parsed = DocumentParserService.parseXlsxBytes(bytes);
      sw.stop();

      expect(parsed.totalRows, 3000);
      expect(parsed.sheets.first.rows.length, 3000);
      expect(parsed.chunks.length, greaterThan(50));
      expect(sw.elapsedMilliseconds, lessThan(2500));
    });
  });

  group('DocumentParserService - Markdown / Plain Text', () {
    test('Splits markdown by headings and tracks sections', () {
      const md = '''
# Chương 1: Khởi đầu
Giới thiệu về kiến trúc ứng dụng Inkveil.

## Chương 2: Bảo mật
Dữ liệu được mã hóa đầu cuối trên thiết bị người dùng.
''';
      final parsed = DocumentParserService.parsePlainText(md);
      expect(parsed.pageCount, 2);
      expect(parsed.chunks.length, 2);
      expect(parsed.chunks[0].heading, 'Chương 1: Khởi đầu');
      expect(parsed.chunks[1].heading, 'Chương 2: Bảo mật');
    });
  });
}
