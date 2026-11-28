import 'dart:typed_data';
import 'package:excel/excel.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ble_attendance/services/exam_excel_import.dart';

Uint8List questionWorkbook(
  List<List<CellValue?>> rows, {
  List<String>? headers,
}) {
  final b = Excel.createExcel();
  b['Questions'].appendRow(
    (headers ?? ExamExcelImport.headers).map((h) => TextCellValue(h)).toList(),
  );
  for (final r in rows) {
    b['Questions'].appendRow(r);
  }
  b.delete('Sheet1');
  return Uint8List.fromList(b.encode()!);
}

List<CellValue?> questionRow({
  String subject = 'MATH',
  String text = 'What is 2 + 2?',
  String answer = 'B',
  CellValue? points,
  constDiff = 'medium',
}) => [
  TextCellValue(subject),
  TextCellValue(text),
  TextCellValue('3'),
  TextCellValue('4'),
  TextCellValue('5'),
  TextCellValue('6'),
  TextCellValue(answer),
  points ?? IntCellValue(1),
  TextCellValue('Arithmetic'),
  TextCellValue(constDiff),
];
void main() {
  test(
    'download template has the required headers and no sample question to accidentally import',
    () {
      final b = Excel.decodeBytes(ExamExcelImport.template('MATH'));
      expect(b.tables.keys, containsAll(['Questions', 'Instructions']));
      expect(b['Questions'].rows.length, 1);
      expect(
        b['Questions'].rows.first.map((c) => '${c?.value}'),
        ExamExcelImport.headers,
      );
      expect(
        ExamExcelImport.parse(
          ExamExcelImport.template('MATH'),
          'MATH',
        ).canImport,
        isFalse,
      );
    },
  );
  test(
    '50-row Excel pool preserves answer keys, topics and points for preview',
    () {
      final bytes = questionWorkbook([
        for (var i = 0; i < 50; i++) questionRow(text: 'Question ${i + 1}'),
      ]);
      final result = ExamExcelImport.parse(bytes, 'MATH');
      expect(result.canImport, isTrue);
      expect(result.questions.length, 50);
      expect(result.questions.first.correctChoiceIndex, 1);
      expect(result.questions.first.topic, 'Arithmetic');
      expect(result.questions.first.points, 1);
      expect(result.questions.first.difficulty, 'medium');
    },
  );
  test(
    'wrong subject, invalid answer, fractional points and difficulty identify the original Excel row',
    () {
      final result = ExamExcelImport.parse(
        questionWorkbook([
          questionRow(
            subject: 'SCI',
            answer: 'E',
            points: DoubleCellValue(1.5),
            constDiff: 'expert',
          ),
        ]),
        'MATH',
      );
      expect(result.canImport, isFalse);
      expect(result.rows.single.number, 2);
      expect(
        result.rows.single.errors.join(' '),
        contains('Subject Code must be MATH'),
      );
      expect(result.rows.single.errors.join(' '), contains('Correct Answer'));
      expect(result.rows.single.errors.join(' '), contains('Points'));
      expect(result.rows.single.errors.join(' '), contains('Difficulty'));
    },
  );
  test(
    'duplicate question texts in the file or current editor pool block import',
    () {
      final bytes = questionWorkbook([
        questionRow(),
        questionRow(text: ' WHAT IS 2 + 2? '),
      ]);
      expect(
        ExamExcelImport.parse(bytes, 'MATH').rows.last.errors.join(),
        contains('Duplicate'),
      );
      expect(
        ExamExcelImport.parse(
          questionWorkbook([questionRow()]),
          'MATH',
          existingTexts: {'what is 2 + 2?'},
        ).canImport,
        isFalse,
      );
    },
  );
  test('formulas are rejected rather than evaluated', () {
    final row = questionRow();
    row[1] = FormulaCellValue('1+1');
    final result = ExamExcelImport.parse(questionWorkbook([row]), 'MATH');
    expect(result.canImport, isFalse);
    expect(result.rows.single.errors.join(), contains('formula'));
  });
  test(
    'blank choices, duplicate choices, missing headers and malformed workbooks fail safely',
    () {
      final row = questionRow();
      row[2] = TextCellValue('');
      row[3] = TextCellValue('');
      expect(
        ExamExcelImport.parse(questionWorkbook([row]), 'MATH').canImport,
        isFalse,
      );
      expect(
        ExamExcelImport.parse(
          questionWorkbook([], headers: ['Question']),
          'MATH',
        ).errors.join(),
        contains('Missing header'),
      );
      expect(
        ExamExcelImport.parse(Uint8List.fromList([1, 2, 3]), 'MATH').canImport,
        isFalse,
      );
      expect(
        ExamExcelImport.parse(
          Uint8List(ExamExcelImport.maxBytes + 1),
          'MATH',
        ).canImport,
        isFalse,
      );
    },
  );
  test('case/whitespace matching and integral numeric points are accepted', () {
    final result = ExamExcelImport.parse(
      questionWorkbook([
        questionRow(
          subject: ' math ',
          answer: 'b',
          points: DoubleCellValue(2.0),
          constDiff: 'HARD',
        ),
      ]),
      'MATH',
    );
    expect(result.canImport, isTrue);
    expect(result.questions.single.points, 2);
    expect(result.questions.single.difficulty, 'hard');
  });
}
