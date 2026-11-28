import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:nihongo_master/core/localization/app_localizations.dart';
import 'package:nihongo_master/core/unlock/locked_content.dart';
import 'package:nihongo_master/features/streak/data/streak_repository.dart';
import 'package:nihongo_master/features/streak/presentation/streak_restore_sheet.dart';
import 'package:nihongo_master/features/streak/presentation/streak_widgets.dart';
import 'package:nihongo_master/shared/presentation/widgets/motion.dart';

/// Streak details: current and best streak, the restore offer, a month
/// calendar (restored days marked with a shield), milestones and, for
/// Lifetime, this month's free restores.
class StreakScreen extends ConsumerWidget {
  const StreakScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final streak = ref.watch(streakProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Streak')),
      body: streak.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (_, __) => _Retry(onRetry: () => ref.invalidate(streakProvider)),
        data: (summary) => summary == null
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(
                    'Masuk untuk menyimpan streak'.localized(context),
                    textAlign: TextAlign.center,
                  ),
                ),
              )
            : RefreshIndicator(
                onRefresh: () async {
                  ref.invalidate(streakProvider);
                  await ref.read(streakProvider.future);
                },
                child: _StreakBody(summary: summary),
              ),
      ),
    );
  }
}

class _StreakBody extends ConsumerWidget {
  const _StreakBody({required this.summary});

