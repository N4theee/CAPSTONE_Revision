import 'package:supabase_flutter/supabase_flutter.dart';
import 'exam_access_service.dart';
import 'exam_service.dart';

class ExamLibraryService {
  final _db = Supabase.instance.client;
  static Map<String, dynamic> draftJson(ExamQuestionDraft q) => {
    'text': q.questionText.trim(),
    'points': q.points,
    'choices': q.choices.map((c) => c.text.trim()).toList(),
    'correct_index': q.correctChoiceIndex,
    'topic': q.topic.trim(),
    'difficulty': q.difficulty,
  };
  static ExamQuestionDraft draftFromJson(Map q) => ExamQuestionDraft(
    questionText: '${q['text']}',
    points: (q['points'] as num).toInt(),
    choices: [
      for (final c in q['choices'] as List) ExamChoiceDraft(text: '$c'),
    ],
    correctChoiceIndex: (q['correct_index'] as num).toInt(),
    topic: '${q['topic'] ?? ''}',
    difficulty: '${q['difficulty'] ?? 'medium'}',
  );
  Future<Map<String, dynamic>> command(
    String subjectId,
    String action, {
    Map<String, dynamic> data = const {},
  }) async {
    final response = await _db.rpc(
      'exam_library_command',
      params: {
        'p_token': await ExamAccessService().requireToken(),
        'p_subject_id': subjectId,
        'p_action': action,
        'p_data': data,
      },
    );
    if (response is Map) return Map<String, dynamic>.from(response);

    throw StateError(
      'The exam library returned no valid data for "$action". '
      'Check that the latest exam-library database migration is installed.',
    );
  }

  Future<Map<String, dynamic>> saveTemplate({
    required String subjectId,
    required String title,
    required List<ExamQuestionDraft> questions,
    required int count,
    bool shared = true,
    bool shuffleQuestions = true,
    bool shuffleChoices = true,
    String? sourceTemplateId,
  }) => command(
    subjectId,
    'save_template',
    data: {
      'title': title,
      'questions': questions.map(draftJson).toList(),
      'questions_per_student': count,
      'shared': shared,
      'shuffle_questions': shuffleQuestions,
      'shuffle_choices': shuffleChoices,
      'source_template_id': sourceTemplateId,
    },
  );
}
