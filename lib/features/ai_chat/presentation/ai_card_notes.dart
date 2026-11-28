import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:nihongo_master/core/storage/shared_preferences_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

const aiCardNotesPreferenceKey = 'sensei_card_notes';

/// Sensei notes the student saved to flashcards, keyed by
/// `<deckId>.<cardIndex>`. They live on this device only.
final aiCardNotesProvider =
    StateNotifierProvider<AiCardNotesController, Map<String, String>>((ref) {
      SharedPreferences? preferences;
      try {
        preferences = ref.watch(sharedPreferencesProvider);
        // ignore: avoid_catching_errors
      } on StateError {
        // Previews and tests without storage keep notes in memory.
      }
      return AiCardNotesController(preferences);
    });

/// The key of one card's note.
String aiCardNoteKey(String deckId, int index) => '$deckId.$index';

class AiCardNotesController extends StateNotifier<Map<String, String>> {
  AiCardNotesController(this._preferences) : super(_load(_preferences));

  final SharedPreferences? _preferences;

  /// Keeps the list small: a note is a short mnemonic, not a document.
  static const maxNotes = 500;
  static const maxNoteLength = 1200;

  static Map<String, String> _load(SharedPreferences? preferences) {
    final raw = preferences?.getString(aiCardNotesPreferenceKey);
    if (raw == null) return const {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const {};
      return {
        for (final entry in decoded.entries)
          if (entry.key is String && entry.value is String)
            entry.key as String: entry.value as String,
      };
    } on FormatException {
      return const {};
    }
  }

  void save(String key, String note) {
    final text = note.trim();
    if (text.isEmpty) return;
    final next = {...state}..remove(key);
    while (next.length >= maxNotes) {
      next.remove(next.keys.first);
    }
    next[key] = text.length > maxNoteLength
        ? text.substring(0, maxNoteLength)
        : text;
    _set(next);
  }

  void remove(String key) {
    if (!state.containsKey(key)) return;
    _set({...state}..remove(key));
  }

  void _set(Map<String, String> next) {
    state = next;
    _preferences?.setString(aiCardNotesPreferenceKey, jsonEncode(next));
  }
}
