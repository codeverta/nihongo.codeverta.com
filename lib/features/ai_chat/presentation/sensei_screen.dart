import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:nihongo_master/core/localization/app_localizations.dart';
import 'package:nihongo_master/features/ai_chat/data/ai_chat_repository.dart';
import 'package:nihongo_master/features/ai_chat/presentation/ai_chat_controller.dart';
import 'package:nihongo_master/features/ai_chat/presentation/ai_chat_sheet.dart';
import 'package:nihongo_master/features/ai_chat/presentation/ai_markdown.dart';
import 'package:nihongo_master/features/ai_chat/presentation/ai_style_picker.dart';
import 'package:nihongo_master/features/ai_chat/presentation/roleplay_screens.dart';

final aiQuotaProvider = FutureProvider.autoDispose<AiQuota>(
  (ref) => ref.watch(aiChatRepositoryProvider).quota(),
);

final aiConversationsProvider =
    FutureProvider.autoDispose<List<AiConversationSummary>>(
      (ref) => ref.watch(aiChatRepositoryProvider).conversations(),
    );

/// The Sensei tab: the general chat, today's quota, the style and every
/// conversation the student had anywhere in the app.
class SenseiScreen extends ConsumerStatefulWidget {
  const SenseiScreen({this.active = true, super.key});

  /// Whether the tab is showing; becoming active refreshes the lists.
  final bool active;

  @override
  ConsumerState<SenseiScreen> createState() => _SenseiScreenState();
}

class _SenseiScreenState extends ConsumerState<SenseiScreen> {
  /// Whether the tab was shown once; until then nothing is loaded.
  late bool _opened = widget.active;

  @override
  void didUpdateWidget(covariant SenseiScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) {
      if (_opened) {
        _refresh();
      } else {
        setState(() => _opened = true);
      }
    }
  }

  void _refresh() {
    ref
      ..invalidate(aiQuotaProvider)
      ..invalidate(aiConversationsProvider);
  }

  Future<void> _open(AiChatKey key) async {
    await showAiChatSheet(context, key);
    if (mounted) _refresh();
  }

  @override
  Widget build(BuildContext context) {
    if (!_opened) {
      // Not opened yet: avoid network calls for a tab nobody looked at.
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    final conversations = ref.watch(aiConversationsProvider);
    return RefreshIndicator(
      onRefresh: () async {
        _refresh();
        await ref.read(aiConversationsProvider.future).catchError((_) {
          return const <AiConversationSummary>[];
        });
      },
      child: ListView(
        key: const PageStorageKey('sensei-tab'),
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Sensei',
                  style: theme.textTheme.headlineSmall?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              const AiStyleButton(),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            'Teman belajarmu. Tanya apa saja tentang bahasa Jepang.'.localized(
              context,
            ),
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 16),
          _StartCard(
            onTap: () => _open((
              type: AiLessonType.general,
              lessonId: aiGeneralConversationId,
            )),
          ),
          const SizedBox(height: 8),
          Card(
            key: const ValueKey('sensei-roleplay'),
            margin: EdgeInsets.zero,
            child: ListTile(
              leading: const Icon(Icons.record_voice_over_outlined),
              title: Text('Roleplay SSW'.localized(context)),
              subtitle: Text(
                'Latih percakapan kerja dengan Sensei, lalu dapatkan nilai.'
                    .localized(context),
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () async {
                await Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const RoleplayListScreen(),
                  ),
                );
                if (mounted) _refresh();
              },
            ),
          ),
          const SizedBox(height: 12),
          const _QuotaLine(),
          const SizedBox(height: 24),
          Text(
            'Riwayat'.localized(context),
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          ...conversations.when(
            loading: () => const [
              Padding(
                padding: EdgeInsets.all(24),
                child: Center(child: CircularProgressIndicator()),
              ),
            ],
            error: (error, _) => [
              Text(
                error.toString().localized(context),
                style: TextStyle(color: theme.colorScheme.error),
              ),
              TextButton(
                onPressed: _refresh,
                child: Text('Coba lagi'.localized(context)),
              ),
            ],
            data: (items) => items.isEmpty
                ? [
                    Text(
                      'Belum ada percakapan. Tanya Sensei dari tab ini, dari pelajaran, atau dari hasil ujian.'
                          .localized(context),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ]
                : [
                    for (final item in items)
                      _HistoryTile(
                        item: item,
                        onTap: () => item.type == AiLessonType.roleplay
                            ? openRoleplayFromHistory(
                                context,
                                ref,
                                item.lessonId,
                              ).then((_) => _refresh())
                            : _open((type: item.type, lessonId: item.lessonId)),
                      ),
                  ],
          ),
        ],
      ),
    );
  }
}

