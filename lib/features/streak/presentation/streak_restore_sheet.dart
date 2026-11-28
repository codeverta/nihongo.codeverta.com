import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:nihongo_master/core/ads/ads_controller.dart';
import 'package:nihongo_master/core/ads/interstitial_ads.dart';
import 'package:nihongo_master/core/localization/app_localizations.dart';
import 'package:nihongo_master/core/localization/region_formatters.dart';
import 'package:nihongo_master/core/unlock/locked_content.dart';
import 'package:nihongo_master/core/unlock/unlock_flow.dart';
import 'package:nihongo_master/core/unlock/unlock_repository.dart';
import 'package:nihongo_master/features/home/presentation/controllers/home_controller.dart';
import 'package:nihongo_master/features/profile/data/gamification_repository.dart';
import 'package:nihongo_master/features/streak/data/streak_repository.dart';

/// Opens the restore sheet for [summary]'s missed days. Returns true when the
/// streak was fully restored.
Future<bool> showStreakRestoreSheet(
  BuildContext context,
  StreakSummary summary,
) async {
  final restored = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => StreakRestoreSheet(summary: summary),
  );
  return restored ?? false;
}

/// One rewarded ad restores one missed day ("Iklan 2 dari 3"). Lifetime
/// accounts first use their free days of the month. The server verifies
/// every ad with Google before a day counts; there is no fallback.
class StreakRestoreSheet extends ConsumerStatefulWidget {
  const StreakRestoreSheet({required this.summary, super.key});

  final StreakSummary summary;

  @override
  ConsumerState<StreakRestoreSheet> createState() => _StreakRestoreSheetState();
}

class _StreakRestoreSheetState extends ConsumerState<StreakRestoreSheet> {
  late StreakSummary _summary = widget.summary;
  late final int _totalDays = widget.summary.restore?.missedDays.length ?? 0;
  var _busy = false;
  var _pendingNonce = '';
  String? _message;
  var _bonusXp = 0;
  var _milestone = 0;

  List<String> get _remaining => _summary.restore?.missedDays ?? const [];
  bool get _done => _remaining.isEmpty;

