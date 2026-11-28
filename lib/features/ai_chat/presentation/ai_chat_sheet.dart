import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:nihongo_master/core/localization/app_localizations.dart';
import 'package:nihongo_master/core/offline/network_status.dart';
import 'package:nihongo_master/core/unlock/unlock_sheet.dart';
import 'package:nihongo_master/features/ai_chat/data/ai_chat_repository.dart';
import 'package:nihongo_master/features/ai_chat/presentation/ai_card_notes.dart';
import 'package:nihongo_master/features/ai_chat/presentation/ai_chat_controller.dart';
import 'package:nihongo_master/features/ai_chat/presentation/ai_markdown.dart';
import 'package:nihongo_master/features/ai_chat/presentation/ai_quiz_card.dart';
import 'package:nihongo_master/features/ai_chat/presentation/ai_style_picker.dart';

/// Maximum characters per message; the server enforces the same limit.
const aiMaxMessageLength = 500;

/// Maximum characters of a selected phrase; the server enforces the same.
const aiMaxPhraseLength = 120;

/// App-bar action that opens the tutor for the current lesson.
class AskAiButton extends StatelessWidget {
  const AskAiButton({
    required this.lessonType,
    required this.lessonId,
    super.key,
  });

  final AiLessonType lessonType;
  final String lessonId;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      key: const ValueKey('ask-ai-button'),
      tooltip: 'Tanya AI'.localized(context),
      icon: const Icon(Icons.auto_awesome_outlined),
      onPressed: lessonId.isEmpty
          ? null
          : () => showAiChatSheet(context, (
              type: lessonType,
              lessonId: lessonId,
            )),
    );
  }
}

/// On an exam result: asks Sensei why the student's answer was right or
/// wrong. Free accounts get a few per exam, then a rewarded ad opens more.
class AskSenseiExamButton extends StatelessWidget {
  const AskSenseiExamButton({
    required this.attemptId,
    required this.questionId,
    super.key,
  });

  final String attemptId;
  final String questionId;

  @override
  Widget build(BuildContext context) {
    if (attemptId.isEmpty || questionId.isEmpty) return const SizedBox.shrink();
    return Align(
      alignment: Alignment.centerLeft,
      child: OutlinedButton.icon(
        key: ValueKey('ask-sensei-$questionId'),
        icon: const Icon(Icons.auto_awesome_outlined, size: 18),
        label: Text('Kenapa jawabanku? Tanya Sensei'.localized(context)),
        onPressed: () => showAiChatSheet(context, (
          type: AiLessonType.exam,
          lessonId: '$attemptId.$questionId',
        ), autoChip: AiChip.why),
      ),
    );
  }
}

/// Opens a Sensei conversation. [autoChip] is sent right away when the
/// conversation is still empty (an exam explanation asks by itself); a
/// phrase chip is always sent, with [autoText] as the selected phrase.
Future<void> showAiChatSheet(
  BuildContext context,
  AiChatKey key, {
  AiChip? autoChip,
  String autoText = '',
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (context) => FractionallySizedBox(
      heightFactor: 0.92,
      child: AiChatSheet(chatKey: key, autoChip: autoChip, autoText: autoText),
    ),
  );
}

class AiChatSheet extends ConsumerStatefulWidget {
  const AiChatSheet({
    required this.chatKey,
    this.autoChip,
    this.autoText = '',
    super.key,
  });

  final AiChatKey chatKey;
  final AiChip? autoChip;
  final String autoText;

  @override
  ConsumerState<AiChatSheet> createState() => _AiChatSheetState();
}

