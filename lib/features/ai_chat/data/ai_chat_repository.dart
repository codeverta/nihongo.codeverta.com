import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:nihongo_master/core/network/dio_client.dart';
import 'package:nihongo_master/core/unlock/unlock_repository.dart';

/// Quick actions offered above the input. Wire names match the backend.
enum AiChip {
  summary('summary', 'Ringkas'),
  explain('explain', 'Jelaskan grammar'),
  examples('examples', 'Beri contoh kalimat'),
  quiz('quiz', 'Kuis aku (5 soal)'),
  correct('correct', 'Koreksi kalimatku'),

  /// Explains the student's answer on a finished exam question.
  why('why', 'Kenapa jawabanku?'),

  /// Explains a phrase selected in an article; the phrase is the message.
  phrase('phrase', 'Jelaskan frasa'),

  /// Explains a dictionary entry: nuance, usage, similar words.
  word('word', 'Jelaskan kata ini'),

  /// A memory hook for a flashcard.
  mnemonic('mnemonic', 'Buat mnemonik');

  const AiChip(this.wire, this.label);

  final String wire;

  /// Indonesian source label; localized with `.localized(context)`.
  final String label;

  /// Correction needs the student's sentence; other chips send no text.
  bool get needsText => this == AiChip.correct;

  /// Whether the chip carries text (typed, or a selected phrase).
  bool get carriesText => this == AiChip.correct || this == AiChip.phrase;

  static AiChip? fromWire(String? value) {
    for (final chip in values) {
      if (chip.wire == value) return chip;
    }
    return null;
  }
}

/// Where a Sensei conversation lives: a lesson, the general chat in the
/// Sensei tab, or one question of a finished exam (`<attemptId>.<questionId>`).
enum AiLessonType {
  grammar,
  vocabulary,
  kanji,
  reading,
  general,
  exam,
  news,
  dictionary,
  anki,
  roleplay;

  /// The quick actions offered in this kind of conversation.
  List<AiChip> get chips => switch (this) {
    AiLessonType.general => const [AiChip.correct],
    AiLessonType.exam => const [AiChip.why],
    AiLessonType.news => const [],
    AiLessonType.dictionary => const [AiChip.word],
    AiLessonType.anki => const [AiChip.mnemonic, AiChip.examples],
    AiLessonType.roleplay => const [],
    _ => const [
      AiChip.summary,
      AiChip.explain,
      AiChip.examples,
      AiChip.quiz,
      AiChip.correct,
    ],
  };

  static AiLessonType? fromWire(String? value) {
    for (final type in values) {
      if (type.name == value) return type;
    }
    return null;
  }
}

/// The id of the one general conversation in the Sensei tab.
const aiGeneralConversationId = 'sensei';

/// Sensei's personality. Wire names match the backend.
enum AiStyle {
  formal('formal', 'Formal', 'Guru sopan dan jelas'),
  casual('casual', 'Santai', 'Seperti kakak tingkat yang ramah'),
  cheer('cheer', 'Penyemangat', 'Selalu memuji usahamu'),
  roast('roast', 'Galak', 'Menyindir kesalahanmu dengan lucu'),
  senseiJp('sensei_jp', 'Sensei Jepang', 'Tegas, menyelipkan ungkapan Jepang');

  const AiStyle(this.wire, this.label, this.description);

  final String wire;

  /// Indonesian source labels; localized with `.localized(context)`.
  final String label;
  final String description;

  /// Locked styles need Lifetime Access, or one rewarded ad per day.
  bool get locked => this == AiStyle.roast || this == AiStyle.senseiJp;

  static AiStyle fromWire(String? value) {
    for (final style in values) {
      if (style.wire == value) return style;
    }
    return AiStyle.formal;
  }
}

/// One conversation in the history list of the Sensei tab.
class AiConversationSummary {
  const AiConversationSummary({
    required this.type,
    required this.lessonId,
    required this.preview,
    required this.updatedAt,
  });

  final AiLessonType type;
  final String lessonId;
  final String preview;
  final DateTime updatedAt;
}

/// How many Sensei messages are left today.
class AiQuota {
  const AiQuota({
    required this.enabled,
    required this.premium,
    required this.left,
    required this.dailyLimit,
    required this.messagesPerAd,
  });

  factory AiQuota.fromJson(Map<String, dynamic> json) => AiQuota(
    enabled: json['enabled'] == true,
    premium: json['premium'] == true,
    left: (json['left'] as num?)?.toInt() ?? 0,
    dailyLimit: (json['dailyLimit'] as num?)?.toInt() ?? 0,
    messagesPerAd: (json['messagesPerAd'] as num?)?.toInt() ?? 1,
  );