  void _applied(StreakSummary? next, {int milestone = 0, int bonusXp = 0}) {
    ref
      ..invalidate(streakProvider)
      ..invalidate(homeDashboardProvider)
      ..invalidate(gamificationProvider);
    setState(() {
      _message = null;
      if (milestone > 0) _milestone = milestone;
      _bonusXp += bonusXp;
      if (next != null) _summary = next;
    });
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      await action();
    } on UnlockException catch (error) {
      if (!mounted) return;
      if (error.code == 'streak_not_restorable') {
        // Already restored elsewhere, or the window just closed.
        final fresh = await ref.read(streakRepositoryProvider).fetch();
        if (mounted) _applied(fresh);
      }
      if (mounted) {
        setState(
          () => _message = error.message.isNotEmpty
              ? error.message
              : 'Belum dapat memulihkan streak. Periksa koneksi lalu coba lagi.',
        );
      }
    } on Object {
      if (mounted) {
        setState(
          () => _message =
              'Belum dapat memulihkan streak. Periksa koneksi lalu coba lagi.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _restoreFree() => _run(() async {
    final result = await ref
        .read(streakRepositoryProvider)
        .restoreFree(_remaining.first);
    if (mounted) {
      _applied(
        result.streak,
        milestone: result.milestone,
        bonusXp: result.bonusXp,
      );
    }
  });

  Future<void> _watchAd(String unitId) => _run(() async {
    final flow = ref.read(unlockFlowProvider);
    final attempt = _pendingNonce.isNotEmpty
        ? await flow.claim(_pendingNonce)
        : await flow.watchAd(
            UnlockTarget('streak-restore', _remaining.first),
            unitId,
          );
    if (!mounted) return;
    if (attempt.outcome != UnlockOutcome.adUnavailable) {
      ref.read(interstitialControllerProvider).markFullScreenAdShown();
    }
    switch (attempt.outcome) {
      case UnlockOutcome.unlocked:
        _pendingNonce = '';
        final fresh = await ref.read(streakRepositoryProvider).fetch();
        if (mounted) _applied(fresh);
      case UnlockOutcome.cancelled:
        setState(
          () => _message =
              'Iklan ditutup sebelum selesai. Tonton sampai habis untuk memulihkan streak.',
        );
      case UnlockOutcome.adUnavailable:
        setState(() => _message = 'Iklan belum tersedia, coba lagi sebentar.');
      case UnlockOutcome.pending:
        setState(() {
          _pendingNonce = attempt.nonce;
          _message =
              'Iklan sudah ditonton, tetapi konfirmasi dari Google belum sampai. Coba periksa lagi.';
        });
    }
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final lifetime = hasLifetimeAccess(ref);
    final freeLeft = lifetime ? _summary.freeRestoresLeft ?? 0 : 0;
    final placement = ref.watch(optInAdsReadyProvider).valueOrNull;
    final unitId = placement?.unlockRewarded.usable ?? false
        ? placement!.unlockRewarded.unitId
        : null;
    final restoredSoFar = _totalDays - _remaining.length;
    final offer = _summary.restore;

    final children = <Widget>[];
    if (_done) {
      children.addAll([
        const Center(child: Text('🔥', style: TextStyle(fontSize: 48))),
        const SizedBox(height: 8),
        Text(
          'Streak dipulihkan!'.localized(context),
          textAlign: TextAlign.center,
          style: theme.textTheme.titleLarge?.copyWith(
            fontWeight: FontWeight.w900,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          'Streak-mu sekarang {n} hari.'
              .localized(context)
              .replaceAll('{n}', '${_summary.current}'),
          key: const Key('streak-restore-done'),
          textAlign: TextAlign.center,
        ),
        if (_bonusXp > 0) ...[
          const SizedBox(height: 6),
          Text(
            'Milestone {days} hari tercapai: +{xp} XP bonus'
                .localized(context)
                .replaceAll('{days}', '$_milestone')
                .replaceAll('{xp}', '$_bonusXp'),
            textAlign: TextAlign.center,
            style: TextStyle(
              fontWeight: FontWeight.w800,
              color: theme.colorScheme.primary,
            ),
          ),
        ],
        const SizedBox(height: 16),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: Text('Lanjut belajar'.localized(context)),
        ),
      ]);
    } else {
      children.addAll([
        Text(
          'Pulihkan streak'.localized(context),
          style: theme.textTheme.titleLarge?.copyWith(
            fontWeight: FontWeight.w900,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          'Kamu melewatkan {n} hari. Pulihkan supaya streak-mu kembali jadi {streak} hari.'
              .localized(context)
              .replaceAll('{n}', '$_totalDays')
              .replaceAll('{streak}', '${offer?.streakIfRestored ?? 0}'),
        ),
        if (offer != null) ...[
          const SizedBox(height: 4),
          Text(
            'Bisa dipulihkan sampai {date}.'
                .localized(context)
                .replaceAll(
                  '{date}',
                  regionalDate(
                    offer.deadline.subtract(const Duration(minutes: 1)),
                    localeName: appRegionLocaleName(context),
                  ),
                ),
            style: theme.textTheme.bodySmall,
          ),
        ],
        if (_totalDays > 1) ...[
          const SizedBox(height: 14),
          LinearProgressIndicator(
            value: restoredSoFar / _totalDays,
            minHeight: 6,
            borderRadius: BorderRadius.circular(6),
          ),
          const SizedBox(height: 6),
          Text(
            '{done} dari {total} hari dipulihkan'
                .localized(context)
                .replaceAll('{done}', '$restoredSoFar')
                .replaceAll('{total}', '$_totalDays'),
            style: theme.textTheme.bodySmall,
          ),
        ],
        const SizedBox(height: 16),
        if (freeLeft > 0)
          FilledButton.icon(
            key: const Key('streak-restore-free'),
            onPressed: _busy ? null : _restoreFree,
            icon: const Icon(Icons.workspace_premium_rounded),
            label: Text(
              'Pulihkan gratis ({n} tersisa bulan ini)'
                  .localized(context)
                  .replaceAll('{n}', '$freeLeft'),
            ),
          )
        else
          FilledButton.icon(
            key: const Key('streak-restore-ad'),
            onPressed: _busy || unitId == null ? null : () => _watchAd(unitId),
            icon: _busy
                ? const SizedBox.square(
                    dimension: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Icon(
                    _pendingNonce.isEmpty
                        ? Icons.play_circle_outline_rounded
                        : Icons.refresh_rounded,
                  ),
            label: Text(
              _pendingNonce.isNotEmpty
                  ? 'Periksa lagi'.localized(context)
                  : _totalDays > 1
                  ? 'Tonton iklan {i} dari {n}'
                        .localized(context)
                        .replaceAll('{i}', '${restoredSoFar + 1}')
                        .replaceAll('{n}', '$_totalDays')
                  : 'Tonton iklan untuk memulihkan'.localized(context),
            ),
          ),
        if (freeLeft <= 0 && unitId == null) ...[
          const SizedBox(height: 8),
          Text(
            'Iklan belum tersedia, coba lagi sebentar.'.localized(context),
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall,
          ),
        ],
      ]);
    }
    if (_message != null) {
      children.addAll([
        const SizedBox(height: 10),
        Text(
          _message!.localized(context),
          key: const Key('streak-restore-message'),
          textAlign: TextAlign.center,
          style: TextStyle(color: theme.colorScheme.error),
        ),
      ]);
    }

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: children,
        ),
      ),
    );
  }
}
