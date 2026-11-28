import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:nihongo_master/core/ads/interstitial_ads.dart';
import 'package:nihongo_master/core/localization/app_localizations.dart';
import 'package:nihongo_master/core/unlock/unlock_sheet.dart';
import 'package:nihongo_master/features/ai_chat/data/ai_chat_repository.dart';
import 'package:nihongo_master/features/ai_chat/presentation/ai_chat_sheet.dart';
import 'package:nihongo_master/features/ai_chat/presentation/ai_markdown.dart';
import 'package:nihongo_master/features/ai_chat/presentation/ai_style_provider.dart';

final aiRoleplayCatalogProvider = FutureProvider.autoDispose<AiRoleplayCatalog>(
  (ref) => ref.watch(aiChatRepositoryProvider).roleplayScenarios(),
);

/// A new session ID: the WIB day it starts (the server counts sessions per
/// WIB day) plus a random suffix.
String newRoleplaySessionId([DateTime? now]) {
  final wib = (now ?? DateTime.now()).toUtc().add(const Duration(hours: 7));
  String two(int v) => v.toString().padLeft(2, '0');
  final day = '${wib.year}${two(wib.month)}${two(wib.day)}';
  const chars = 'abcdefghijklmnopqrstuvwxyz0123456789';
  final random = math.Random.secure();
  final suffix = List.generate(6, (_) => chars[random.nextInt(chars.length)]);
  return '$day${suffix.join()}';
}

/// Lists the SSW work roleplays.
class RoleplayListScreen extends ConsumerWidget {
  const RoleplayListScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final catalog = ref.watch(aiRoleplayCatalogProvider);
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: Text('Roleplay SSW'.localized(context))),
      body: catalog.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(error.toString().localized(context)),
                TextButton(
                  onPressed: () => ref.invalidate(aiRoleplayCatalogProvider),
                  child: Text('Coba lagi'.localized(context)),
                ),
              ],
            ),
          ),
        ),
        data: (data) => ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
          children: [
            Text(
              '${'Latih percakapan kerja dalam bahasa Jepang. Sensei memerankan atasan, rekan, atau tamu. Balasan per sesi:'.localized(context)} ${data.maxTurns}. ${'Setelah itu, minta nilai dan koreksi.'.localized(context)}',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '${'Sesi tersisa hari ini:'.localized(context)} ${data.sessionsLeft}',
              key: const ValueKey('roleplay-sessions-left'),
              style: theme.textTheme.labelLarge,
            ),
            const SizedBox(height: 8),
            for (final scenario in data.scenarios)
              Card(
                child: ListTile(
                  key: ValueKey('roleplay-${scenario.id}'),
                  title: Text(scenario.title.localized(context)),
                  subtitle: Text(
                    '${scenario.role.localized(context)}\n${scenario.situation.localized(context)}',
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                  ),
                  isThreeLine: true,
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () async {
                    await Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => RoleplayChatScreen(
                          scenario: scenario,
                          sessionId: newRoleplaySessionId(),
                          maxTurns: data.maxTurns,
                        ),
                      ),
                    );
                    ref.invalidate(aiRoleplayCatalogProvider);
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Opens a roleplay from the Sensei history, looking up its scenario.
Future<void> openRoleplayFromHistory(
  BuildContext context,
  WidgetRef ref,
  String lessonId,
) async {
  final dot = lessonId.indexOf('.');
  if (dot <= 0) return;
  final scenarioId = lessonId.substring(0, dot);
  final sessionId = lessonId.substring(dot + 1);
  final catalog = await ref.read(aiRoleplayCatalogProvider.future);
  final scenario = catalog.scenarios
      .where((s) => s.id == scenarioId)
      .firstOrNull;
  if (scenario == null || !context.mounted) return;
  await Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => RoleplayChatScreen(
        scenario: scenario,
        sessionId: sessionId,
        maxTurns: catalog.maxTurns,
      ),
    ),
  );
}

typedef _Line = ({AiRole role, String text});

class RoleplayChatScreen extends ConsumerStatefulWidget {
  const RoleplayChatScreen({
    required this.scenario,
    required this.sessionId,
    required this.maxTurns,
    super.key,
  });

  final AiRoleplayScenario scenario;
  final String sessionId;
  final int maxTurns;

  @override
  ConsumerState<RoleplayChatScreen> createState() => _RoleplayChatScreenState();
}