  final StreakSummary summary;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final offer = summary.restore;
    final next = summary.nextMilestone;
    final lifetime = hasLifetimeAccess(ref);
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
      children: [
        SakuraCard(
          child: Row(
            children: [
              const Text('🔥', style: TextStyle(fontSize: 44)),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '{n} hari'
                          .localized(context)
                          .replaceAll('{n}', '${summary.current}'),
                      key: const Key('streak-current'),
                      style: theme.textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    Text(
                      'Rekor terpanjang: {n} hari'
                          .localized(context)
                          .replaceAll('{n}', '${summary.best}'),
                      key: const Key('streak-best'),
                      style: theme.textTheme.bodyMedium,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        if (offer != null) ...[
          const SizedBox(height: 12),
          FilledButton.icon(
            key: const Key('streak-screen-restore'),
            onPressed: () => showStreakRestoreSheet(context, summary),
            icon: const Icon(Icons.shield_rounded),
            label: Text(
              'Pulihkan streak {n} hari'
                  .localized(context)
                  .replaceAll('{n}', '${offer.streakIfRestored}'),
            ),
          ),
        ],
        if (next != null) ...[
          const SizedBox(height: 12),
          SakuraCard(
            child: Row(
              children: [
                const Icon(Icons.flag_rounded),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Milestone berikutnya: {days} hari (+{xp} XP) — {left} hari lagi'
                        .localized(context)
                        .replaceAll('{days}', '${next.days}')
                        .replaceAll('{xp}', '${next.bonusXp}')
                        .replaceAll('{left}', '${next.days - summary.current}'),
                    key: const Key('streak-next-milestone'),
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 12),
        SakuraCard(child: _MonthCalendar(summary: summary)),
        const SizedBox(height: 12),
        _Legend(),
        const SizedBox(height: 16),
        Text(
          'Milestone'.localized(context),
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w800,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final m in summary.milestones)
              Chip(
                key: Key('streak-milestone-${m.days}'),
                avatar: Icon(
                  m.reached
                      ? Icons.emoji_events_rounded
                      : Icons.lock_outline_rounded,
                  size: 18,
                ),
                label: Text(
                  '{days} hari · +{xp} XP'
                      .localized(context)
                      .replaceAll('{days}', '${m.days}')
                      .replaceAll('{xp}', '${m.bonusXp}'),
                ),
              ),
          ],
        ),
        if (lifetime && summary.freeRestoresLeft != null) ...[
          const SizedBox(height: 16),
          Text(
            'Pulihkan gratis bulan ini: {left} dari {total} hari'
                .localized(context)
                .replaceAll('{left}', '${summary.freeRestoresLeft}')
                .replaceAll('{total}', '${summary.freeRestoresPerMonth}'),
            key: const Key('streak-free-left'),
            style: theme.textTheme.bodyMedium,
          ),
        ],
        const SizedBox(height: 16),
        TextButton.icon(
          onPressed: () => context.push('/notifications'),
          icon: const Icon(Icons.alarm_rounded),
          label: Text('Atur pengingat streak'.localized(context)),
        ),
      ],
    );
  }
}

/// A month grid (Monday first). Arrows move between the months covered by
/// the last 120 days.
class _MonthCalendar extends StatefulWidget {
  const _MonthCalendar({required this.summary});

  final StreakSummary summary;

  @override
  State<_MonthCalendar> createState() => _MonthCalendarState();
}

class _MonthCalendarState extends State<_MonthCalendar> {
  late DateTime _month = _monthOf(widget.summary.today);

  static DateTime _monthOf(String date) {
    final parsed = DateTime.tryParse(date) ?? DateTime.now();
    return DateTime(parsed.year, parsed.month);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final english = AppLocalizations.of(context).locale.languageCode == 'en';
    final days = widget.summary.days;
    final first = days.isEmpty ? _month : _monthOf(days.first.date);
    final last = _monthOf(widget.summary.today);
    final canBack = _month.isAfter(first);
    final canForward = _month.isBefore(last);
    final daysInMonth = DateTime(_month.year, _month.month + 1, 0).day;
    final leading = DateTime(_month.year, _month.month).weekday - 1;
    final letters = english
        ? const ['M', 'T', 'W', 'T', 'F', 'S', 'S']
        : const ['S', 'S', 'R', 'K', 'J', 'S', 'M'];
    String key(int day) =>
        '${_month.year.toString().padLeft(4, '0')}-${_month.month.toString().padLeft(2, '0')}-${day.toString().padLeft(2, '0')}';

    return Column(
      children: [
        Row(
          children: [
            IconButton(
              tooltip: 'Bulan sebelumnya'.localized(context),
              onPressed: canBack
                  ? () => setState(
                      () => _month = DateTime(_month.year, _month.month - 1),
                    )
                  : null,
              icon: const Icon(Icons.chevron_left_rounded),
            ),
            Expanded(
              child: Text(
                DateFormat.yMMMM(english ? 'en' : 'id').format(_month),
                key: const Key('streak-calendar-month'),
                textAlign: TextAlign.center,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            IconButton(
              tooltip: 'Bulan berikutnya'.localized(context),
              onPressed: canForward
                  ? () => setState(
                      () => _month = DateTime(_month.year, _month.month + 1),
                    )
                  : null,
              icon: const Icon(Icons.chevron_right_rounded),
            ),
          ],
        ),
        const SizedBox(height: 4),
        GridView.count(
          crossAxisCount: 7,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 6,
          children: [
            for (final letter in letters)
              Center(
                child: Text(
                  letter,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            for (var i = 0; i < leading; i++) const SizedBox.shrink(),
            for (var day = 1; day <= daysInMonth; day++)
              _CalendarCell(
                day: day,
                status: widget.summary.statusOn(key(day)),
              ),
          ],
        ),
      ],
    );
  }
}

class _CalendarCell extends StatelessWidget {
  const _CalendarCell({required this.day, required this.status});

  final int day;

  /// Null for days outside the last 120 days or in the future.
  final StreakDayStatus? status;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final status = this.status;
    if (status == null || status == StreakDayStatus.missed) {
      return Center(
        child: Text(
          '$day',
          style: theme.textTheme.bodySmall?.copyWith(
            color: status == null
                ? theme.colorScheme.outlineVariant
                : theme.colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }
    return Center(
      child: Stack(
        alignment: Alignment.center,
        children: [
          StreakDayDot(status: status, size: 32),
          if (status == StreakDayStatus.today)
            Text(
              '$day',
              style: theme.textTheme.bodySmall?.copyWith(
                fontWeight: FontWeight.w800,
              ),
            ),
        ],
      ),
    );
  }
}

class _Legend extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.bodySmall;
    Widget item(StreakDayStatus status, String label) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        StreakDayDot(status: status, size: 18),
        const SizedBox(width: 6),
        Text(label.localized(context), style: style),
      ],
    );
    return Wrap(
      spacing: 14,
      runSpacing: 8,
      alignment: WrapAlignment.center,
      children: [
        item(StreakDayStatus.studied, 'Belajar'),
        item(StreakDayStatus.restored, 'Dipulihkan'),
        item(StreakDayStatus.today, 'Hari ini'),
      ],
    );
  }
}

class _Retry extends StatelessWidget {
  const _Retry({required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text('Streak belum dapat dimuat'.localized(context)),
          const SizedBox(height: 8),
          OutlinedButton(
            onPressed: onRetry,
            child: Text('Coba lagi'.localized(context)),
          ),
        ],
      ),
    );
  }
}
