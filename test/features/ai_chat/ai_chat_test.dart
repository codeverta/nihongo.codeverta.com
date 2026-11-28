import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nihongo_master/core/ads/ads_config.dart';
import 'package:nihongo_master/core/ads/rewarded_ads.dart';
import 'package:nihongo_master/core/analytics/analytics_service.dart';
import 'package:nihongo_master/core/offline/network_status.dart';
import 'package:nihongo_master/core/storage/shared_preferences_provider.dart';
import 'package:nihongo_master/features/ai_chat/presentation/ai_card_notes.dart';
import 'package:nihongo_master/features/ai_chat/presentation/ai_chat_controller.dart';
import 'package:nihongo_master/features/ai_chat/presentation/ai_style_provider.dart';
import 'package:nihongo_master/features/ai_chat/presentation/roleplay_screens.dart';
import 'package:nihongo_master/features/ai_chat/presentation/sensei_daily_card.dart';
import 'package:nihongo_master/features/ai_chat/data/ai_chat_repository.dart';
import 'package:nihongo_master/features/ai_chat/presentation/ai_chat_sheet.dart';
import 'package:nihongo_master/features/ai_chat/presentation/ai_markdown.dart';
import 'package:shared_preferences/shared_preferences.dart';

typedef _Sent = ({AiChip? chip, String message, AiStyle style});

class _FakeRepository extends AiChatRepository {
  _FakeRepository() : super(Dio());

  final sent = <_Sent>[];
  final adCredits = <bool>[];

  /// Responses for successive sends: a String answer or an AiChatException.
  final responses = <Object>[];
  List<AiChatMessage> stored = const [];

  @override
  Stream<AiStreamEvent> send({
    required AiLessonType lessonType,
    required String lessonId,
    AiChip? chip,
    String message = '',
    AiStyle style = AiStyle.formal,
  }) {
    sent.add((chip: chip, message: message, style: style));
    final next = responses.isEmpty ? 'Jawaban.' : responses.removeAt(0);
    if (next is AiChatException) return Stream.error(next);
    if (next is AiQuiz) {
      return Stream.fromIterable([
        AiQuizEvent(next),
        const AiDone(cached: false, truncated: false),
      ]);
    }
    final answer = next as String;
    return Stream.fromIterable([
      for (final word in answer.split(' ')) AiDelta('$word '),
      const AiDone(cached: false, truncated: false),
    ]);
  }

  final roleplaySent = <({String message, bool feedback})>[];

  @override
  Stream<AiStreamEvent> roleplay({
    required String scenarioId,
    required String sessionId,
    String message = '',
    bool feedback = false,
    AiStyle style = AiStyle.formal,
  }) {
    roleplaySent.add((message: message, feedback: feedback));
    if (feedback) {
      return Stream.fromIterable([
        const AiFeedbackEvent(
          AiRoleplayFeedback(
            score: 80,
            summary: 'Sopan dan jelas.',
            corrections: [
              (said: '遅れます', better: '遅れてしまいます', why: 'lebih sopan'),
            ],
            phrases: [],
          ),
        ),
        const AiDone(cached: false, truncated: false),
      ]);
    }
    return Stream.fromIterable([
      const AiDelta('わかりました。'),
      const AiDone(cached: false, truncated: false),
    ]);
  }

  @override
  Future<AiQuiz> daily({AiStyle style = AiStyle.formal}) async => const AiQuiz([
    AiQuizQuestion(
      question: 'Harian?',
      options: ['a', 'b'],
      answer: 0,
      explanation: '',
    ),
  ]);

  @override
  Future<void> grantAdCredit({required bool watched}) async {
    adCredits.add(watched);
  }

  @override
  Future<List<AiChatMessage>> history(AiLessonType t, String id) async =>
      stored;

  @override
  Future<void> clear(AiLessonType t, String id) async => stored = const [];
}

