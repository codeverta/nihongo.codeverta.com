import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:nihongo_master/core/localization/app_localizations.dart';
import 'package:nihongo_master/features/ai_chat/data/ai_chat_repository.dart';
import 'package:nihongo_master/features/ai_chat/presentation/ai_quiz_card.dart';
import 'package:nihongo_master/features/ai_chat/presentation/ai_style_provider.dart';

/// Today's personal challenge. The server makes it once per WIB day, so
/// loading it again later in the day is free.
final senseiDailyProvider = FutureProvider.autoDispose<AiQuiz>((ref) {
  final style = ref.read(aiStyleProvider);
  return ref.watch(aiChatRepositoryProvider).daily(style: style);
});

/// "Sensei hari ini" on Beranda: three quick questions picked for the
/// student. Opening it loads the challenge; nothing is fetched before.
class SenseiDailyCard extends ConsumerWidget {
  const SenseiDailyCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Card(
        key: const ValueKey('sensei-daily-card'),
        margin: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => showModalBottomSheet<void>(
            context: context,
            isScrollControlled: true,
            useSafeArea: true,
            showDragHandle: true,
            builder: (_) => const FractionallySizedBox(
              heightFactor: 0.85,
              child: _DailySheet(),
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              children: [
                CircleAvatar(
                  backgroundColor: scheme.secondaryContainer,
                  child: Icon(
                    Icons.auto_awesome,
                    color: scheme.onSecondaryContainer,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Sensei hari ini'.localized(context),
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(fontWeight: FontWeight.w700),
                      ),
                      Text(
                        '3 soal kilat yang dipilih untukmu.'.localized(context),
                        style: TextStyle(color: scheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                ),
                const Icon(Icons.chevron_right),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _DailySheet extends ConsumerWidget {
  const _DailySheet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final daily = ref.watch(senseiDailyProvider);
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
      children: [
        Text(
          'Sensei hari ini'.localized(context),
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: 12),
        daily.when(
          loading: () => Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              children: [
                const CircularProgressIndicator(),
                const SizedBox(height: 12),
                Text('Sensei sedang menyiapkan soal…'.localized(context)),
              ],
            ),
          ),
          error: (error, _) => Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                error.toString().localized(context),
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
              TextButton(
                onPressed: () => ref.invalidate(senseiDailyProvider),
                child: Text('Coba lagi'.localized(context)),
              ),
            ],
          ),
          data: (quiz) => quiz.questions.isEmpty
              ? Text('Tantangan hari ini belum tersedia.'.localized(context))
              : AiQuizCard(quiz: quiz),
        ),
      ],
    );
  }
}
