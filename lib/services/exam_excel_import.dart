import 'dart:typed_data';
import 'package:excel/excel.dart';
import 'exam_service.dart';

class ExamImportRow {
  ExamImportRow(this.number, this.question, this.errors);
  final int number;
  final ExamQuestionDraft question;
  final List<String> errors;
}

class ExamImportPreview {
  ExamImportPreview(this.rows, this.errors);
  final List<ExamImportRow> rows;
  final List<String> errors;
  bool get canImport =>
      errors.isEmpty && rows.isNotEmpty && rows.every((r) => r.errors.isEmpty);
  List<ExamQuestionDraft> get questions => rows.map((r) => r.question).toList();
}

/// Strict, bounded .xlsx input. Excel formulas are never evaluated or accepted.
class ExamExcelImport {
  static const maxBytes = 5 * 1024 * 1024;
  static const headers = [
    'Subject Code',
    'Question',
    'Choice A',
    'Choice B',
    'Choice C',
    'Choice D',
    'Correct Answer',
    'Points',
    'Topic',
    'Difficulty',
  ];
  static Uint8List template(String subjectCode) {
    final book = Excel.createExcel();
    final sheet = book['Questions'];
    sheet.appendRow(headers.map((s) => TextCellValue(s)).toList());
    final instructions = book['Instructions'];
    for (final line in [
      'Fill the Questions sheet. Do not rename its headers.',
      'Subject Code must be $subjectCode for every question.',
      'One question per row; all four choices must be filled and distinct.',
      'Correct Answer must be A, B, C or D. Points: integer 1 to 100 (blank = 1).',
      'Topic is optional. Difficulty: easy, medium or hard (blank = medium).',
      'Up to 1000 questions, 5 MB. No formulas or duplicate question text.',
      'For a randomized subset, assign equal points to all questions.',
    ]) {
      instructions.appendRow([TextCellValue(line)]);
    }
    book.delete('Sheet1');
    book.setDefaultSheet('Questions');
    return Uint8List.fromList(book.encode()!);
  }

  static ExamImportPreview parse(
    Uint8List bytes,
    String subjectCode, {
    Set<String> existingTexts = const {},
  }) {
    final errors = <String>[];
    final rows = <ExamImportRow>[];
    if (bytes.isEmpty || bytes.length > maxBytes) {
      return ExamImportPreview([], [
        'Choose a nonempty .xlsx file up to 5 MB.',
      ]);
    }
    // An .xlsx file is a ZIP container. This catches legacy .xls files and
    // renamed PDFs/CSVs before the Excel decoder emits an opaque exception.
    if (bytes.length < 4 || bytes[0] != 0x50 || bytes[1] != 0x4b) {
      return ExamImportPreview([], [
        'This file is not a valid .xlsx workbook. Download the template and save it in .xlsx format.',
      ]);
    }
    try {
      final book = Excel.decodeBytes(bytes);
      final sheet = book.tables['Questions'];
      if (sheet == null || sheet.rows.isEmpty) {
        return ExamImportPreview([], [
          'The workbook needs a Questions sheet with the template headers.',
        ]);
      }
      final raw = sheet.rows;
      if (raw.length > 1001) {
        return ExamImportPreview([], [
          'The workbook exceeds 1000 question rows.',
        ]);
      }
      final index = <String, int>{};
      for (var i = 0; i < raw.first.length; i++) {
        final value = raw.first[i]?.value;
        if (value is FormulaCellValue) {
          errors.add('Headers cannot contain formulas.');
        }
        final name = '${value ?? ''}'.trim().toLowerCase();
        if (name.isNotEmpty && index.containsKey(name)) {
          errors.add('Duplicate header: $name.');
        }
        index[name] = i;
      }
      for (final h in headers) {
        if (!index.containsKey(h.toLowerCase())) {
          errors.add('Missing header: $h.');
        }
      }
      if (errors.isNotEmpty) return ExamImportPreview([], errors);
      final seen = existingTexts.map((s) => s.trim().toLowerCase()).toSet();
      for (var i = 1; i < raw.length; i++) {
        final values = raw[i];
        if (values.every(
          (c) => c?.value == null || '${c!.value}'.trim().isEmpty,
        )) {
          continue;
        }
        final rowErrors = <String>[];
        String cell(String name) {
          final col = index[name.toLowerCase()]!;
          final v = col < values.length ? values[col]?.value : null;
          if (v is FormulaCellValue) {
            rowErrors.add('$name contains a formula; use plain values.');
          }
          return '${v ?? ''}'.trim();
        }

        final subject = cell('Subject Code'), text = cell('Question');
        final choices = [
          for (final letter in ['A', 'B', 'C', 'D']) cell('Choice $letter'),
        ];
        final answer = cell('Correct Answer').toUpperCase();
        final pointsText = cell('Points');
        final parsed = pointsText.isEmpty ? 1 : num.tryParse(pointsText);
        final points =
            parsed != null &&
                parsed.isFinite &&
                parsed == parsed.roundToDouble()
            ? parsed.toInt()
            : 0;
        final topic = cell('Topic'),
            difficulty = cell('Difficulty').toLowerCase();
        if (subject.toLowerCase() != subjectCode.trim().toLowerCase()) {
          rowErrors.add('Subject Code must be $subjectCode.');
        }
        if (text.isEmpty || text.length > 10000) {
          rowErrors.add('Question needs 1 to 10000 characters.');
        }
        if (choices.any((c) => c.isEmpty || c.length > 2000)) {
          rowErrors.add(
            'Fill all four choices (maximum 2000 characters each).',
          );
        }
        if (choices.map((c) => c.toLowerCase()).toSet().length != 4) {
          rowErrors.add('Choices must be distinct.');
        }
        if (!['A', 'B', 'C', 'D'].contains(answer)) {
          rowErrors.add('Correct Answer must be A, B, C or D.');
        }
        if (points < 1 || points > 100) {
          rowErrors.add('Points must be an integer from 1 to 100.');
        }
        if (difficulty.isNotEmpty &&
            !['easy', 'medium', 'hard'].contains(difficulty)) {
          rowErrors.add('Difficulty must be easy, medium or hard.');
        }
        if (text.isNotEmpty && !seen.add(text.toLowerCase())) {
          rowErrors.add(
            'Duplicate question text in this file or current pool.',
          );
        }
        rows.add(
          ExamImportRow(
            i + 1,
            ExamQuestionDraft(
              questionText: text,
              points: points,
              choices: choices.map((c) => ExamChoiceDraft(text: c)).toList(),
              correctChoiceIndex: ['A', 'B', 'C', 'D'].indexOf(answer),
              topic: topic,
              difficulty: difficulty.isEmpty ? 'medium' : difficulty,
            ),
            rowErrors,
          ),
        );
      }
      if (rows.isEmpty) {
        errors.add(
          'No questions found. Fill the Questions sheet, then import again.',
        );
      }
    } catch (_) {
      errors.add(
        'The .xlsx workbook could not be opened. It may be damaged, password-protected, or saved in an unsupported format. Download a fresh template and try again.',
      );
    }
    return ExamImportPreview(rows, errors);
  }
}