  final bool enabled;
  final bool premium;
  final int left;
  final int dailyLimit;
  final int messagesPerAd;
}

class AiChatMessage {
  const AiChatMessage({
    required this.role,
    required this.content,
    this.chip,
    this.cached = false,
    this.quiz,
  });

  factory AiChatMessage.fromJson(Map<String, dynamic> json) {
    final role = json['role'] == 'assistant' ? AiRole.assistant : AiRole.user;
    final content = json['content'] as String? ?? '';
    final chip = AiChip.fromWire(json['chip'] as String?);
    return AiChatMessage(
      role: role,
      content: content,
      chip: chip,
      cached: json['cached'] == true,
      // Interactive quizzes are stored as JSON; older ones are Markdown.
      quiz: role == AiRole.assistant && chip == AiChip.quiz
          ? AiQuiz.tryParse(content)
          : null,
    );
  }

  final AiRole role;
  final String content;
  final AiChip? chip;
  final bool cached;

  /// Set for an interactive quiz answer.
  final AiQuiz? quiz;
}

/// A structured quiz the app renders as tappable questions.
class AiQuiz {
  const AiQuiz(this.questions);

  factory AiQuiz.fromJson(Map<String, dynamic> json) {
    final items = json['questions'];
    return AiQuiz([
      if (items is List)
        for (final item in items)
          if (item is Map<String, dynamic>) AiQuizQuestion.fromJson(item),
    ]);
  }

  static AiQuiz? tryParse(String text) {
    final trimmed = text.trim();
    if (!trimmed.startsWith('{')) return null;
    try {
      final decoded = jsonDecode(trimmed);
      if (decoded is! Map<String, dynamic>) return null;
      final quiz = AiQuiz.fromJson(decoded);
      return quiz.questions.isEmpty ? null : quiz;
    } on FormatException {
      return null;
    }
  }

  final List<AiQuizQuestion> questions;
}

class AiQuizQuestion {
  const AiQuizQuestion({
    required this.question,
    required this.options,
    required this.answer,
    required this.explanation,
  });

  factory AiQuizQuestion.fromJson(Map<String, dynamic> json) => AiQuizQuestion(
    question: json['question'] as String? ?? '',
    options: [
      for (final option in json['options'] as List? ?? const [])
        if (option is String) option,
    ],
    answer: (json['answer'] as num?)?.toInt() ?? 0,
    explanation: json['explanation'] as String? ?? '',
  );

  final String question;
  final List<String> options;
  final int answer;
  final String explanation;
}

enum AiRole { user, assistant }

/// A server-side refusal. [code] drives the UI (ads, upsell, retry).
class AiChatException implements Exception {
  const AiChatException(
    this.code,
    this.message, {
    this.messagesPerAd = 0,
    this.unlock,
  });

  final String code;
  final String message;

  /// For [premiumAdOffer]: how many messages one ad adds.
  final int messagesPerAd;

  /// For [styleLocked] and [explainLocked]: what a rewarded ad can open.
  /// Null when only Lifetime Access can (iOS, ads off).
  final UnlockTarget? unlock;

  /// A locked Sensei style (needs Lifetime or an ad for today).
  static const styleLocked = 'ai_style_locked';

  /// The free AI explanations of this exam are used up.
  static const explainLocked = 'ai_explain_locked';

  /// Today's roleplay sessions are used up; an ad opens one more.
  static const roleplayLocked = 'ai_roleplay_locked';

  static const adRequired = 'ai_ad_required';
  static const dailyLimit = 'ai_daily_limit';
  static const premiumLimit = 'ai_premium_limit';

  /// A Lifetime account used its daily messages; an optional ad adds more.
  static const premiumAdOffer = 'ai_premium_ad_offer';
  static const rateLimited = 'ai_rate_limited';
  static const disabled = 'ai_disabled';
  static const upstream = 'ai_upstream_error';
  static const network = 'network';

  @override
  String toString() => message;
}

/// One streamed event from `POST /v1/ai/chat`.
sealed class AiStreamEvent {
  const AiStreamEvent();
}

class AiDelta extends AiStreamEvent {
  const AiDelta(this.text);
  final String text;
}

/// One SSW work roleplay scenario.
class AiRoleplayScenario {
  const AiRoleplayScenario({
    required this.id,
    required this.sector,
    required this.title,
    required this.situation,
    required this.role,
    required this.goal,
    required this.opening,
    required this.openingMeaning,
    this.studentRole = '',
  });

