import 'package:flutter/material.dart';
import 'package:nihongo_master/core/gamification/xp_gain.dart';
import 'package:nihongo_master/core/localization/app_localizations.dart';

/// Shown on a result screen for the activity that made today count for the
/// streak: a flame that pops in, and a bigger banner when a milestone (7, 30,
/// 100 days…) was reached with its bonus XP. It sits above the XP pills, so
/// it is seen before leaving the result (where an interstitial may follow).
class StreakCelebration extends StatelessWidget {
  const StreakCelebration({required this.gain, super.key});

  final XpGain gain;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final milestone = gain.streakMilestone > 0;
    final reduceMotion = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    return TweenAnimationBuilder<double>(
      key: const Key('streak-celebration'),
      tween: Tween(begin: reduceMotion ? 1 : 0.4, end: 1),
      duration: reduceMotion
          ? Duration.zero
          : const Duration(milliseconds: 650),
      curve: Curves.elasticOut,
      builder: (context, scale, child) =>
          Transform.scale(scale: scale, child: child),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: milestone ? scheme.tertiaryContainer : scheme.primaryContainer,
          borderRadius: BorderRadius.circular(18),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('🔥', style: TextStyle(fontSize: milestone ? 44 : 32)),
            const SizedBox(height: 4),
            Text(
              milestone
                  ? 'Milestone {n} hari!'
                        .localized(context)
                        .replaceAll('{n}', '${gain.streakMilestone}')
                  : 'Streak {n} hari!'
                        .localized(context)
                        .replaceAll('{n}', '${gain.streak}'),
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w900,
              ),
            ),
            if (milestone && gain.streakBonusXp > 0)
              Text(
                '+{xp} XP bonus streak'
                    .localized(context)
                    .replaceAll('{xp}', '${gain.streakBonusXp}'),
                key: const Key('streak-bonus'),
                style: TextStyle(
                  fontWeight: FontWeight.w800,
                  color: scheme.onTertiaryContainer,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
