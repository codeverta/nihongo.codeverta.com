import 'package:flutter/material.dart';
import 'package:nihongo_master/core/localization/app_localizations.dart';
import 'package:nihongo_master/features/ai_chat/data/ai_chat_repository.dart';

/// An interactive Sensei quiz: tap an option to see whether it was right and
/// why, with a running score. Answers are kept only while the card is shown.
class AiQuizCard extends StatefulWidget {
  const AiQuizCard({required this.quiz, super.key});

  final AiQuiz quiz;

  @override
  State<AiQuizCard> createState() => _AiQuizCardState();
}

class _AiQuizCardState extends State<AiQuizCard> {
  final _picked = <int, int>{};

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final questions = widget.quiz.questions;
    final correct = [
      for (final entry in _picked.entries)
        if (questions[entry.key].answer == entry.value) entry.key,
    ].length;
    final finished = _picked.length == questions.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, question) in questions.indexed) ...[
          if (i > 0) const SizedBox(height: 14),
          Text(
            '${i + 1}. ${question.question}',
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          for (final (j, option) in question.options.indexed)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: _Option(
                key: ValueKey('ai-quiz-$i-$j'),
                label: '${String.fromCharCode(65 + j)}. $option',
                state: switch (_picked[i]) {
                  null => _OptionState.open,
                  _ when j == question.answer => _OptionState.correct,
                  final picked when picked == j => _OptionState.wrong,
                  _ => _OptionState.closed,
                },
                onTap: _picked.containsKey(i)
                    ? null
                    : () => setState(() => _picked[i] = j),
              ),
            ),
          if (_picked.containsKey(i) && question.explanation.isNotEmpty)
            Text(
              question.explanation,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
        ],
        const SizedBox(height: 12),
        Text(
          finished
              ? '${'Skor:'.localized(context)} $correct/${questions.length}'
              : '${'Terjawab:'.localized(context)} ${_picked.length}/${questions.length}',
          key: const ValueKey('ai-quiz-score'),
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w800,
            color: finished ? scheme.primary : null,
          ),
        ),
      ],
    );
  }
}

enum _OptionState { open, correct, wrong, closed }

class _Option extends StatelessWidget {
  const _Option({
    required this.label,
    required this.state,
    required this.onTap,
    super.key,
  });

  final String label;
  final _OptionState state;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (background, foreground, icon) = switch (state) {
      _OptionState.correct => (
        Colors.green.withValues(alpha: .15),
        scheme.onSurface,
        Icons.check_circle,
      ),
      _OptionState.wrong => (
        scheme.errorContainer,
        scheme.onErrorContainer,
        Icons.cancel,
      ),
      _ => (scheme.surface, scheme.onSurface, null),
    };
    return Material(
      color: background,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: scheme.outlineVariant),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(label, style: TextStyle(color: foreground)),
              ),
              if (icon != null)
                Icon(
                  icon,
                  size: 18,
                  color: state == _OptionState.correct
                      ? Colors.green
                      : scheme.error,
                ),
            ],
          ),
        ),
      ),
    );
  }
}