  factory AiRoleplayScenario.fromJson(Map<String, dynamic> json) =>
      AiRoleplayScenario(
        id: json['id'] as String? ?? '',
        sector: json['sector'] as String? ?? '',
        title: json['title'] as String? ?? '',
        situation: json['situation'] as String? ?? '',
        role: json['role'] as String? ?? '',
        studentRole: json['studentRole'] as String? ?? '',
        goal: json['goal'] as String? ?? '',
        opening: json['opening'] as String? ?? '',
        openingMeaning: json['openingMean'] as String? ?? '',
      );

  final String id;

  /// Empty for scenarios that fit every sector.
  final String sector;
  final String title;
  final String situation;
  final String role;

  /// Who the student plays. Empty from servers older than this field.
  final String studentRole;
  final String goal;
  final String opening;
  final String openingMeaning;
}

class AiRoleplayCatalog {
  const AiRoleplayCatalog({
    required this.scenarios,
    required this.maxTurns,
    required this.sessionsLeft,
  });

  final List<AiRoleplayScenario> scenarios;
  final int maxTurns;
  final int sessionsLeft;
}

/// The scored card that ends a roleplay session.
class AiRoleplayFeedback {
  const AiRoleplayFeedback({
    required this.score,
    required this.summary,
    required this.corrections,
    required this.phrases,
  });

  factory AiRoleplayFeedback.fromJson(Map<String, dynamic> json) {
    List<Map<String, dynamic>> list(Object? value) => [
      if (value is List)
        for (final item in value)
          if (item is Map<String, dynamic>) item,
    ];
    return AiRoleplayFeedback(
      score: (json['score'] as num?)?.toInt() ?? 0,
      summary: json['summary'] as String? ?? '',
      corrections: [
        for (final c in list(json['corrections']))
          (
            said: c['said'] as String? ?? '',
            better: c['better'] as String? ?? '',
            why: c['why'] as String? ?? '',
          ),
      ],
      phrases: [
        for (final p in list(json['phrases']))
          (
            japanese: p['japanese'] as String? ?? '',
            reading: p['reading'] as String? ?? '',
            meaning: p['meaning'] as String? ?? '',
          ),
      ],
    );
  }

  static AiRoleplayFeedback? tryParse(String text) {
    final trimmed = text.trim();
    if (!trimmed.startsWith('{')) return null;
    try {
      final decoded = jsonDecode(trimmed);
      return decoded is Map<String, dynamic>
          ? AiRoleplayFeedback.fromJson(decoded)
          : null;
    } on FormatException {
      return null;
    }
  }

  final int score;
  final String summary;
  final List<({String said, String better, String why})> corrections;
  final List<({String japanese, String reading, String meaning})> phrases;
}

/// The end-of-roleplay feedback, sent whole.
class AiFeedbackEvent extends AiStreamEvent {
  const AiFeedbackEvent(this.feedback);
  final AiRoleplayFeedback feedback;
}

/// An interactive quiz, sent whole instead of as text deltas.
class AiQuizEvent extends AiStreamEvent {
  const AiQuizEvent(this.quiz);
  final AiQuiz quiz;
}

class AiDone extends AiStreamEvent {
  const AiDone({required this.cached, required this.truncated});
  final bool cached;
  final bool truncated;
}

const _genericError = 'Tanya AI sedang bermasalah. Coba lagi sebentar lagi.';
const _networkError = 'Butuh koneksi internet';

class AiChatRepository {
  AiChatRepository(this._dio);

  final Dio _dio;

  static const _streamTimeout = Duration(minutes: 3);

  /// Sends one message and yields the streamed answer. Throws
  /// [AiChatException] for quota, validation, upstream and network failures.
  Stream<AiStreamEvent> send({
    required AiLessonType lessonType,
    required String lessonId,
    AiChip? chip,
    String message = '',
    AiStyle style = AiStyle.formal,
  }) async* {
    final Response<ResponseBody> response;
    try {
      response = await _dio.post<ResponseBody>(
        '/ai/chat',
        data: {
          'lessonType': lessonType.name,
          'lessonId': lessonId,
          'chip': chip?.wire ?? '',
          'message': message,
          'style': style.wire,
          // This app renders quizzes as tappable questions.
          if (chip == AiChip.quiz) 'format': 'interactive',
        },
        options: Options(
          responseType: ResponseType.stream,
          receiveTimeout: _streamTimeout,
          headers: {'Accept': 'text/event-stream'},
        ),
      );
    } on DioException catch (error) {
      throw await _toException(error);
    }
    yield* _events(response.data);
  }