class _AiChatSheetState extends ConsumerState<AiChatSheet> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  bool _correctionMode = false;

  @override
  void initState() {
    super.initState();
    final chip = widget.autoChip;
    if (chip != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          unawaited(_controller.askIfEmpty(chip, text: widget.autoText));
        }
      });
    }
  }

  @override
  void dispose() {
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  AiChatController get _controller =>
      ref.read(aiChatControllerProvider(widget.chatKey).notifier);

  void _scrollToEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
      }
    });
  }

  Future<void> _sendText() async {
    final text = _input.text.trim();
    if (text.isEmpty) return;
    final chip = _correctionMode ? AiChip.correct : null;
    _input.clear();
    setState(() => _correctionMode = false);
    await _controller.send(chip: chip, text: text);
  }

  Future<void> _tapChip(AiChip chip) async {
    if (chip.needsText) {
      setState(() => _correctionMode = true);
      return;
    }
    await _controller.send(chip: chip);
  }

  Future<void> _presentNotice(AiNotice notice) async {
    switch (notice) {
      case AiNotice.adOffer:
        final accepted = await showModalBottomSheet<bool>(
          context: context,
          showDragHandle: true,
          builder: (context) => const _AdOfferSheet(),
        );
        if (!mounted) return;
        if (accepted ?? false) {
          await _controller.watchAdAndSend();
        } else {
          _controller.declineAd();
        }
      case AiNotice.dailyLimit:
        _controller
          ..dismissNotice()
          ..logPaywallView();
        final upgrade = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text('Kuota Tanya AI hari ini habis'.localized(context)),
            content: Text(
              'Coba lagi besok, atau buka Lifetime Access untuk lebih banyak pertanyaan setiap hari.'
                  .localized(context),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text('Nanti'.localized(context)),
              ),
              FilledButton(
                key: const ValueKey('ai-upsell-lifetime'),
                onPressed: () => Navigator.pop(context, true),
                child: Text('Lihat Lifetime'.localized(context)),
              ),
            ],
          ),
        );
        if (upgrade ?? false) {
          if (!mounted) return;
          unawaited(context.push('/premium'));
        }
      case AiNotice.lifetimeAdOffer:
        final messages = ref
            .read(aiChatControllerProvider(widget.chatKey))
            .messagesPerAd;
        final accepted = await showModalBottomSheet<bool>(
          context: context,
          showDragHandle: true,
          builder: (context) => _AdOfferSheet(lifetimeMessages: messages),
        );
        if (!mounted) return;
        if (accepted ?? false) {
          await _controller.watchAdAndSend(lifetime: true);
        } else {
          _controller.declineAd();
        }
      case AiNotice.unlockOffer:
        final state = ref.read(aiChatControllerProvider(widget.chatKey));
        _controller.dismissNotice();
        final target = state.unlock;
        if (target == null) {
          // No ad can open it here (iOS, ads off): Lifetime only.
          final upgrade = await showDialog<bool>(
            context: context,
            builder: (context) => AlertDialog(
              content: Text(state.unlockMessage.localized(context)),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: Text('Nanti'.localized(context)),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: Text('Lihat Lifetime'.localized(context)),
                ),
              ],
            ),
          );
          if ((upgrade ?? false) && mounted) {
            unawaited(context.push('/premium'));
          }
          return;
        }
        final opened = await showUnlockSheet(
          context,
          target,
          title: state.unlockMessage.localized(context),
        );
        if (opened && mounted) await _controller.retry();
      case AiNotice.premiumLimit:
        _controller.dismissNotice();
        await showDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text('Batas harian tercapai'.localized(context)),
            content: Text(
              'Batas harian tercapai, coba lagi besok.'.localized(context),
            ),
            actions: [
              FilledButton(
                onPressed: () => Navigator.pop(context),
                child: Text('OK'.localized(context)),
              ),
            ],
          ),
        );
    }
  }

  void _saveNote(String note) {
    ref.read(aiCardNotesProvider.notifier).save(widget.chatKey.lessonId, note);
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(
          'Disimpan ke kartu. Muncul saat jawaban dibuka.'.localized(context),
        ),
      ),
    );
  }

  Future<void> _confirmClear() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Hapus percakapan?'.localized(context)),
        content: Text(
          'Percakapan ini akan hilang dari aplikasi.'.localized(context),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text('Batal'.localized(context)),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text('Hapus'.localized(context)),
          ),
        ],
      ),
    );
    if (confirmed ?? false) {
      try {
        await _controller.clearConversation();
      } on Object {
        if (mounted) {
          ScaffoldMessenger.maybeOf(context)?.showSnackBar(
            SnackBar(
              content: Text('Gagal menghapus percakapan.'.localized(context)),
            ),
          );
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final provider = aiChatControllerProvider(widget.chatKey);
    final state = ref.watch(provider);
    final offline = ref.watch(offlineProvider);
    ref.listen(provider, (previous, next) {
      if (next.messages.length != previous?.messages.length ||
          next.streaming != previous?.streaming) {
        _scrollToEnd();
      }
      final notice = next.notice;
      if (notice != null && notice != previous?.notice) {
        unawaited(_presentNotice(notice));
      }
    });
    final theme = Theme.of(context);
    final canSend = !offline && !state.sending;

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 8, 8),
          child: Row(
            children: [
              Icon(Icons.auto_awesome, color: theme.colorScheme.primary),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Tanya Sensei'.localized(context),
                  style: theme.textTheme.titleLarge,
                ),
              ),
              const AiStyleButton(),
              PopupMenuButton<String>(
                tooltip: 'Opsi'.localized(context),
                enabled: state.messages.isNotEmpty && !state.sending,
                onSelected: (_) => _confirmClear(),
                itemBuilder: (context) => [
                  PopupMenuItem(
                    value: 'clear',
                    child: Text('Hapus percakapan'.localized(context)),
                  ),
                ],
              ),
            ],
          ),
        ),
        if (offline)
          MaterialBanner(
            key: const ValueKey('ai-offline'),
            content: Text('Butuh koneksi internet'.localized(context)),
            leading: const Icon(Icons.wifi_off),
            actions: const [SizedBox.shrink()],
          ),
        Expanded(
          child: _Messages(
            state: state,
            scroll: _scroll,
            onRetry: _controller.retry,
            onSaveNote: widget.chatKey.type == AiLessonType.anki
                ? _saveNote
                : null,
            emptyText: switch (widget.chatKey.type) {
              AiLessonType.general =>
                'Tanya apa saja tentang bahasa Jepang: arti kata, beda pola grammar, atau minta kalimatmu dikoreksi.',
              AiLessonType.exam =>
                'Sensei menjelaskan jawabanmu di soal ini. Kamu juga bisa bertanya lebih lanjut.',
              AiLessonType.news =>
                'Blok kalimat di artikel lalu pilih "Tanya Sensei", atau tanya apa saja tentang artikel ini.',
              AiLessonType.dictionary =>
                'Tanya nuansa kata ini, beda dengan kata yang mirip, atau minta contoh kalimat.',
              AiLessonType.anki =>
                'Minta mnemonik atau contoh kalimat untuk kartu ini.',
              _ =>
                'Tanya apa saja tentang pelajaran ini, atau pilih aksi cepat di bawah.',
            },
          ),
        ),
        _ChipRow(
          chips: widget.chatKey.type.chips,
          enabled: canSend,
          onTap: _tapChip,
        ),
        _Composer(
          controller: _input,
          enabled: canSend,
          sending: state.sending,
          correctionMode: _correctionMode,
          onCancelCorrection: () => setState(() => _correctionMode = false),
          onSend: _sendText,
        ),
      ],
    );
  }
}

