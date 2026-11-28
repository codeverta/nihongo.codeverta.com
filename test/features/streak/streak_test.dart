import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nihongo_master/core/ads/ads_config.dart';
import 'package:nihongo_master/core/ads/ads_controller.dart';
import 'package:nihongo_master/core/ads/interstitial_ads.dart';
import 'package:nihongo_master/core/ads/rewarded_ads.dart';
import 'package:nihongo_master/core/gamification/double_xp_button.dart';
import 'package:nihongo_master/core/gamification/xp_gain.dart';
import 'package:nihongo_master/core/localization/app_localizations.dart';
import 'package:nihongo_master/core/notifications/streak_reminder.dart';
import 'package:nihongo_master/core/unlock/unlock_flow.dart';
import 'package:nihongo_master/core/unlock/unlock_repository.dart';
import 'package:nihongo_master/features/auth/presentation/controllers/auth_controller.dart';
import 'package:nihongo_master/features/streak/data/streak_repository.dart';
import 'package:nihongo_master/features/streak/presentation/streak_restore_sheet.dart';
import 'package:nihongo_master/features/streak/presentation/streak_widgets.dart';

/// Studied the five days before Saturday 28 Nov, missed Thu 26 and Fri 27.
Map<String, dynamic> _json({
  bool withOffer = true,
  int current = 0,
  int? freeLeft,
}) => {
  'current': current,
  'best': 5,
  'studiedToday': false,
  'today': '2026-11-28',
  'timezone': 'Asia/Jakarta',
  'days': [
    for (final (date, status) in [
      ('2026-11-22', 'studied'),
      ('2026-11-23', 'studied'),
      ('2026-11-24', 'studied'),
      ('2026-11-25', 'studied'),
      ('2026-11-26', withOffer ? 'missed' : 'restored'),
      ('2026-11-27', withOffer ? 'missed' : 'restored'),
      ('2026-11-28', 'today'),
    ])
      {'date': date, 'status': status},
  ],
  'restore': withOffer
      ? {
          'missedDays': ['2026-11-26', '2026-11-27'],
          'deadline': '2026-12-02T17:00:00Z',
          'streakIfRestored': 6,
        }
      : null,
  'milestones': [
    {'days': 3, 'bonusXp': 20, 'reached': true},
    {'days': 7, 'bonusXp': 50, 'reached': false},
  ],
  'nextMilestone': {'days': 7, 'bonusXp': 50},
  'freeRestoresLeft': freeLeft,
  'freeRestoresPerMonth': 3,
};

class _Streaks extends StreakRepository {
  _Streaks() : super(Dio());
  final restored = <String>[];

  @override
  Future<StreakSummary> fetch() async =>
      StreakSummary.fromJson(_json(withOffer: restored.length < 2));

  @override
  Future<StreakRestoreResult> restoreFree(String day) async {
    restored.add(day);
    final done = restored.length == 2;
    final json = _json(withOffer: !done, current: done ? 6 : 0, freeLeft: 1);
    if (!done) {
      json['restore'] = {
        'missedDays': ['2026-11-27'],
        'deadline': '2026-12-02T17:00:00Z',
        'streakIfRestored': 6,
      };
    }
    return StreakRestoreResult(
      streak: StreakSummary.fromJson(json),
      milestone: done ? 3 : 0,
      bonusXp: done ? 20 : 0,
    );
  }
}

class _Unlocks extends UnlockRepository {
  _Unlocks() : super(Dio());
  final intents = <String>[];

  @override
  Future<UnlockIntent> createIntent(UnlockTarget target) async {
    intents.add(target.key);
    return const UnlockIntent(alreadyUnlocked: false, nonce: 'n', userId: 'u');
  }

  @override
  Future<bool> claim(String nonce) async => true;
}

class _Shower implements RewardedAdShower {
  _Shower(this.outcome);
  final RewardedAdOutcome outcome;
  @override
  Future<RewardedAdOutcome> show(
    String unitId, {
    String? userId,
    String? customData,
  }) async => outcome;
}

const _ads = AdsConfig(
  enabled: true,
  unlockRewarded: AdPlacementConfig(
    enabled: true,
    unitId: testRewardedAdUnitId,
  ),
);

