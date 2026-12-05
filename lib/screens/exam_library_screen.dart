import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../services/exam_library_service.dart';
import '../services/supabase_service.dart';
import '../util/user_error_message.dart';
import 'create_exam_session_screen.dart';
import 'exam_access_dialog.dart';
import 'exam_import_dialog.dart';

class ExamLibraryScreen extends StatefulWidget {
  const ExamLibraryScreen({
    super.key,
    required this.offering,
    this.mode = 'browse',
  });
  final SubjectOffering offering;

  /// browse, template (return a copy), or questions (return selected drafts).
  final String mode;
  @override
  State<ExamLibraryScreen> createState() => _ExamLibraryScreenState();
}

class _ExamLibraryScreenState extends State<ExamLibraryScreen> {
  final _service = ExamLibraryService();
  final _search = TextEditingController();
  final _selected = <String, ExamQuestionDraft>{};
  List<Map<String, dynamic>> _rows = [];
  bool _busy = false, _bank = false, _share = true;
  int _page = 0, _request = 0;
  String? _error;
  @override
  void initState() {
    super.initState();
    _bank = widget.mode == 'questions';
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (!await ensureExamAccess(
          context,
          role: 'teacher',
          actorId: widget.offering.teacherId,
        ) ||
        !mounted) {
      return;
    }
    final request = ++_request;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await _service.command(
        widget.offering.subjectId,
        _bank ? 'bank' : 'templates',
        data: {'page': _page, 'search': _search.text.trim()},
      );
      final rawRows = result['rows'];
      if (rawRows is! List) {
        throw StateError(
          'The question bank response is missing its question list. Refresh the screen or check the exam-library database migration.',
        );
      }
      if (mounted && request == _request) {
        setState(() {
          _rows = [
            for (final row in rawRows)
              if (row is Map) Map<String, dynamic>.from(row),
          ];
        });
      }
    } catch (e) {
      if (mounted && request == _request) {
        setState(
          () => _error = userErrorMessage(
            e,
            fallback: 'Could not load the exam library. Please retry.',
          ),
        );
      }
    } finally {
      if (mounted && request == _request) setState(() => _busy = false);
    }
  }

  Future<void> _openTemplate(Map<String, dynamic> row) async {
    try {
      final template = await _service.command(
        widget.offering.subjectId,
        'template',
        data: {'id': row['id']},
      );
      if (!mounted) return;
      if (widget.mode == 'template') {
        Navigator.pop(context, template);
        return;
      }
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => CreateExamSessionScreen(
            offering: widget.offering,
            template: template,
          ),
        ),
      );
      if (mounted) await _load();
    } catch (e) {
      if (mounted) {
        setState(
          () => _error = userErrorMessage(
            e,
            fallback: 'Could not save the exam. Please retry.',
          ),
        );
      }
    }
  }

  Future<void> _import() async {
    final questions = await importExamExcel(
      context,
      widget.offering.subjectCode,
    );
    if (questions == null || !mounted) return;
    setState(() => _busy = true);
    try {
      final result = await _service.command(
        widget.offering.subjectId,
        'import',
        data: {
          'questions': questions.map(ExamLibraryService.draftJson).toList(),
          'shared': _share,
        },
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '${result['added']} questions added; ${result['duplicates']} existing questions skipped.',
          ),
        ),
      );
      _page = 0;
      await _load();
    } catch (e) {
      if (mounted) {
        setState(
          () => _error = userErrorMessage(
            e,
            fallback: 'Could not update the exam. Please retry.',
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _questionBankTile(Map<String, dynamic> row) {
    final rawPayload = row['payload'];
    if (rawPayload is! Map) {
      return const ListTile(
        leading: Icon(Icons.error_outline_rounded),
        title: Text('Question data unavailable'),
        subtitle: Text(
          'Refresh the question bank or remove this damaged entry.',
        ),
      );
    }
    final payload = Map<String, dynamic>.from(rawPayload);
    final choices = payload['choices'];
    final valid =
        payload['text'] is String &&
        payload['points'] is num &&
        choices is List &&
        choices.length == 4 &&
        payload['correct_index'] is num;
    if (!valid) {
      return const ListTile(
        leading: Icon(Icons.error_outline_rounded),
        title: Text('Question data is incomplete'),
        subtitle: Text(
          'This entry cannot be added to an exam until it is repaired.',
        ),
      );
    }
    final id = '${row['id'] ?? ''}';
    final key = id.isEmpty ? payload['text'] as String : id;
    return CheckboxListTile(
      value: _selected.containsKey(key),
      onChanged: _busy
          ? null
          : (selected) => setState(() {
              if (selected == true) {
                _selected[key] = ExamLibraryService.draftFromJson(payload);
              } else {
                _selected.remove(key);
              }
            }),
      title: Text(payload['text'] as String),
      subtitle: Text(
        "${row['author_name'] ?? 'Unknown teacher'} | "
        "${row['shared'] == true ? 'Shared' : 'Private'} | "
        "${payload['points']} points | ${payload['difficulty'] ?? 'medium'}",
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text('${widget.offering.subjectCode} — Exam library'),
    ),
    body: SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1000),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  widget.offering.subjectTitle,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
                const Text(
                  'Only teachers assigned to this subject can reuse its shared questions and templates. Reuse creates an independent copy.',
                ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  children: [
                    if (widget.mode == 'browse') ...[
                      ChoiceChip(
                        label: const Text('Exam templates'),
                        selected: !_bank,
                        onSelected: _busy
                            ? null
                            : (_) {
                                setState(() {
                                  _bank = false;
                                  _page = 0;
                                });
                                _load();
                              },
                      ),
                      ChoiceChip(
                        label: const Text('Question bank'),
                        selected: _bank,
                        onSelected: _busy
                            ? null
                            : (_) {
                                setState(() {
                                  _bank = true;
                                  _page = 0;
                                });
                                _load();
                              },
                      ),
                    ],
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _load,
                      icon: const Icon(Icons.refresh),
                      label: const Text('Refresh'),
                    ),
                    OutlinedButton(
                      onPressed: () => downloadExamTemplate(
                        context,
                        widget.offering.subjectCode,
                      ),
                      child: const Text('Download Excel template'),
                    ),
                    if (_bank)
                      FilledButton.icon(
                        onPressed: _busy ? null : _import,
                        icon: const Icon(Icons.upload_file),
                        label: const Text('Import Excel questions'),
                      ),
                  ],
                ),
                if (_bank) ...[
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text(
                      'Share imported questions with subject teachers',
                    ),
                    value: _share,
                    onChanged: _busy ? null : (v) => setState(() => _share = v),
                  ),
                  TextField(
                    controller: _search,
                    decoration: const InputDecoration(
                      labelText: 'Search question bank',
                      prefixIcon: Icon(Icons.search),
                    ),
                    onSubmitted: (_) {
                      _page = 0;
                      _load();
                    },
                  ),
                ],
                if (_busy) const LinearProgressIndicator(),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.all(12),
                    child: Text(_error!),
                  ),
                if (_rows.isEmpty && !_busy)
                  const Padding(
                    padding: EdgeInsets.all(20),
                    child: Text(
                      'No saved content on this page. Create a template or import questions to get started.',
                    ),
                  ),
                for (final r in _rows)
                  Card(
                    child: _bank
                        ? _questionBankTile(r)
                        : ListTile(
                            title: Text('${r['title']}'),
                            subtitle: Text(
                              '${r['author_name']} · ${r['shared'] == true ? 'Shared' : 'Private'} · ${r['questions_per_student']} of ${r['pool_count']} questions',
                            ),
                            trailing: const Icon(Icons.copy_outlined),
                            onTap: _busy ? null : () => _openTemplate(r),
                          ),
                  ),
                if (_bank && _selected.isNotEmpty)
                  FilledButton(
                    onPressed: () {
                      final drafts = _selected.values.toList();
                      if (widget.mode == 'questions') {
                        Navigator.pop(context, drafts);
                      } else {
                        Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) => CreateExamSessionScreen(
                              offering: widget.offering,
                              initialQuestions: drafts,
                            ),
                          ),
                        );
                      }
                    },
                    child: Text('Use ${_selected.length} selected questions'),
                  ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text('Page ${_page + 1}'),
                    OutlinedButton(
                      onPressed: _busy || _page == 0
                          ? null
                          : () {
                              _page--;
                              _load();
                            },
                      child: const Text('Previous'),
                    ),
                    OutlinedButton(
                      onPressed: _busy || _rows.length < 25
                          ? null
                          : () {
                              _page++;
                              _load();
                            },
                      child: const Text('Next'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}
