import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import '../services/exam_excel_import.dart';
import '../services/exam_service.dart';
import '../util/user_error_message.dart';

Future<void> downloadExamTemplate(BuildContext context, String code) async {
  try {
    await FilePicker.platform.saveFile(
      fileName: 'exam-question-template.xlsx',
      type: FileType.custom,
      allowedExtensions: ['xlsx'],
      bytes: ExamExcelImport.template(code),
    );
  } catch (_) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Could not save the template. Please retry.'),
        ),
      );
    }
  }
}

Future<List<ExamQuestionDraft>?> importExamExcel(
  BuildContext context,
  String code, {
  Set<String> existingTexts = const {},
}) async {
  try {
    final selected = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['xlsx'],
      withReadStream: true,
    );
    if (selected == null || !context.mounted) return null;
    final file = selected.files.single;
    if (!file.name.toLowerCase().endsWith('.xlsx')) {
      throw StateError(
        'Choose an .xlsx workbook. Download the current template from the exam library and save it as .xlsx before importing.',
      );
    }
    if (file.size > ExamExcelImport.maxBytes) {
      throw StateError('Select a .xlsx workbook up to 5 MB.');
    }
    var bytes = file.bytes;
    if (bytes == null && file.readStream != null) {
      final builder = BytesBuilder();
      await for (final chunk in file.readStream!) {
        if (builder.length + chunk.length > ExamExcelImport.maxBytes) {
          throw StateError('The workbook exceeds 5 MB.');
        }
        builder.add(chunk);
      }
      bytes = builder.takeBytes();
    }
    if (bytes == null) {
      throw StateError('Could not read the selected workbook.');
    }
    final preview = ExamExcelImport.parse(
      bytes,
      code,
      existingTexts: existingTexts,
    );
    if (!context.mounted) return null;
    return await showDialog<List<ExamQuestionDraft>>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          preview.errors.isEmpty
              ? 'Import preview - ${preview.rows.length} questions'
              : 'Workbook could not be imported',
        ),
        content: SizedBox(
          width: 650,
          height: 450,
          child: ListView(
            children: [
              Text(
                preview.rows.isEmpty
                    ? 'Nothing has been saved. Check the workbook message below, then download a fresh template or correct the file and try again.'
                    : 'Review questions and answer keys before importing. Fix marked rows in Excel and upload again; nothing is saved until you confirm.',
              ),
              for (final error in preview.errors)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    error,
                    style: TextStyle(color: Theme.of(ctx).colorScheme.error),
                  ),
                ),
              for (final row in preview.rows)
                ExpansionTile(
                  title: Text(
                    'Row ${row.number}: ${row.question.questionText}',
                  ),
                  subtitle: Text(
                    row.errors.isEmpty
                        ? 'Ready · ${row.question.points} points · ${row.question.difficulty}'
                        : row.errors.join('\n'),
                  ),
                  children: [
                    for (var i = 0; i < row.question.choices.length; i++)
                      ListTile(
                        title: Text(
                          '${String.fromCharCode(65 + i)}. ${row.question.choices[i].text}',
                        ),
                        trailing: i == row.question.correctChoiceIndex
                            ? const Icon(Icons.check)
                            : null,
                      ),
                  ],
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: preview.canImport
                ? () => Navigator.pop(ctx, preview.questions)
                : null,
            child: Text('Import ${preview.rows.length} questions'),
          ),
        ],
      ),
    );
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Could not import file: ${userErrorMessage(e)}'),
        ),
      );
    }
    return null;
  }
}
