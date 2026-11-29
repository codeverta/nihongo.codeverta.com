import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:nihongo_master/core/localization/app_localizations.dart';
import 'package:nihongo_master/core/storage/shared_preferences_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

const homeBannersHiddenKey = 'home_banners_hidden';

/// Whether the student hid the Beranda banner carousel. Kept on the device.
final homeBannersHiddenProvider =
    StateNotifierProvider<HomeBannersHiddenController, bool>((ref) {
      SharedPreferences? preferences;
      try {
        preferences = ref.watch(sharedPreferencesProvider);
        // ignore: avoid_catching_errors
      } on StateError {
        // Previews and tests without storage keep it in memory.
      }
      return HomeBannersHiddenController(preferences);
    });

class HomeBannersHiddenController extends StateNotifier<bool> {
  HomeBannersHiddenController(this._preferences)
    : super(_preferences?.getBool(homeBannersHiddenKey) ?? false);

  final SharedPreferences? _preferences;

  void set({required bool hidden}) {
    if (state == hidden) return;
    state = hidden;
    _preferences?.setBool(homeBannersHiddenKey, hidden);
  }
}

/// The Beranda carousel with a ⋮ menu to hide it. Once hidden it takes no
/// space; a snackbar offers undo and the switch in Pengaturan tampilan
/// brings it back.
class HideableHomeBanners extends ConsumerWidget {
  const HideableHomeBanners({required this.child, super.key});

  /// The carousel.
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hidden = ref.watch(homeBannersHiddenProvider);
    final controller = ref.read(homeBannersHiddenProvider.notifier);
    if (hidden) return const SizedBox.shrink();
    void hide() {
      controller.set(hidden: true);
      ScaffoldMessenger.maybeOf(context)
        ?..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            key: const Key('home-banners-hidden-snackbar'),
            content: Text(
              'Banner disembunyikan. Tampilkan lagi di Pengaturan tampilan.'
                  .localized(context),
            ),
            action: SnackBarAction(
              key: const Key('home-banners-undo'),
              label: 'Urungkan'.localized(context),
              onPressed: () => controller.set(hidden: false),
            ),
          ),
        );
    }

    return Stack(
      children: [
        child,
        Positioned(
          top: 6,
          right: 6,
          child: Material(
            color: Colors.black.withValues(alpha: .28),
            shape: const CircleBorder(),
            clipBehavior: Clip.antiAlias,
            child: PopupMenuButton<String>(
              key: const Key('home-banners-menu'),
              tooltip: 'Opsi banner'.localized(context),
              padding: EdgeInsets.zero,
              iconSize: 20,
              icon: const Icon(Icons.more_vert, color: Colors.white),
              onSelected: (_) => hide(),
              itemBuilder: (context) => [
                PopupMenuItem(
                  key: const Key('home-banners-hide'),
                  value: 'hide',
                  child: Row(
                    children: [
                      const Icon(Icons.visibility_off_outlined, size: 20),
                      const SizedBox(width: 12),
                      Flexible(
                        child: Text('Sembunyikan banner'.localized(context)),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}