class _StartCard extends StatelessWidget {
  const _StartCard({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      key: const ValueKey('sensei-start-chat'),
      color: scheme.primaryContainer,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Row(
            children: [
              CircleAvatar(
                radius: 24,
                backgroundColor: scheme.primary,
                child: Icon(Icons.auto_awesome, color: scheme.onPrimary),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Ngobrol dengan Sensei'.localized(context),
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: scheme.onPrimaryContainer,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Arti kata, beda grammar, atau koreksi kalimatmu.'
                          .localized(context),
                      style: TextStyle(color: scheme.onPrimaryContainer),
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right, color: scheme.onPrimaryContainer),
            ],
          ),
        ),
      ),
    );
  }
}

class _QuotaLine extends ConsumerWidget {
  const _QuotaLine();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final quota = ref.watch(aiQuotaProvider).valueOrNull;
    if (quota == null) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final String text;
    if (!quota.enabled) {
      text = 'Sensei sedang tidak tersedia.';
    } else if (quota.left > 0) {
      text =
          '${'Sisa pesan hari ini:'.localized(context)} ${quota.left}. ${'Jawaban yang sudah tersimpan (ringkasan, pembahasan) tidak mengurangi kuota.'.localized(context)}';
    } else {
      text = quota.premium
          ? '${'Pesan hari ini sudah terpakai. Saat bertanya, tonton iklan singkat untuk'.localized(context)} +${quota.messagesPerAd} ${'pesan.'.localized(context)}'
          : 'Kuota gratis hari ini habis. Saat bertanya, tonton iklan singkat untuk mengirim pesan.';
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(
          Icons.bolt_outlined,
          size: 18,
          color: theme.colorScheme.onSurfaceVariant,
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            text.localized(context),
            key: const ValueKey('sensei-quota'),
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
  }
}

class _HistoryTile extends StatelessWidget {
  const _HistoryTile({required this.item, required this.onTap});

  final AiConversationSummary item;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final (icon, label) = switch (item.type) {
      AiLessonType.general => (Icons.forum_outlined, 'Chat Sensei'),
      AiLessonType.exam => (Icons.quiz_outlined, 'Pembahasan ujian'),
      AiLessonType.grammar => (Icons.account_tree_outlined, 'Tata bahasa'),
      AiLessonType.vocabulary => (Icons.translate, 'Kosakata'),
      AiLessonType.kanji => (Icons.brush_outlined, 'Kanji'),
      AiLessonType.reading => (Icons.menu_book_outlined, 'Membaca'),
      AiLessonType.news => (Icons.newspaper_outlined, 'Berita'),
      AiLessonType.dictionary => (Icons.search, 'Kamus'),
      AiLessonType.anki => (Icons.style_outlined, 'Flashcard'),
      AiLessonType.roleplay => (
        Icons.record_voice_over_outlined,
        'Roleplay SSW',
      ),
    };
    final detail = switch (item.type) {
      AiLessonType.general ||
      AiLessonType.exam ||
      AiLessonType.news ||
      AiLessonType.roleplay => '',
      _ => ' · ${item.lessonId}',
    };
    final preview = cleanAiPreview(item.preview);
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: CircleAvatar(child: Icon(icon, size: 20)),
      title: Text('${label.localized(context)}$detail'),
      subtitle: Text(
        preview.isEmpty ? 'Kuis latihan'.localized(context) : preview,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      onTap: onTap,
    );
  }
}
