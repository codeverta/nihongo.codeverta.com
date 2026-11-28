import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:nihongo_master/core/localization/app_localizations.dart';
import 'package:nihongo_master/core/notifications/streak_reminder.dart';
import 'package:nihongo_master/core/routing/app_router.dart';
import 'package:nihongo_master/core/storage/shared_preferences_provider.dart';
import 'package:nihongo_master/features/home/presentation/controllers/home_controller.dart';
import 'package:nihongo_master/features/streak/data/streak_repository.dart';
import 'package:nihongo_master/features/streak/presentation/streak_restore_sheet.dart';
import 'package:nihongo_master/shared/presentation/widgets/motion.dart';

const streakPath = '/streak';

/// Weekday initial for a "2026-11-28" date.
String streakWeekdayLetter(BuildContext context, String date) {
  final parsed = DateTime.tryParse(date);
  if (parsed == null) return '';
  final english = AppLocalizations.of(context).locale.languageCode == 'en';
  const id = ['S', 'S', 'R', 'K', 'J', 'S', 'M']; // Senin .. Minggu
  const en = ['M', 'T', 'W', 'T', 'F', 'S', 'S'];
  return (english ? en : id)[parsed.weekday - 1];
}

/// One day dot: flame when studied, shield when restored, ring for today,
/// faint circle when missed.
class StreakDayDot extends StatelessWidget {
  const StreakDayDot({required this.status, this.size = 30, super.key});

  final StreakDayStatus status;
  final double size;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (Color background, Widget? child, Border? border) = switch (status) {
      StreakDayStatus.studied => (
        scheme.primary,
        Icon(
          Icons.local_fire_department_rounded,
          size: size * 0.6,
          color: scheme.onPrimary,
        ),
        null,
      ),
      StreakDayStatus.restored => (
        scheme.primaryContainer,
        Icon(
          Icons.shield_rounded,
          size: size * 0.55,
          color: scheme.onPrimaryContainer,
        ),
        null,
      ),
      StreakDayStatus.today => (
        Colors.transparent,
        null,
        Border.all(color: scheme.primary, width: 2),
      ),
      StreakDayStatus.missed => (scheme.surfaceContainerHighest, null, null),
    };
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: background,
        shape: BoxShape.circle,
        border: border,
      ),
      child: child == null ? null : Center(child: child),
    );
  }
}

/// The last seven days plus the restore button, inside the Beranda progress
/// card. Falls back to [placeholder] until the streak has loaded.
class HomeStreakWeek extends ConsumerWidget {
  const HomeStreakWeek({required this.placeholder, super.key});

  final Widget placeholder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final summary = ref.watch(streakProvider).valueOrNull;
    if (summary == null || summary.days.isEmpty) return placeholder;
    final theme = Theme.of(context);
    final week = summary.lastDays(7);
    final offer = summary.restore;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          key: const Key('home-streak-week'),
          borderRadius: BorderRadius.circular(12),
          onTap: () => context.push(streakPath),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 4),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                for (final day in week)
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        streakWeekdayLetter(context, day.date),
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                          fontWeight: day.date == summary.today
                              ? FontWeight.w900
                              : null,
                        ),
                      ),
                      const SizedBox(height: 4),
                      StreakDayDot(status: day.status, size: 28),
                    ],
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        if (offer != null)
          FilledButton.tonalIcon(
            key: const Key('home-streak-restore'),
            onPressed: () => showStreakRestoreSheet(context, summary),
            icon: const Icon(Icons.shield_rounded, size: 18),
            label: Text(
              'Pulihkan streak {n} hari'
                  .localized(context)
                  .replaceAll('{n}', '${offer.streakIfRestored}'),
            ),
          )
        else
          Text(
            summary.studiedToday
                ? 'Streak hari ini aman. Sampai jumpa besok!'.localized(context)
                : summary.current > 0
                ? 'Pertahankan streak dengan menyelesaikan kuis hari ini.'
                      .localized(context)
                : 'Selesaikan 1 kuis atau ujian hari ini untuk memulai streak.'
                      .localized(context),
            style: theme.textTheme.bodySmall,
          ),
      ],
    );
  }
}

