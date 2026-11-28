import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:nihongo_master/core/localization/app_localizations.dart';
import 'package:nihongo_master/features/ai_chat/data/ai_chat_repository.dart';
import 'package:nihongo_master/features/ai_chat/presentation/ai_style_provider.dart';

/// Lets the student pick Sensei's personality.
Future<void> showAiStylePicker(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (_) => const _AiStylePicker(),
  );
}

/// A compact button showing the current style; opens the picker.
class AiStyleButton extends ConsumerWidget {
  const AiStyleButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final style = ref.watch(aiStyleProvider);
    return ActionChip(
      key: const ValueKey('ai-style-button'),
      avatar: const Icon(Icons.theater_comedy_outlined, size: 18),
      label: Text(style.label.localized(context)),
      tooltip: 'Gaya Sensei'.localized(context),
      onPressed: () => showAiStylePicker(context),
    );
  }
}

class _AiStylePicker extends ConsumerWidget {
  const _AiStylePicker();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final current = ref.watch(aiStyleProvider);
    final theme = Theme.of(context);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
              child: Text(
                'Gaya Sensei'.localized(context),
                style: theme.textTheme.titleLarge,
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(
                'Pilih cara Sensei menjawab. Isi pelajarannya tetap sama.'
                    .localized(context),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            for (final style in AiStyle.values)
              ListTile(
                key: ValueKey('ai-style-${style.wire}'),
                leading: Icon(
                  style == current
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked,
                  color: style == current ? theme.colorScheme.primary : null,
                ),
                title: Text(style.label.localized(context)),
                subtitle: Text(style.description.localized(context)),
                trailing: style.locked
                    ? Tooltip(
                        message:
                            'Lifetime, atau tonton iklan untuk memakainya hari ini'
                                .localized(context),
                        child: const Icon(Icons.lock_outline, size: 20),
                      )
                    : null,
                onTap: () {
                  ref.read(aiStyleProvider.notifier).select(style);
                  Navigator.pop(context);
                },
              ),
          ],
        ),
      ),
    );
  }
}