  /// Today's personal challenge (3 quick questions), made once per day.
  Future<AiQuiz> daily({AiStyle style = AiStyle.formal}) async {
    try {
      final response = await _dio.get<Map<String, dynamic>>(
        '/ai/daily',
        queryParameters: {'style': style.wire},
        options: Options(receiveTimeout: const Duration(seconds: 100)),
      );
      final data = response.data?['data'];
      final quiz = data is Map<String, dynamic> ? data['quiz'] : null;
      return AiQuiz.fromJson(
        quiz is Map<String, dynamic> ? quiz : const <String, dynamic>{},
      );
    } on DioException catch (error) {
      throw await _toException(error);
    }
  }

  Future<AiRoleplayCatalog> roleplayScenarios({String sector = ''}) async {
    try {
      final response = await _dio.get<Map<String, dynamic>>(
        '/ai/roleplay/scenarios',
        queryParameters: {if (sector.isNotEmpty) 'sector': sector},
      );
      final data = response.data?['data'];
      final json = data is Map<String, dynamic>
          ? data
          : const <String, dynamic>{};
      final items = json['scenarios'];
      return AiRoleplayCatalog(
        scenarios: [
          if (items is List)
            for (final item in items)
              if (item is Map<String, dynamic>)
                AiRoleplayScenario.fromJson(item),
        ],
        maxTurns: (json['maxTurns'] as num?)?.toInt() ?? 8,
        sessionsLeft: (json['sessionsLeft'] as num?)?.toInt() ?? 0,
      );
    } on DioException catch (error) {
      throw await _toException(error);
    }
  }

  /// One roleplay line (streamed reply) or, with [feedback], the final card.
  Stream<AiStreamEvent> roleplay({
    required String scenarioId,
    required String sessionId,
    String message = '',
    bool feedback = false,
    AiStyle style = AiStyle.formal,
  }) async* {
    final Response<ResponseBody> response;
    try {
      response = await _dio.post<ResponseBody>(
        '/ai/roleplay/chat',
        data: {
          'scenarioId': scenarioId,
          'sessionId': sessionId,
          'chip': feedback ? 'feedback' : '',
          'message': message,
          'style': style.wire,
        },
        options: Options(
          responseType: ResponseType.stream,
          receiveTimeout: _streamTimeout,
          headers: {'Accept': 'text/event-stream'},
        ),
      );
    } on DioException catch (error) {
      throw await _toException(error);
    }
    yield* _events(response.data);
  }

  Stream<AiStreamEvent> _events(ResponseBody? body) async* {
    if (body == null) {
      throw const AiChatException(AiChatException.upstream, _genericError);
    }
    var finished = false;
    try {
      await for (final event in parseServerSentEvents(body.stream)) {
        switch (event.name) {
          case 'delta':
            final text = event.data['text'];
            if (text is String && text.isNotEmpty) yield AiDelta(text);
          case 'feedback':
            final feedback = event.data['feedback'];
            if (feedback is Map<String, dynamic>) {
              yield AiFeedbackEvent(AiRoleplayFeedback.fromJson(feedback));
            }
          case 'quiz':
            final quiz = event.data['quiz'];
            if (quiz is Map<String, dynamic>) {
              yield AiQuizEvent(AiQuiz.fromJson(quiz));
            }
          case 'done':
            finished = true;
            yield AiDone(
              cached: event.data['cached'] == true,
              truncated: event.data['truncated'] == true,
            );
          case 'error':
            throw AiChatException(
              event.data['code'] as String? ?? AiChatException.upstream,
              event.data['message'] as String? ?? _genericError,
            );
        }
      }
    } on AiChatException {
      rethrow;
    } on Object {
      throw const AiChatException(AiChatException.network, _networkError);
    }
    if (!finished) {
      // The connection dropped mid-answer; the server released the quota.
      throw const AiChatException(AiChatException.network, _networkError);
    }
  }

  /// Records a watched (or unavailable) rewarded ad as one message credit.
  Future<void> grantAdCredit({required bool watched}) async {
    try {
      await _dio.post<void>(
        '/ai/ad-credits',
        data: {'status': watched ? 'watched' : 'unavailable'},
      );
    } on DioException catch (error) {
      throw await _toException(error);
    }
  }

