import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nihongo_master/core/localization/app_localizations.dart';
import 'package:nihongo_master/features/auth/presentation/controllers/auth_controller.dart';
import 'package:nihongo_master/features/profile/presentation/widgets/edit_display_name_sheet.dart';

Future<void> _pump(WidgetTester tester, AuthenticatedUser user) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        authControllerProvider.overrideWith(
          (_) => AuthController.test(AuthenticationState.authenticated(user)),
        ),
      ],
      child: MaterialApp(
        locale: const Locale('id'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: const Scaffold(body: EditDisplayNameSheet()),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  test('cooldown survives the cached profile', () {
    final at = DateTime.utc(2026, 12, 5, 10);
    final user = AuthenticatedUser.fromJson({
      'id': 'u',
      'displayName': 'Rina',
      'email': 'rina@example.com',
      'nameChangeAvailableAt': at.toIso8601String(),
    });
    final restored = AuthenticatedUser.fromJson(user.toJson());
    expect(restored.nameChangeAvailableAt, at);
    expect(restored.canChangeNameAt(DateTime.utc(2026, 12, 1)), isFalse);
    expect(restored.canChangeNameAt(at), isTrue);
  });

  testWidgets('a short name is refused before calling the server', (
    tester,
  ) async {
    await _pump(
      tester,
      const AuthenticatedUser(
        id: 'u',
        displayName: 'Rina',
        email: 'rina@example.com',
      ),
    );
    await tester.enterText(find.byKey(const Key('display-name-field')), 'R');
    await tester.tap(find.byKey(const Key('display-name-save')));
    await tester.pumpAndSettle();
    expect(find.text('Nama harus 2–30 karakter.'), findsOneWidget);
  });

  testWidgets('during the 7-day cooldown the field is locked', (tester) async {
    await _pump(
      tester,
      AuthenticatedUser(
        id: 'u',
        displayName: 'Rina',
        email: 'rina@example.com',
        nameChangeAvailableAt: DateTime.now().add(const Duration(days: 3)),
      ),
    );
    final field = tester.widget<TextField>(
      find.byKey(const Key('display-name-field')),
    );
    expect(field.enabled, isFalse);
    expect(find.textContaining('Nama bisa diubah lagi pada'), findsOneWidget);
    final save = tester.widget<FilledButton>(
      find.byKey(const Key('display-name-save')),
    );
    expect(save.onPressed, isNull);
  });

  testWidgets('shared demo and reviewer accounts cannot rename', (
    tester,
  ) async {
    await _pump(
      tester,
      const AuthenticatedUser(
        id: 'demo',
        displayName: 'Demo',
        email: 'demo@example.com',
        canPurchase: false,
      ),
    );
    expect(find.text('Nama akun ini tidak bisa diubah.'), findsOneWidget);
  });
}