class _Messages extends StatelessWidget {
  const _Messages({
    required this.state,
    required this.scroll,
    required this.onRetry,
    required this.emptyText,
    this.onSaveNote,
  });

  final AiChatState state;
  final ScrollController scroll;
  final VoidCallback onRetry;
  final String emptyText;

  /// Set in flashcard conversations: saves an answer as the card's note.
  final ValueChanged<String>? onSaveNote;

  @override
  Widget build(BuildContext context) {
    if (state.loadingHistory && state.messages.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    final streaming = state.streaming;
    final items = <Widget>[
      for (final message in state.messages)
        _Bubble(message: message, onSaveNote: onSaveNote),
      if (streaming != null)
        _Bubble(
          message: AiChatMessage(role: AiRole.assistant, content: streaming),
          typing: streaming.isEmpty,
        ),
      if (state.error != null)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            children: [
              Text(
                state.error!.localized(context),
                textAlign: TextAlign.center,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
              if (state.retryable)
                TextButton(
                  onPressed: onRetry,
                  child: Text('Coba lagi'.localized(context)),
                ),
            ],
          ),
        ),
    ];
    if (items.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Text(
            emptyText.localized(context),
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyLarge,
          ),
        ),
      );
    }
    return SelectionArea(
      child: ListView(
        controller: scroll,
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
        children: items,
      ),
    );
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({required this.message, this.typing = false, this.onSaveNote});

  final AiChatMessage message;
  final bool typing;
  final ValueChanged<String>? onSaveNote;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final user = message.role == AiRole.user;
    final chip = message.chip;
    final Widget content;
    if (typing) {
      content = const SizedBox(
        width: 28,
        height: 16,
        child: LinearProgressIndicator(),
      );
    } else if (user) {
      final label = chip?.label.localized(context);
      final text = message.content;
      content = Text(
        label == null ? text : (text.isEmpty ? label : '$label:\n$text'),
        style: TextStyle(color: scheme.onPrimaryContainer),
      );
    } else if (message.quiz case final quiz?) {
      content = AiQuizCard(quiz: quiz);
    } else if (onSaveNote != null && message.content.isNotEmpty) {
      content = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AiMarkdown(message.content),
          const SizedBox(height: 6),
          TextButton.icon(
            key: const ValueKey('ai-save-note'),
            onPressed: () => onSaveNote!(message.content),
            icon: const Icon(Icons.bookmark_add_outlined, size: 18),
            label: Text('Simpan ke kartu'.localized(context)),
          ),
        ],
      );
    } else {
      content = AiMarkdown(message.content);
    }
    return Align(
      alignment: user ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.sizeOf(context).width * 0.85,
        ),
        margin: const EdgeInsets.symmetric(vertical: 4),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          color: user ? scheme.primaryContainer : scheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(16),
        ),
        child: content,
      ),
    );
  }
}

