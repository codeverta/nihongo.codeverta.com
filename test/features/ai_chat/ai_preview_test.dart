import 'package:flutter_test/flutter_test.dart';
import 'package:nihongo_master/features/ai_chat/presentation/ai_markdown.dart';

void main() {
  group('cleanAiPreview', () {
    test('strips Markdown markers into one plain line', () {
      expect(
        cleanAiPreview('## Arti\n- **食べる** berarti `makan`\n\n---\n1. Contoh'),
        'Arti 食べる berarti makan Contoh',
      );
    });

    test('keeps link labels and drops HTML', () {
      expect(
        cleanAiPreview('Lihat [kamus](https://x.test) <b>ini</b>'),
        'Lihat kamus ini',
      );
    });

    test('reads the first question of a whole quiz JSON', () {
      const quiz =
          '{"questions":[{"question":"Arti 水 adalah?","options":["air","api"],'
          '"answer":0,"explanation":"Air."}]}';
      expect(cleanAiPreview(quiz), 'Arti 水 adalah?');
    });

    test('reads the first question of a truncated quiz JSON', () {
      const cut =
          '{"questions":[{"question":"Pilih partikel yang tepat: \\"私は学校'
          '","options":["は","が"],"answer":0,"expl';
      expect(cleanAiPreview(cut), 'Pilih partikel yang tepat: "私は学校');
    });

    test('a quiz cut before any text leaves nothing to show', () {
      expect(cleanAiPreview('{"questions":[{"opt'), '');
    });

    test('drops a code fence around JSON', () {
      expect(
        cleanAiPreview('```json\n{"message":"Halo!"}\n```'),
        'Halo!',
      );
    });
  });
}
