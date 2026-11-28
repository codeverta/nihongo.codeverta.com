import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:nihongo_master/core/network/dio_client.dart';
import 'package:nihongo_master/core/unlock/unlock_repository.dart';
import 'package:nihongo_master/features/auth/presentation/controllers/auth_controller.dart';

/// How one calendar day counts for the streak.
enum StreakDayStatus {
  studied,

  /// Missed, then kept by a rewarded ad or a Lifetime free restore.
  restored,
  missed,

  /// Today, not studied yet (still possible).
  today;

  static StreakDayStatus parse(Object? value) => switch (value) {
    'studied' => StreakDayStatus.studied,
    'restored' => StreakDayStatus.restored,
    'today' => StreakDayStatus.today,
    _ => StreakDayStatus.missed,
  };

  bool get counts =>
      this == StreakDayStatus.studied || this == StreakDayStatus.restored;
}

@immutable
class StreakDay {
  const StreakDay(this.date, this.status);

  /// Calendar date in the study timezone, "2026-11-28".
  final String date;
  final StreakDayStatus status;
}

/// Missed days that can still be restored, oldest first.
@immutable
class StreakRestoreOffer {
  const StreakRestoreOffer({
    required this.missedDays,
    required this.deadline,
    required this.streakIfRestored,
  });

  static StreakRestoreOffer? fromJson(Object? json) {
    if (json is! Map) return null;
    final days = [
      for (final day in (json['missedDays'] as List?) ?? const [])
        if (day is String) day,
    ];
    if (days.isEmpty) return null;
    return StreakRestoreOffer(
      missedDays: days,
      deadline:
          DateTime.tryParse('${json['deadline'] ?? ''}')?.toUtc() ??
          DateTime.now().toUtc(),
      streakIfRestored: (json['streakIfRestored'] as num?)?.toInt() ?? 0,
    );
  }

  final List<String> missedDays;

  /// When restoring stops being possible.
  final DateTime deadline;
  final int streakIfRestored;
}

@immutable
class StreakMilestone {
  const StreakMilestone({
    required this.days,
    required this.bonusXp,
    this.reached = false,
  });

  static StreakMilestone? fromJson(Object? json) {
    if (json is! Map) return null;
    return StreakMilestone(
      days: (json['days'] as num?)?.toInt() ?? 0,
      bonusXp: (json['bonusXp'] as num?)?.toInt() ?? 0,
      reached: json['reached'] == true,
    );
  }

  final int days;
  final int bonusXp;
  final bool reached;
}

/// `GET /v1/me/streak`.
@immutable
class StreakSummary {
  const StreakSummary({
    required this.current,
    required this.best,
    required this.studiedToday,
    required this.today,
    required this.timezone,
    required this.days,
    required this.milestones,
    this.restore,
    this.nextMilestone,
    this.freeRestoresLeft,
    this.freeRestoresPerMonth = 3,
  });

  factory StreakSummary.fromJson(Map<String, dynamic> json) => StreakSummary(
    current: (json['current'] as num?)?.toInt() ?? 0,
    best: (json['best'] as num?)?.toInt() ?? 0,
    studiedToday: json['studiedToday'] == true,
    today: '${json['today'] ?? ''}',
    timezone: '${json['timezone'] ?? 'Asia/Jakarta'}',
    days: [
      for (final day in (json['days'] as List?) ?? const [])
        if (day is Map)
          StreakDay('${day['date']}', StreakDayStatus.parse(day['status'])),
    ],
    restore: StreakRestoreOffer.fromJson(json['restore']),
    milestones: ((json['milestones'] as List?) ?? const [])
        .map(StreakMilestone.fromJson)
        .whereType<StreakMilestone>()
        .toList(growable: false),
    nextMilestone: StreakMilestone.fromJson(json['nextMilestone']),
    freeRestoresLeft: (json['freeRestoresLeft'] as num?)?.toInt(),
    freeRestoresPerMonth: (json['freeRestoresPerMonth'] as num?)?.toInt() ?? 3,
  );

  final int current;
  final int best;
  final bool studiedToday;
  final String today;
  final String timezone;

  /// The last 120 days, oldest first.
  final List<StreakDay> days;
  final StreakRestoreOffer? restore;
  final List<StreakMilestone> milestones;
  final StreakMilestone? nextMilestone;

  /// This month's free restores; only set for Lifetime accounts.
  final int? freeRestoresLeft;
  final int freeRestoresPerMonth;

  /// The last [count] days, oldest first.
  List<StreakDay> lastDays(int count) =>
      days.length <= count ? days : days.sublist(days.length - count);

  StreakDayStatus? statusOn(String date) {
    for (final day in days) {
      if (day.date == date) return day.status;
    }
    return null;
  }
}

/// What one restored day earned.
@immutable
class StreakRestoreResult {
  const StreakRestoreResult({
    required this.streak,
    this.milestone = 0,
    this.bonusXp = 0,
  });

  final StreakSummary? streak;
  final int milestone;
  final int bonusXp;
}

class StreakRepository {
  StreakRepository(this._dio);
  final Dio _dio;

  Future<StreakSummary> fetch() async {
    final response = await _dio.get<Map<String, dynamic>>('/me/streak');
    return StreakSummary.fromJson(
      response.data?['data'] as Map<String, dynamic>? ?? const {},
    );
  }

  /// Restores [day] without an ad (Lifetime, within the monthly allowance).
  Future<StreakRestoreResult> restoreFree(String day) async {
    try {
      final response = await _dio.post<Map<String, dynamic>>(
        '/me/streak/restore-free',
        data: {'day': day},
      );
      final data = response.data?['data'];
      final map = data is Map<String, dynamic>
          ? data
          : const <String, dynamic>{};
      final streak = map['streak'];
      return StreakRestoreResult(
        streak: streak is Map<String, dynamic>
            ? StreakSummary.fromJson(streak)
            : null,
        milestone: (map['milestone'] as num?)?.toInt() ?? 0,
        bonusXp: (map['bonusXp'] as num?)?.toInt() ?? 0,
      );
    } on DioException catch (error) {
      throw UnlockException.from(error);
    }
  }
}

final streakRepositoryProvider = Provider<StreakRepository>(
  (ref) => StreakRepository(ref.watch(dioProvider)),
);

/// The signed-in account's streak; null for guests, who have none.
final streakProvider = FutureProvider.autoDispose<StreakSummary?>((ref) {
  final userId = ref.watch(authControllerProvider.select((s) => s.user?.id));
  if (userId == null) return null;
  return ref.watch(streakRepositoryProvider).fetch();
});