  Future<List<AiChatMessage>> history(
    AiLessonType lessonType,
    String lessonId,
  ) async {
    try {
      final response = await _dio.get<Map<String, dynamic>>(
        '/ai/conversations/${lessonType.name}/${Uri.encodeComponent(lessonId)}',
      );
      final data = response.data?['data'];
      final messages = data is Map<String, dynamic> ? data['messages'] : null;
      if (messages is! List) return const [];
      return [
        for (final item in messages)
          if (item is Map<String, dynamic>) AiChatMessage.fromJson(item),
      ];
    } on DioException catch (error) {
      throw await _toException(error);
    }
  }

  Future<void> clear(AiLessonType lessonType, String lessonId) async {
    try {
      await _dio.delete<void>(
        '/ai/conversations/${lessonType.name}/${Uri.encodeComponent(lessonId)}',
      );
    } on DioException catch (error) {
      throw await _toException(error);
    }
  }

  /// The account's recent conversations from every place, newest first.
  Future<List<AiConversationSummary>> conversations() async {
    try {
      final response = await _dio.get<Map<String, dynamic>>(
        '/ai/conversations',
      );
      final data = response.data?['data'];
      final items = data is Map<String, dynamic> ? data['conversations'] : null;
      if (items is! List) return const [];
      return [
        for (final item in items)
          if (item is Map<String, dynamic>)
            if (AiLessonType.fromWire(item['lessonType'] as String?)
                case final type?)
              AiConversationSummary(
                type: type,
                lessonId: item['lessonId'] as String? ?? '',
                preview: item['preview'] as String? ?? '',
                updatedAt:
                    DateTime.tryParse(item['updatedAt'] as String? ?? '') ??
                    DateTime.now(),
              ),
      ];
    } on DioException catch (error) {
      throw await _toException(error);
    }
  }

  Future<AiQuota> quota() async {
    try {
      final response = await _dio.get<Map<String, dynamic>>('/ai/quota');
      final data = response.data?['data'];
      return AiQuota.fromJson(
        data is Map<String, dynamic> ? data : const <String, dynamic>{},
      );
    } on DioException catch (error) {
      throw await _toException(error);
    }
  }

  static Future<AiChatException> _toException(DioException error) async {
    final response = error.response;
    if (response == null) {
      return const AiChatException(AiChatException.network, _networkError);
    }
    Object? data = response.data;
    if (data is ResponseBody) {
      try {
        final bytes = await data.stream
            .fold<List<int>>(<int>[], (all, chunk) => all..addAll(chunk))
            .timeout(const Duration(seconds: 10));
        data = jsonDecode(utf8.decode(bytes));
      } on Object {
        data = null;
      }
    }
    if (data is Map && data['error'] is Map) {
      final payload = data['error'] as Map;
      final code = payload['code'];
      final message = payload['message'];
      if (code is String) {
        final perAd = payload['messagesPerAd'];
        final unlock = payload['unlock'];
        UnlockTarget? target;
        if (payload['unlockable'] == true &&
            unlock is Map &&
            unlock['kind'] is String &&
            unlock['itemId'] is String) {
          target = UnlockTarget(
            unlock['kind'] as String,
            unlock['itemId'] as String,
          );
        }
        return AiChatException(
          code,
          message is String && message.isNotEmpty ? message : _genericError,
          messagesPerAd: perAd is num ? perAd.toInt() : 0,
          unlock: target,
        );
      }
    }
    return const AiChatException(AiChatException.upstream, _genericError);
  }
}

class ServerSentEvent {
  const ServerSentEvent(this.name, this.data);
  final String name;
  final Map<String, dynamic> data;
}

/// Parses a `text/event-stream` byte stream into events with JSON data.
Stream<ServerSentEvent> parseServerSentEvents(Stream<List<int>> bytes) async* {
  var name = '';
  final data = StringBuffer();
  await for (final line
      in bytes
          .cast<List<int>>()
          .transform(utf8.decoder)
          .transform(const LineSplitter())) {
    if (line.isEmpty) {
      if (name.isNotEmpty && data.isNotEmpty) {
        final decoded = jsonDecode(data.toString());
        yield ServerSentEvent(
          name,
          decoded is Map<String, dynamic> ? decoded : const {},
        );
      }
      name = '';
      data.clear();
    } else if (line.startsWith('event:')) {
      name = line.substring(6).trim();
    } else if (line.startsWith('data:')) {
      data.write(line.substring(5).trim());
    }
  }
}

final aiChatRepositoryProvider = Provider<AiChatRepository>(
  (ref) => AiChatRepository(ref.watch(dioProvider)),
);