class _ChipRow extends StatelessWidget {
  const _ChipRow({
    required this.chips,
    required this.enabled,
    required this.onTap,
  });

  final List<AiChip> chips;
  final bool enabled;
  final ValueChanged<AiChip> onTap;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 48,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        itemCount: chips.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (context, index) {
          final chip = chips[index];
          return ActionChip(
            key: ValueKey('ai-chip-${chip.wire}'),
            label: Text(chip.label.localized(context)),
            onPressed: enabled ? () => onTap(chip) : null,
          );
        },
      ),
    );
  }
}

class _Composer extends StatelessWidget {
  const _Composer({
    required this.controller,
    required this.enabled,
    required this.sending,
    required this.correctionMode,
    required this.onCancelCorrection,
    required this.onSend,
  });

  final TextEditingController controller;
  final bool enabled;
  final bool sending;
  final bool correctionMode;
  final VoidCallback onCancelCorrection;
  final VoidCallback onSend;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(
        12,
        4,
        8,
        12 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (correctionMode)
            Padding(
              padding: const EdgeInsets.only(left: 4, bottom: 4),
              child: InputChip(
                label: Text(AiChip.correct.label.localized(context)),
                onDeleted: onCancelCorrection,
              ),
            ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: TextField(
                  key: const ValueKey('ai-input'),
                  controller: controller,
                  enabled: enabled,
                  minLines: 1,
                  maxLines: 4,
                  textInputAction: TextInputAction.newline,
                  inputFormatters: [
                    LengthLimitingTextInputFormatter(aiMaxMessageLength),
                  ],
                  decoration: InputDecoration(
                    hintText:
                        (correctionMode
                                ? 'Tulis kalimat Jepang yang mau dikoreksi'
                                : 'Tulis pertanyaanmu…')
                            .localized(context),
                    border: const OutlineInputBorder(
                      borderRadius: BorderRadius.all(Radius.circular(24)),
                    ),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 10,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 4),
              IconButton.filled(
                key: const ValueKey('ai-send'),
                tooltip: 'Kirim'.localized(context),
                onPressed: enabled ? onSend : null,
                icon: sending
                    ? const SizedBox.square(
                        dimension: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.send),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _AdOfferSheet extends StatelessWidget {
  const _AdOfferSheet({this.lifetimeMessages = 0});

  /// For a Lifetime account: the messages one ad adds. Zero for free plans.
  final int lifetimeMessages;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Icon(
              Icons.ondemand_video,
              size: 40,
              color: theme.colorScheme.primary,
            ),
            const SizedBox(height: 12),
            Text(
              lifetimeMessages > 0
                  ? 'Pesan Tanya AI hari ini sudah terpakai'.localized(context)
                  : 'Kuota gratis hari ini sudah habis'.localized(context),
              style: theme.textTheme.titleMedium,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(
              lifetimeMessages > 0
                  ? '${'Tonton iklan singkat untuk menambah'.localized(context)} $lifetimeMessages ${'pesan. Pertanyaan ini langsung dikirim.'.localized(context)}'
                  : 'Tonton iklan singkat untuk mengirim pertanyaan ini.'
                        .localized(context),
              key: const ValueKey('ai-ad-offer-text'),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 20),
            FilledButton(
              key: const ValueKey('ai-ad-watch'),
              onPressed: () => Navigator.pop(context, true),
              child: Text('Tonton'.localized(context)),
            ),
            TextButton(
              key: const ValueKey('ai-ad-cancel'),
              onPressed: () => Navigator.pop(context, false),
              child: Text('Batal'.localized(context)),
            ),
          ],
        ),
      ),
    );
  }
}