class _FakeShower implements RewardedAdShower {
  _FakeShower(this.outcome);
  final RewardedAdOutcome outcome;
  final shown = <String>[];

  @override
  Future<RewardedAdOutcome> show(
    String unitId, {
    String? userId,
    String? customData,
  }) async {
    shown.add(unitId);
    return outcome;
  }
}

const _key = (type: AiLessonType.grammar, lessonId: 'grammar-n5-01');
const _adRequired = AiChatException(
  AiChatException.adRequired,
  'Kuota gratis hari ini sudah habis.',
);

Future<void> _pump(
  WidgetTester tester, {
  required _FakeRepository repository,
  RewardedAdShower? shower,
  AdPlacementConfig? placement,
  AdPlacementConfig? lifetimePlacement,
  bool offline = false,
  AiChatKey chatKey = _key,
  AiChip? autoChip,
  String autoText = '',
  Map<String, Object> preferences = const {},
}) async {
  // Wide enough that every quick-action chip is laid out.
  tester.view
    ..physicalSize = const Size(1600, 2400)
    ..devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues(preferences);
  final storage = await SharedPreferences.getInstance();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        aiChatRepositoryProvider.overrideWithValue(repository),
        rewardedAdShowerProvider.overrideWithValue(
          shower ?? _FakeShower(RewardedAdOutcome.watched),
        ),
        aiChatRewardedPlacementProvider.overrideWith((ref) async => placement),
        aiChatLifetimeRewardedPlacementProvider.overrideWith(
          (ref) async => lifetimePlacement,
        ),
        offlineProvider.overrideWithValue(offline),
        sharedPreferencesProvider.overrideWithValue(storage),
        analyticsServiceProvider.overrideWithValue(AnalyticsService(storage)),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: AiChatSheet(
            chatKey: chatKey,
            autoChip: autoChip,
            autoText: autoText,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

const _placement = AdPlacementConfig(
  enabled: true,
  unitId: testRewardedAdUnitId,
);

void main() {
  testWidgets('a quick action sends the chip and shows the streamed answer', (
    tester,
  ) async {
    final repository = _FakeRepository()..responses.add('Ringkasan pelajaran');
    await _pump(tester, repository: repository);
    await tester.tap(find.byKey(const ValueKey('ai-chip-summary')));
    await tester.pumpAndSettle();
    expect(repository.sent.single.chip, AiChip.summary);
    expect(repository.sent.single.message, isEmpty);
    expect(find.textContaining('Ringkasan pelajaran'), findsOneWidget);
  });

  testWidgets('free text and sentence correction send the typed text', (
    tester,
  ) async {
    final repository = _FakeRepository();
    await _pump(tester, repository: repository);
    await tester.enterText(
      find.byKey(const ValueKey('ai-input')),
      'Apa itu は?',
    );
    await tester.tap(find.byKey(const ValueKey('ai-send')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('ai-chip-correct')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('ai-input')), '私は学生です');
    await tester.tap(find.byKey(const ValueKey('ai-send')));
    await tester.pumpAndSettle();
    expect(repository.sent, [
      (chip: null, message: 'Apa itu は?', style: AiStyle.formal),
      (chip: AiChip.correct, message: '私は学生です', style: AiStyle.formal),
    ]);
  });

  testWidgets('after the free quota an opt-in ad unlocks the held message', (
    tester,
  ) async {
    final repository = _FakeRepository()
      ..responses.addAll([_adRequired, 'Jawaban setelah iklan']);
    final shower = _FakeShower(RewardedAdOutcome.watched);
    await _pump(
      tester,
      repository: repository,
      shower: shower,
      placement: _placement,
    );
    await tester.enterText(find.byKey(const ValueKey('ai-input')), 'Satu lagi');
    await tester.tap(find.byKey(const ValueKey('ai-send')));
    await tester.pumpAndSettle();

    // Never auto-played: the user must choose to watch.
    expect(shower.shown, isEmpty);
    expect(find.byKey(const ValueKey('ai-ad-watch')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('ai-ad-watch')));
    await tester.pumpAndSettle();

    expect(shower.shown, [testRewardedAdUnitId]);
    expect(repository.adCredits, [true]);
    expect(repository.sent.map((s) => s.message), ['Satu lagi', 'Satu lagi']);
    expect(find.textContaining('Jawaban setelah iklan'), findsOneWidget);
  });

  testWidgets('cancelling the ad sheet sends nothing', (tester) async {
    final repository = _FakeRepository()..responses.add(_adRequired);
    final shower = _FakeShower(RewardedAdOutcome.watched);
    await _pump(
      tester,
      repository: repository,
      shower: shower,
      placement: _placement,
    );
    await tester.enterText(find.byKey(const ValueKey('ai-input')), 'Satu lagi');
    await tester.tap(find.byKey(const ValueKey('ai-send')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('ai-ad-cancel')));
    await tester.pumpAndSettle();
    expect(shower.shown, isEmpty);
    expect(repository.adCredits, isEmpty);
    expect(repository.sent, hasLength(1));
  });

  testWidgets(
    'an ad closed early grants nothing; an unavailable ad still unlocks',
    (tester) async {
      final repository = _FakeRepository()..responses.add(_adRequired);
      await _pump(
        tester,
        repository: repository,
        shower: _FakeShower(RewardedAdOutcome.dismissed),
        placement: _placement,
      );
      await tester.enterText(find.byKey(const ValueKey('ai-input')), 'x');
      await tester.tap(find.byKey(const ValueKey('ai-send')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('ai-ad-watch')));
      await tester.pumpAndSettle();
      expect(repository.adCredits, isEmpty);

      final failOpen = _FakeRepository()..responses.addAll([_adRequired, 'ok']);
      await _pump(
        tester,
        repository: failOpen,
        shower: _FakeShower(RewardedAdOutcome.unavailable),
        placement: _placement,
      );
      await tester.enterText(find.byKey(const ValueKey('ai-input')), 'x');
      await tester.tap(find.byKey(const ValueKey('ai-send')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('ai-ad-watch')));
      await tester.pumpAndSettle();
      expect(failOpen.adCredits, [false]);
      expect(failOpen.sent, hasLength(2));
    },
  );

  testWidgets(
    'without a rewarded placement (iOS, ads off) the user sees the Lifetime upsell',
    (tester) async {
      final repository = _FakeRepository()..responses.add(_adRequired);
      final shower = _FakeShower(RewardedAdOutcome.watched);
      await _pump(tester, repository: repository, shower: shower);
      await tester.enterText(find.byKey(const ValueKey('ai-input')), 'x');
      await tester.tap(find.byKey(const ValueKey('ai-send')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('ai-ad-watch')), findsNothing);
      expect(find.byKey(const ValueKey('ai-upsell-lifetime')), findsOneWidget);
      expect(shower.shown, isEmpty);
    },
  );

  testWidgets(
    'a Lifetime user at the daily limit is told to come back tomorrow',
    (tester) async {
      final repository = _FakeRepository()
        ..responses.add(
          const AiChatException(AiChatException.premiumLimit, 'limit'),
        );
      await _pump(tester, repository: repository, placement: _placement);
      await tester.enterText(find.byKey(const ValueKey('ai-input')), 'x');
      await tester.tap(find.byKey(const ValueKey('ai-send')));
      await tester.pumpAndSettle();
      expect(
        find.text('Batas harian tercapai, coba lagi besok.'),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('ai-ad-watch')), findsNothing);
    },
  );

  testWidgets(
    'a Lifetime user past the daily messages can watch an ad for 5 more',
    (tester) async {
      final repository = _FakeRepository()
        ..responses.addAll([
          const AiChatException(
            AiChatException.premiumAdOffer,
            'habis',
            messagesPerAd: 5,
          ),
          'Jawaban Lifetime',
        ]);
      final shower = _FakeShower(RewardedAdOutcome.watched);
      await _pump(
        tester,
        repository: repository,
        shower: shower,
        lifetimePlacement: _placement,
      );
      await tester.enterText(find.byKey(const ValueKey('ai-input')), 'Lagi');
      await tester.tap(find.byKey(const ValueKey('ai-send')));
      await tester.pumpAndSettle();
      // Optional: nothing plays until the user chooses to watch.
      expect(shower.shown, isEmpty);
      expect(
        find.text(
          'Tonton iklan singkat untuk menambah 5 pesan. Pertanyaan ini langsung dikirim.',
        ),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const ValueKey('ai-ad-watch')));
      await tester.pumpAndSettle();
      expect(repository.adCredits, [true]);
      expect(repository.sent, hasLength(2));
      expect(find.textContaining('Jawaban Lifetime'), findsOneWidget);
    },
  );

  testWidgets('a Lifetime user gets nothing for an ad that did not load', (
    tester,
  ) async {
    final repository = _FakeRepository()
      ..responses.add(
        const AiChatException(
          AiChatException.premiumAdOffer,
          'habis',
          messagesPerAd: 5,
        ),
      );
    await _pump(
      tester,
      repository: repository,
      shower: _FakeShower(RewardedAdOutcome.unavailable),
      lifetimePlacement: _placement,
    );
    await tester.enterText(find.byKey(const ValueKey('ai-input')), 'Lagi');
    await tester.tap(find.byKey(const ValueKey('ai-send')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('ai-ad-watch')));
    await tester.pumpAndSettle();
    expect(repository.adCredits, isEmpty);
    expect(repository.sent, hasLength(1));
  });

  testWidgets('Lifetime on iOS (no ad placement) stops at the daily limit', (
    tester,
  ) async {
    final repository = _FakeRepository()
      ..responses.add(
        const AiChatException(
          AiChatException.premiumAdOffer,
          'habis',
          messagesPerAd: 5,
        ),
      );
    await _pump(tester, repository: repository, placement: _placement);
    await tester.enterText(find.byKey(const ValueKey('ai-input')), 'x');
    await tester.tap(find.byKey(const ValueKey('ai-send')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('ai-ad-watch')), findsNothing);
    expect(
      find.text('Batas harian tercapai, coba lagi besok.'),
      findsOneWidget,
    );
  });

  testWidgets('an upstream failure offers a retry of the same message', (
    tester,
  ) async {
    final repository = _FakeRepository()
      ..responses.addAll([
        const AiChatException(
          AiChatException.upstream,
          'Jawaban gagal dibuat.',
        ),
        'Berhasil',
      ]);
    await _pump(tester, repository: repository);
    await tester.enterText(find.byKey(const ValueKey('ai-input')), 'Halo');
    await tester.tap(find.byKey(const ValueKey('ai-send')));
    await tester.pumpAndSettle();
    expect(find.text('Jawaban gagal dibuat.'), findsOneWidget);
    await tester.tap(find.text('Coba lagi'));
    await tester.pumpAndSettle();
    expect(repository.sent.map((s) => s.message), ['Halo', 'Halo']);
    expect(find.textContaining('Berhasil'), findsOneWidget);
  });

  testWidgets('offline disables sending and explains why', (tester) async {
    final repository = _FakeRepository();
    await _pump(tester, repository: repository, offline: true);
    expect(find.byKey(const ValueKey('ai-offline')), findsOneWidget);
    final input = tester.widget<TextField>(
      find.byKey(const ValueKey('ai-input')),
    );
    expect(input.enabled, isFalse);
    await tester.tap(find.byKey(const ValueKey('ai-chip-summary')));
    await tester.pumpAndSettle();
    expect(repository.sent, isEmpty);
  });

  testWidgets('stored history is shown when the sheet opens', (tester) async {
    final repository = _FakeRepository()
      ..stored = const [
        AiChatMessage(role: AiRole.user, content: '', chip: AiChip.summary),
        AiChatMessage(role: AiRole.assistant, content: '## Inti\n- poin satu'),
      ];
    await _pump(tester, repository: repository);
    expect(find.text('Ringkas'), findsWidgets);
    expect(find.text('Inti'), findsOneWidget);
    expect(find.text('poin satu'), findsOneWidget);
  });

  group('restricted markdown', () {
    test('parses headings, lists and rules', () {
      final blocks = parseAiMarkdown(
        '# Judul\n\n- satu\n  - dua\n1. pertama\n---\nteks',
      );
      expect(blocks.map((b) => b.kind), [
        AiBlockKind.heading,
        AiBlockKind.spacer,
        AiBlockKind.bullet,
        AiBlockKind.bullet,
        AiBlockKind.numbered,
        AiBlockKind.rule,
        AiBlockKind.paragraph,
      ]);
      expect(blocks[3].level, 1);
      expect(blocks[4].number, 1);
    });

    test('links, images and HTML never survive', () {
      final text = parseAiMarkdown(
        'Klik [di sini](https://evil.example) ![x](https://evil.example/a.png) '
        '<a href="https://evil.example">tag</a><script>alert(1)</script>',
      ).map((b) => b.text).join();
      expect(text, isNot(contains('http')));
      expect(text, isNot(contains('<')));
      expect(text, contains('di sini'));
    });

    testWidgets('renders bold text without any tappable link', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: AiMarkdown('**は** vs [が](https://x.y)')),
        ),
      );
      expect(find.textContaining('は'), findsOneWidget);
      expect(find.byType(InkWell), findsNothing);
      expect(find.byType(GestureDetector), findsNothing);
    });
  });

  test('server-sent events are parsed across chunk boundaries', () async {
    const raw =
        'event: delta\ndata: {"text":"こん"}\n\n'
        'event: delta\ndata: {"text":"にちは"}\n\n'
        'event: done\ndata: {"cached":true}\n\n';
    final bytes = utf8.encode(raw);
    final chunks = Stream<List<int>>.fromIterable([
      bytes.sublist(0, 7),
      bytes.sublist(7, 40),
      bytes.sublist(40),
    ]);
    final events = await parseServerSentEvents(chunks).toList();
    expect(events.map((e) => e.name), ['delta', 'delta', 'done']);
    expect(events[1].data['text'], 'にちは');
    expect(events[2].data['cached'], isTrue);
  });

  test('chips map to the backend wire names', () {
    expect(AiChip.values.map((c) => c.wire), [
      'summary',
      'explain',
      'examples',
      'quiz',
      'correct',
      'why',
      'phrase',
      'word',
      'mnemonic',
    ]);
    expect(AiStyle.values.map((s) => s.wire), [
      'formal',
      'casual',
      'cheer',
      'roast',
      'sensei_jp',
    ]);
    expect(AiChip.correct.needsText, isTrue);
    expect(AiChip.summary.needsText, isFalse);
  });

  test('rewarded placement is parsed and swapped for the test unit', () {
    final config = AdsConfig.fromJson(const {
      'enabled': true,
      'aiChatRewarded': {
        'enabled': true,
        'unitId': 'ca-app-pub-1234567890123456/1234567890',
      },
    });
    expect(config.aiChatRewarded.usable, isTrue);
    expect(config.withTestUnits().aiChatRewarded.unitId, testRewardedAdUnitId);
  });

  test('controller key equality keeps one conversation per lesson', () {
    const a = (type: AiLessonType.kanji, lessonId: 'k1');
    const b = (type: AiLessonType.kanji, lessonId: 'k1');
    expect(a == b, isTrue);
  });

  testWidgets('the chosen Sensei style is sent with every message', (
    tester,
  ) async {
    final repository = _FakeRepository();
    await _pump(
      tester,
      repository: repository,
      preferences: {aiStylePreferenceKey: 'casual'},
    );
    await tester.tap(find.byKey(const ValueKey('ai-chip-summary')));
    await tester.pumpAndSettle();
    expect(repository.sent.single.style, AiStyle.casual);
    expect(find.byKey(const ValueKey('ai-style-button')), findsOneWidget);
  });

  testWidgets('an exam explanation asks by itself once and offers only why', (
    tester,
  ) async {
    final repository = _FakeRepository()..responses.add('Pilihanmu keliru.');
    const exam = (type: AiLessonType.exam, lessonId: 'diagnostic-1.q1');
    await _pump(
      tester,
      repository: repository,
      chatKey: exam,
      autoChip: AiChip.why,
    );
    expect(repository.sent.single.chip, AiChip.why);
    expect(find.textContaining('Pilihanmu keliru.'), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-chip-why')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-chip-summary')), findsNothing);
  });

  testWidgets('reopening an explained exam question does not ask again', (
    tester,
  ) async {
    final repository = _FakeRepository()
      ..stored = const [
        AiChatMessage(role: AiRole.user, content: '', chip: AiChip.why),
        AiChatMessage(role: AiRole.assistant, content: 'Sudah dijelaskan.'),
      ];
    await _pump(
      tester,
      repository: repository,
      chatKey: (type: AiLessonType.exam, lessonId: 'diagnostic-1.q1'),
      autoChip: AiChip.why,
    );
    expect(repository.sent, isEmpty);
    expect(find.textContaining('Sudah dijelaskan.'), findsOneWidget);
  });

  testWidgets('used-up exam explanations without an ad offer Lifetime', (
    tester,
  ) async {
    final repository = _FakeRepository()
      ..responses.add(
        const AiChatException(
          AiChatException.explainLocked,
          'Pembahasan AI gratis untuk ujian ini sudah dipakai.',
        ),
      );
    await _pump(
      tester,
      repository: repository,
      chatKey: (type: AiLessonType.exam, lessonId: 'diagnostic-1.q5'),
      autoChip: AiChip.why,
    );
    expect(
      find.text('Pembahasan AI gratis untuk ujian ini sudah dipakai.'),
      findsOneWidget,
    );
    expect(find.text('Lihat Lifetime'), findsOneWidget);
  });

  testWidgets('the general Sensei chat only offers sentence correction', (
    tester,
  ) async {
    await _pump(
      tester,
      repository: _FakeRepository(),
      chatKey: (type: AiLessonType.general, lessonId: aiGeneralConversationId),
    );
    expect(find.byKey(const ValueKey('ai-chip-correct')), findsOneWidget);
    expect(find.byKey(const ValueKey('ai-chip-quiz')), findsNothing);
  });

  testWidgets('an interactive quiz is answered by tapping and scored', (
    tester,
  ) async {
    final repository = _FakeRepository()
      ..responses.add(
        const AiQuiz([
          AiQuizQuestion(
            question: 'Partikel tujuan?',
            options: ['は', 'に', 'を', 'が'],
            answer: 1,
            explanation: 'に menandai tujuan.',
          ),
          AiQuizQuestion(
            question: 'Partikel objek?',
            options: ['を', 'で', 'へ', 'と'],
            answer: 0,
            explanation: 'を menandai objek.',
          ),
        ]),
      );
    await _pump(tester, repository: repository);
    await tester.tap(find.byKey(const ValueKey('ai-chip-quiz')));
    await tester.pumpAndSettle();
    expect(find.text('1. Partikel tujuan?'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('ai-quiz-0-1')));
    await tester.pumpAndSettle();
    expect(find.text('に menandai tujuan.'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('ai-quiz-1-2')));
    await tester.pumpAndSettle();
    expect(find.text('Skor: 1/2'), findsOneWidget);
  });

  test('a stored interactive quiz is parsed, old Markdown quizzes stay text', () {
    final stored = AiChatMessage.fromJson({
      'role': 'assistant',
      'chip': 'quiz',
      'content':
          '{"questions":[{"question":"Q","options":["a","b"],"answer":1,"explanation":"e"}]}',
    });
    expect(stored.quiz?.questions.single.answer, 1);
    final old = AiChatMessage.fromJson({
      'role': 'assistant',
      'chip': 'quiz',
      'content': '1. Soal, Kunci jawaban',
    });
    expect(old.quiz, isNull);
  });

  testWidgets('a phrase selected in an article is sent every time', (
    tester,
  ) async {
    final repository = _FakeRepository()
      ..stored = const [
        AiChatMessage(role: AiRole.assistant, content: 'Penjelasan lama.'),
      ];
    await _pump(
      tester,
      repository: repository,
      chatKey: (type: AiLessonType.news, lessonId: 'article-1'),
      autoChip: AiChip.phrase,
      autoText: '東京で雨',
    );
    expect(repository.sent.single.chip, AiChip.phrase);
    expect(repository.sent.single.message, '東京で雨');
  });

  testWidgets('a flashcard answer can be saved as the card note', (
    tester,
  ) async {
    final repository = _FakeRepository()..responses.add('Taberu = tabrak.');
    await _pump(
      tester,
      repository: repository,
      chatKey: (type: AiLessonType.anki, lessonId: 'jlpt-n5.3'),
      autoChip: AiChip.mnemonic,
    );
    await tester.tap(find.byKey(const ValueKey('ai-save-note')));
    await tester.pumpAndSettle();
    final storage = await SharedPreferences.getInstance();
    expect(
      storage.getString(aiCardNotesPreferenceKey),
      contains('Taberu = tabrak.'),
    );
  });

  testWidgets('a roleplay line gets an in-character reply, then a score', (
    tester,
  ) async {
    final repository = _FakeRepository();
    SharedPreferences.setMockInitialValues({});
    final storage = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          aiChatRepositoryProvider.overrideWithValue(repository),
          sharedPreferencesProvider.overrideWithValue(storage),
        ],
        child: const MaterialApp(
          home: RoleplayChatScreen(
            scenario: AiRoleplayScenario(
              id: 'late-report',
              sector: '',
              title: 'Melapor akan terlambat',
              situation: 'Kereta terlambat.',
              role: 'Atasan',
              goal: 'Minta maaf.',
              opening: 'もしもし。',
              openingMeaning: 'Halo.',
            ),
            sessionId: '20261128abcdef',
            maxTurns: 8,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('roleplay-input')),
      'すみません、遅れます。',
    );
    await tester.tap(find.byKey(const ValueKey('roleplay-send')));
    await tester.pumpAndSettle();
    expect(find.textContaining('わかりました。'), findsOneWidget);
    expect(find.text('Balasan tersisa: 7'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('roleplay-finish')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('roleplay-feedback')), findsOneWidget);
    expect(find.text('80'), findsOneWidget);
    expect(repository.roleplaySent.last.feedback, isTrue);
  });

  testWidgets('the daily Sensei card opens the quiz of the day', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final storage = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          aiChatRepositoryProvider.overrideWithValue(_FakeRepository()),
          sharedPreferencesProvider.overrideWithValue(storage),
        ],
        child: const MaterialApp(home: Scaffold(body: SenseiDailyCard())),
      ),
    );
    await tester.tap(find.byKey(const ValueKey('sensei-daily-card')));
    await tester.pumpAndSettle();
    expect(find.text('1. Harian?'), findsOneWidget);
  });

  test('roleplay session ids carry the WIB day', () {
    final id = newRoleplaySessionId(DateTime.utc(2026, 11, 28, 18));
    expect(id, startsWith('20261129'));
    expect(id, matches(RegExp(r'^\d{8}[a-z0-9]{6}$')));
  });
}