class _RoleplayChatScreenState extends ConsumerState<RoleplayChatScreen> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  final _lines = <_Line>[];
  String? _streaming;
  AiRoleplayFeedback? _feedback;
  String? _error;
  bool _sending = false;
  String _pendingText = '';
  bool _pendingFeedback = false;
  double _keyboardInset = 0;
  StreamSubscription<AiStreamEvent>? _subscription;

  AiChatRepository get _repository => ref.read(aiChatRepositoryProvider);

  int get _turns => _lines.where((l) => l.role == AiRole.user).length;

  @override
  void initState() {
    super.initState();
    unawaited(_loadHistory());
  }

  @override
  void dispose() {
    unawaited(_subscription?.cancel());
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _loadHistory() async {
    try {
      final messages = await _repository.history(
        AiLessonType.roleplay,
        '${widget.scenario.id}.${widget.sessionId}',
      );
      if (!mounted) return;
      setState(() {
        for (final m in messages) {
          final feedback = m.role == AiRole.assistant
              ? AiRoleplayFeedback.tryParse(m.content)
              : null;
          if (feedback != null) {
            _feedback = feedback;
          } else if (m.content.isNotEmpty) {
            _lines.add((role: m.role, text: m.content));
          }
        }
      });
    } on Object {
      // A new session has no history.
    }
  }

  void _scrollToEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
      }
    });
  }

  Future<void> _send({bool feedback = false, String? text}) async {
    final message = text ?? _input.text.trim();
    if (_sending || (!feedback && message.isEmpty)) return;
    _pendingText = message;
    _pendingFeedback = feedback;
    if (!feedback) _input.clear();
    // Free users: a full-screen ad after every few AI answers, before the
    // next request so it never covers a reply being read.
    setState(() => _sending = true);
    await ref.read(interstitialControllerProvider).showBeforeAiRequest();
    if (!mounted) return;
    setState(() {
      _sending = true;
      _error = null;
      if (!feedback) _lines.add((role: AiRole.user, text: message));
      _streaming = feedback ? null : '';
    });
    _scrollToEnd();
    final buffer = StringBuffer();
    final done = Completer<void>();
    unawaited(_subscription?.cancel());
    _subscription = _repository
        .roleplay(
          scenarioId: widget.scenario.id,
          sessionId: widget.sessionId,
          message: feedback ? '' : message,
          feedback: feedback,
          style: ref.read(aiStyleProvider),
        )
        .listen(
          (event) {
            if (!mounted) return;
            switch (event) {
              case AiDelta(:final text):
                buffer.write(text);
                setState(() => _streaming = buffer.toString());
                _scrollToEnd();
              case AiFeedbackEvent(:final feedback):
                setState(() => _feedback = feedback);
              case AiDone(:final cached):
                if (!cached) {
                  ref.read(interstitialControllerProvider).recordAiAnswer();
                }
                setState(() {
                  if (buffer.isNotEmpty) {
                    _lines.add((
                      role: AiRole.assistant,
                      text: buffer.toString(),
                    ));
                  }
                  _streaming = null;
                  _sending = false;
                });
                _scrollToEnd();
              case AiQuizEvent():
                break;
            }
          },
          onError: (Object error) {
            if (!mounted) return;
            setState(() {
              if (!feedback && _lines.isNotEmpty) _lines.removeLast();
              _streaming = null;
              _sending = false;
            });
            unawaited(_handleError(error));
            if (!done.isCompleted) done.complete();
          },
          onDone: () {
            if (!done.isCompleted) done.complete();
          },
          cancelOnError: true,
        );
    await done.future;
  }

  Future<void> _handleError(Object error) async {
    final exception = error is AiChatException
        ? error
        : const AiChatException(
            AiChatException.network,
            'Butuh koneksi internet',
          );
    if (exception.code == AiChatException.roleplayLocked) {
      final target = exception.unlock;
      if (target == null) {
        setState(() => _error = exception.message);
        return;
      }
      final opened = await showUnlockSheet(
        context,
        target,
        title: exception.message.localized(context),
      );
      if (opened && mounted) {
        await _send(feedback: _pendingFeedback, text: _pendingText);
      }
      return;
    }
    if (!_pendingFeedback) _input.text = _pendingText;
    setState(() => _error = exception.message);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final finished = _turns >= widget.maxTurns;
    final canSend = !_sending && !finished && _feedback == null;
    // Keep the latest line in view when the keyboard opens or closes.
    final inset = MediaQuery.viewInsetsOf(context).bottom;
    if (inset != _keyboardInset) {
      _keyboardInset = inset;
      _scrollToEnd();
    }
    return Scaffold(
      resizeToAvoidBottomInset: true,
      appBar: AppBar(
        title: Text(widget.scenario.title.localized(context)),
        actions: [
          if (_turns > 0 && _feedback == null)
            TextButton(
              key: const ValueKey('roleplay-finish'),
              onPressed: _sending ? null : () => _send(feedback: true),
              child: Text('Selesai & nilai'.localized(context)),
            ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: SelectionArea(
              child: ListView(
                controller: _scroll,
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                children: [
                  _ScenarioHeader(scenario: widget.scenario),
                  const SizedBox(height: 12),
                  _RoleplayBubble(
                    user: false,
                    text:
                        '${widget.scenario.opening}\n(${widget.scenario.openingMeaning.localized(context)})',
                  ),
                  for (final line in _lines)
                    _RoleplayBubble(
                      user: line.role == AiRole.user,
                      text: line.text,
                    ),
                  if (_streaming != null)
                    _RoleplayBubble(
                      user: false,
                      text: _streaming!.isEmpty ? '…' : _streaming!,
                    ),
                  if (_sending && _streaming == null)
                    const Padding(
                      padding: EdgeInsets.all(16),
                      child: Center(child: CircularProgressIndicator()),
                    ),
                  if (_feedback != null)
                    RoleplayFeedbackCard(feedback: _feedback!),
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Text(
                        _error!.localized(context),
                        textAlign: TextAlign.center,
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (_feedback != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              child: FilledButton.icon(
                key: const ValueKey('roleplay-again'),
                onPressed: () => Navigator.of(context).pushReplacement(
                  MaterialPageRoute<void>(
                    builder: (_) => RoleplayChatScreen(
                      scenario: widget.scenario,
                      sessionId: newRoleplaySessionId(),
                      maxTurns: widget.maxTurns,
                    ),
                  ),
                ),
                icon: const Icon(Icons.replay),
                label: Text('Coba lagi dari awal'.localized(context)),
              ),
            )
          else
            Padding(
              // The Scaffold already resizes above the keyboard; adding the
              // inset here again pushed the input to the top of the screen.
              padding: const EdgeInsets.fromLTRB(12, 4, 8, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    finished
                        ? 'Balasan sudah habis. Ketuk "Selesai & nilai".'
                              .localized(context)
                        : '${'Balasan tersisa:'.localized(context)} ${widget.maxTurns - _turns}',
                    key: const ValueKey('roleplay-turns-left'),
                    style: theme.textTheme.bodySmall,
                  ),
                  const SizedBox(height: 4),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Expanded(
                        child: TextField(
                          key: const ValueKey('roleplay-input'),
                          controller: _input,
                          enabled: canSend,
                          minLines: 1,
                          maxLines: 4,
                          inputFormatters: [
                            LengthLimitingTextInputFormatter(
                              aiMaxMessageLength,
                            ),
                          ],
                          decoration: InputDecoration(
                            hintText: 'Jawab dalam bahasa Jepang…'.localized(
                              context,
                            ),
                            border: const OutlineInputBorder(
                              borderRadius: BorderRadius.all(
                                Radius.circular(24),
                              ),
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
                        key: const ValueKey('roleplay-send'),
                        tooltip: 'Kirim'.localized(context),
                        onPressed: canSend ? _send : null,
                        icon: const Icon(Icons.send),
                      ),
                    ],
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _ScenarioHeader extends StatelessWidget {
  const _ScenarioHeader({required this.scenario});

  final AiRoleplayScenario scenario;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: scheme.secondaryContainer,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${'Sensei berperan sebagai:'.localized(context)} ${scenario.role.localized(context)}',
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
          if (scenario.studentRole.isNotEmpty)
            Text(
              '${'Kamu berperan sebagai:'.localized(context)} ${scenario.studentRole.localized(context)}',
              key: const ValueKey('roleplay-student-role'),
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
          const SizedBox(height: 4),
          Text(scenario.situation.localized(context)),
          const SizedBox(height: 4),
          Text(
            '${'Tujuanmu:'.localized(context)} ${scenario.goal.localized(context)}',
          ),
        ],
      ),
    );
  }
}

class _RoleplayBubble extends StatelessWidget {
  const _RoleplayBubble({required this.user, required this.text});

  final bool user;
  final String text;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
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
        child: user
            ? Text(text, style: TextStyle(color: scheme.onPrimaryContainer))
            : AiMarkdown(text),
      ),
    );
  }
}

/// The scored card at the end of a roleplay.
class RoleplayFeedbackCard extends StatelessWidget {
  const RoleplayFeedbackCard({required this.feedback, super.key});

  final AiRoleplayFeedback feedback;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      key: const ValueKey('roleplay-feedback'),
      margin: const EdgeInsets.only(top: 12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  '${feedback.score}',
                  style: theme.textTheme.displaySmall?.copyWith(
                    fontWeight: FontWeight.w800,
                    color: scheme.primary,
                  ),
                ),
                Text(' / 100', style: theme.textTheme.titleMedium),
              ],
            ),
            const SizedBox(height: 6),
            Text(feedback.summary),
            if (feedback.corrections.isNotEmpty) ...[
              const SizedBox(height: 14),
              Text(
                'Koreksi'.localized(context),
                style: theme.textTheme.titleSmall,
              ),
              for (final c in feedback.corrections)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '✗ ${c.said}',
                        style: TextStyle(color: scheme.error),
                      ),
                      Text(
                        '✓ ${c.better}',
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                      if (c.why.isNotEmpty)
                        Text(c.why, style: theme.textTheme.bodySmall),
                    ],
                  ),
                ),
            ],
            if (feedback.phrases.isNotEmpty) ...[
              const SizedBox(height: 14),
              Text(
                'Frasa yang berguna'.localized(context),
                style: theme.textTheme.titleSmall,
              ),
              for (final p in feedback.phrases)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text('${p.japanese} — ${p.reading} — ${p.meaning}'),
                ),
            ],
          ],
        ),
      ),
    );
  }
}