/// Guests have no streak: invite them to sign in to keep one.
class HomeStreakGuestCard extends StatelessWidget {
  const HomeStreakGuestCard({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SakuraCard(
      key: const Key('home-streak-guest'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => context.push(AppRoutes.loginPath),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Row(
            children: [
              const Text('🔥', style: TextStyle(fontSize: 18)),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Masuk untuk menyimpan streak'.localized(context),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Icon(
                Icons.chevron_right_rounded,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

const _promptedKey = 'streak_restore_prompted_gap';

/// Shows the "your streak broke" dialog once per gap (keyed by its first
/// missed day) when Beranda opens, reloads the streak whenever Beranda does
/// (after a finished activity), and keeps the daily reminder scheduled.
/// Draws nothing itself.
class StreakRestorePrompt extends ConsumerStatefulWidget {
  const StreakRestorePrompt({super.key});

  @override
  ConsumerState<StreakRestorePrompt> createState() =>
      _StreakRestorePromptState();
}

class _StreakRestorePromptState extends ConsumerState<StreakRestorePrompt> {
  var _shown = false;

  void _maybeShow(StreakSummary? summary) {
    if (summary != null) {
      unawaited(
        ref
            .read(streakReminderSchedulerProvider)
            .sync(
              summary,
              languageCode: AppLocalizations.of(context).locale.languageCode,
            ),
      );
    }
    final offer = summary?.restore;
    if (_shown || summary == null || offer == null) return;
    final prefs = ref.read(sharedPreferencesProvider);
    final gap = offer.missedDays.first;
    if (prefs.getString(_promptedKey) == gap) return;
    _shown = true;
    unawaited(prefs.setString(_promptedKey, gap));
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final restore = await showDialog<bool>(
        context: context,
        builder: (context) => StreakEndedDialog(summary: summary),
      );
      if ((restore ?? false) && mounted) {
        await showStreakRestoreSheet(context, summary);
      }
    });
  }

  @override
  void initState() {
    super.initState();
    ref
      ..listenManual<AsyncValue<StreakSummary?>>(
        streakProvider,
        (_, next) => _maybeShow(next.valueOrNull),
        fireImmediately: true,
      )
      // Beranda reloads after every finished activity; so does the streak.
      ..listenManual(homeDashboardProvider, (previous, next) {
        if (previous?.hasValue ?? false) ref.invalidate(streakProvider);
      });
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}

/// "Your daily streak has ended": a grey flame, the last seven days with the
/// missed ones marked, and the restore offer. Pops true to restore.
class StreakEndedDialog extends StatelessWidget {
  const StreakEndedDialog({required this.summary, super.key});

  final StreakSummary summary;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final offer = summary.restore;
    final missed = offer?.missedDays.toSet() ?? const <String>{};
    final week = summary.lastDays(7);
    return Dialog(
      key: const Key('streak-ended-dialog'),
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 28, 20, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Icon(
                    Icons.local_fire_department_rounded,
                    size: 72,
                    color: scheme.outlineVariant,
                  ),
                  Positioned(
                    right: -2,
                    bottom: 4,
                    child: CircleAvatar(
                      radius: 13,
                      backgroundColor: scheme.error,
                      child: Icon(
                        Icons.close_rounded,
                        size: 18,
                        color: scheme.onError,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            Text(
              'Streak harianmu telah berakhir'.localized(context),
              textAlign: TextAlign.center,
              style: theme.textTheme.titleLarge?.copyWith(
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 18),
            if (week.isNotEmpty)
              Container(
                key: const Key('streak-ended-calendar'),
                padding: const EdgeInsets.symmetric(
                  horizontal: 8,
                  vertical: 12,
                ),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHigh,
                  borderRadius: BorderRadius.circular(18),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    for (final day in week)
                      _EndedDay(
                        day: day,
                        letter: streakWeekdayLetter(context, day.date),
                        lost: missed.contains(day.date),
                        today: day.date == summary.today,
                      ),
                  ],
                ),
              ),
            const SizedBox(height: 14),
            if (offer != null)
              Text(
                'Kamu melewatkan {n} hari. Pulihkan supaya streak-mu kembali jadi {streak} hari.'
                    .localized(context)
                    .replaceAll('{n}', '${offer.missedDays.length}')
                    .replaceAll('{streak}', '${offer.streakIfRestored}'),
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            const SizedBox(height: 18),
            FilledButton.icon(
              key: const Key('streak-prompt-restore'),
              onPressed: () => Navigator.of(context).pop(true),
              icon: const Icon(Icons.shield_rounded, size: 18),
              label: Text('Pulihkan'.localized(context)),
            ),
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: Text('Nanti'.localized(context)),
            ),
          ],
        ),
      ),
    );
  }
}

class _EndedDay extends StatelessWidget {
  const _EndedDay({
    required this.day,
    required this.letter,
    required this.lost,
    required this.today,
  });

  final StreakDay day;
  final String letter;

  /// A missed day that broke the streak (and can still be restored).
  final bool lost;
  final bool today;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final date = DateTime.tryParse(day.date);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          letter,
          style: theme.textTheme.labelSmall?.copyWith(
            color: scheme.onSurfaceVariant,
            fontWeight: today ? FontWeight.w900 : null,
          ),
        ),
        const SizedBox(height: 6),
        if (lost)
          Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: scheme.errorContainer,
              border: Border.all(color: scheme.error, width: 1.5),
            ),
            child: Icon(Icons.close_rounded, size: 16, color: scheme.error),
          )
        else
          StreakDayDot(status: day.status, size: 30),
        const SizedBox(height: 4),
        Text(
          date == null ? '' : '${date.day}',
          style: theme.textTheme.labelSmall?.copyWith(
            color: lost ? scheme.error : scheme.onSurfaceVariant,
            fontWeight: lost || today ? FontWeight.w800 : null,
          ),
        ),
      ],
    );
  }
}
