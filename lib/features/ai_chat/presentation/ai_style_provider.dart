import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:nihongo_master/core/storage/shared_preferences_provider.dart';
import 'package:nihongo_master/features/ai_chat/data/ai_chat_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';

const aiStylePreferenceKey = 'sensei_style';

/// The Sensei personality the student picked, kept on the device. Whether a
/// locked style may be used is decided by the server on each message.
final aiStyleProvider = StateNotifierProvider<AiStyleController, AiStyle>((
  ref,
) {
  SharedPreferences? preferences;
  try {
    preferences = ref.watch(sharedPreferencesProvider);
    // ignore: avoid_catching_errors
  } on StateError {
    // Isolated previews and tests without storage keep the default.
  }
  return AiStyleController(preferences);
});

class AiStyleController extends StateNotifier<AiStyle> {
  AiStyleController(this._preferences)
    : super(AiStyle.fromWire(_preferences?.getString(aiStylePreferenceKey)));

  final SharedPreferences? _preferences;

  void select(AiStyle style) {
    if (state == style) return;
    state = style;
    _preferences?.setString(aiStylePreferenceKey, style.wire);
  }
}