Future<_Unlocks> _pump(
  WidgetTester tester,
  Widget child, {
  bool lifetime = false,
  AdsConfig? ads = _ads,
  StreakRepository? streaks,
  RewardedAdOutcome adOutcome = RewardedAdOutcome.watched,
}) async {
  final unlocks = _Unlocks();
  await tester.pumpWidget(
    ProviderScope(
      key: UniqueKey(),
      overrides: [
        authControllerProvider.overrideWith(
          (_) => AuthController.test(
            AuthenticationState.authenticated(
              AuthenticatedUser(
                id: 'u',
                displayName: 'U',
                email: 'u@example.com',
                isLifetime: lifetime,
                isPremium: lifetime,
              ),
            ),
          ),
        ),
        optInAdsReadyProvider.overrideWith((ref) async => ads),
        xpBoostPlacementProvider.overrideWith((ref) async => null),
        streakRepositoryProvider.overrideWithValue(streaks ?? _Streaks()),
        unlockRepositoryProvider.overrideWithValue(unlocks),
        unlockFlowProvider.overrideWithValue(
          UnlockFlow(
            repository: unlocks,
            shower: _Shower(adOutcome),
            useFallbackAfterTestAds: false,
          ),
        ),
        interstitialControllerProvider.overrideWith(InterstitialController.new),
      ],
      child: MaterialApp(
        locale: const Locale('id'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: Scaffold(body: SingleChildScrollView(child: child)),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return unlocks;
}

void main() {
  test('parses the summary and keeps the last days in order', () {
    final summary = StreakSummary.fromJson(_json(freeLeft: 2));
    expect(summary.lastDays(3).map((d) => d.date), [
      '2026-11-26',
      '2026-11-27',
      '2026-11-28',
    ]);
    expect(summary.restore!.missedDays, ['2026-11-26', '2026-11-27']);
    expect(summary.restore!.streakIfRestored, 6);
    expect(summary.nextMilestone!.days, 7);
    expect(summary.freeRestoresLeft, 2);
    expect(summary.statusOn('2026-11-26'), StreakDayStatus.missed);
  });

  group('reminder time', () {
    StreakSummary summary({required int current, required bool studied}) {
      final json = _json(withOffer: false, current: current)
        ..['studiedToday'] = studied;
      return StreakSummary.fromJson(json);
    }

    const settings = StreakReminderSettings();
    final morning = DateTime(2026, 11, 28, 9);
    final night = DateTime(2026, 11, 28, 21);

    test('today at 19:00 while today is not studied yet', () {
      expect(
        nextStreakReminder(
          summary: summary(current: 4, studied: false),
          settings: settings,
          now: morning,
        ),
        DateTime(2026, 11, 28, 19),
      );
    });

    test('tomorrow once today is safe', () {
      expect(
        nextStreakReminder(
          summary: summary(current: 5, studied: true),
          settings: settings,
          now: morning,
        ),
        DateTime(2026, 11, 29, 19),
      );
    });

    test('none without a streak, after the time, or when turned off', () {
      expect(
        nextStreakReminder(
          summary: summary(current: 0, studied: false),
          settings: settings,
          now: morning,
        ),
        isNull,
      );
      expect(
        nextStreakReminder(
          summary: summary(current: 4, studied: false),
          settings: settings,
          now: night,
        ),
        isNull,
      );
      expect(
        nextStreakReminder(
          summary: summary(current: 4, studied: false),
          settings: const StreakReminderSettings(enabled: false),
          now: morning,
        ),
        isNull,
      );
    });
  });

  testWidgets('home week shows seven days and the restore button', (
    tester,
  ) async {
    await _pump(tester, const HomeStreakWeek(placeholder: Text('loading')));
    expect(find.byType(StreakDayDot), findsNWidgets(7));
    expect(find.text('Pulihkan streak 6 hari'), findsOneWidget);
  });

  testWidgets('the ended dialog shows the week with the lost days marked', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StreakEndedDialog(summary: StreakSummary.fromJson(_json())),
        ),
      ),
    );
    expect(find.text('Streak harianmu telah berakhir'), findsOneWidget);
    expect(find.byKey(const Key('streak-ended-calendar')), findsOneWidget);
    // Five shown days keep their dot; the two missed ones are crossed out.
    expect(find.byType(StreakDayDot), findsNWidgets(5));
    expect(find.text('26'), findsOneWidget);
    expect(
      find.text(
        'Kamu melewatkan 2 hari. Pulihkan supaya streak-mu kembali jadi 6 hari.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('one ad per missed day, with progress', (tester) async {
    final unlocks = await _pump(
      tester,
      StreakRestoreSheet(summary: StreakSummary.fromJson(_json())),
    );
    expect(find.text('Tonton iklan 1 dari 2'), findsOneWidget);
    await tester.tap(find.byKey(const Key('streak-restore-ad')));
    await tester.pumpAndSettle();
    expect(unlocks.intents, ['streak-restore:2026-11-26']);
  });

  testWidgets('a closed ad restores nothing and says why', (tester) async {
    await _pump(
      tester,
      StreakRestoreSheet(summary: StreakSummary.fromJson(_json())),
      adOutcome: RewardedAdOutcome.unavailable,
    );
    await tester.tap(find.byKey(const Key('streak-restore-ad')));
    await tester.pumpAndSettle();
    expect(
      find.text('Iklan belum tersedia, coba lagi sebentar.'),
      findsOneWidget,
    );
  });

  testWidgets('Lifetime restores free days first, then is done', (
    tester,
  ) async {
    final streaks = _Streaks();
    await _pump(
      tester,
      StreakRestoreSheet(summary: StreakSummary.fromJson(_json(freeLeft: 3))),
      lifetime: true,
      streaks: streaks,
    );
    expect(find.text('Pulihkan gratis (3 tersisa bulan ini)'), findsOneWidget);
    await tester.tap(find.byKey(const Key('streak-restore-free')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('streak-restore-free')));
    await tester.pumpAndSettle();
    expect(streaks.restored, ['2026-11-26', '2026-11-27']);
    expect(find.text('Streak-mu sekarang 6 hari.'), findsOneWidget);
    expect(
      find.text('Milestone 3 hari tercapai: +20 XP bonus'),
      findsOneWidget,
    );
  });

  testWidgets('result screen celebrates the streak and its milestone', (
    tester,
  ) async {
    await _pump(
      tester,
      const XpResultBadge(
        gain: XpGain(
          awarded: 50,
          total: 120,
          streak: 7,
          streakExtended: true,
          streakMilestone: 7,
          streakBonusXp: 50,
        ),
      ),
    );
    expect(find.byKey(const Key('streak-celebration')), findsOneWidget);
    expect(find.text('Milestone 7 hari!'), findsOneWidget);
    expect(find.text('+50 XP bonus streak'), findsOneWidget);
  });

  testWidgets('no celebration for a second activity the same day', (
    tester,
  ) async {
    await _pump(
      tester,
      const XpResultBadge(gain: XpGain(awarded: 50, total: 120, streak: 7)),
    );
    expect(find.byKey(const Key('streak-celebration')), findsNothing);
  });
}
