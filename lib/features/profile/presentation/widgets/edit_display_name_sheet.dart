import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:nihongo_master/core/localization/app_localizations.dart';
import 'package:nihongo_master/core/localization/region_formatters.dart';
import 'package:nihongo_master/features/auth/presentation/controllers/auth_controller.dart';

/// Opens the sheet that changes the name shown on the profile and the
/// leaderboard. Returns true when a new name was saved.
Future<bool> showEditDisplayNameSheet(BuildContext context) async {
  final saved = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => const EditDisplayNameSheet(),
  );
  if (saved ?? false) {
    if (context.mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text('Nama tampilan disimpan.'.localized(context))),
        );
    }
    return true;
  }
  return false;
}

class EditDisplayNameSheet extends ConsumerStatefulWidget {
  const EditDisplayNameSheet({super.key});

  @override
  ConsumerState<EditDisplayNameSheet> createState() =>
      _EditDisplayNameSheetState();
}

class _EditDisplayNameSheetState extends ConsumerState<EditDisplayNameSheet> {
  late final TextEditingController _controller;
  var _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(
      text: ref.read(authControllerProvider).user?.displayName ?? '',
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _controller.text.trim();
    if (name.length < 2) {
      setState(() => _error = 'Nama harus 2–30 karakter.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(authControllerProvider.notifier).updateDisplayName(name);
      if (mounted) Navigator.of(context).pop(true);
    } on AuthException catch (error) {
      if (mounted) setState(() => _error = error.message);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(authControllerProvider).user;
    final theme = Theme.of(context);
    final now = DateTime.now();
    final canChange = user?.canChangeNameAt(now) ?? false;
    final availableAt = user?.nameChangeAvailableAt;
    final String? lockedReason;
    if (user != null && !user.canPurchase) {
      lockedReason = 'Nama akun ini tidak bisa diubah.'.localized(context);
    } else if (!canChange && availableAt != null) {
      lockedReason = 'Nama bisa diubah lagi pada {date}.'
          .localized(context)
          .replaceAll(
            '{date}',
            regionalDate(availableAt, localeName: appRegionLocaleName(context)),
          );
    } else {
      lockedReason = null;
    }

    return Padding(
      padding: EdgeInsets.fromLTRB(
        20,
        0,
        20,
        20 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Ubah nama tampilan'.localized(context),
            style: theme.textTheme.titleLarge?.copyWith(
              fontWeight: FontWeight.w900,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Nama ini tampil di profil dan leaderboard. Hindari nama lengkap, email, atau nomor HP. Nama bisa diubah sekali setiap 7 hari.'
                .localized(context),
            style: theme.textTheme.bodyMedium,
          ),
          const SizedBox(height: 16),
          TextField(
            key: const Key('display-name-field'),
            controller: _controller,
            enabled: lockedReason == null && !_saving,
            autofocus: lockedReason == null,
            maxLength: 30,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _save(),
            decoration: InputDecoration(
              labelText: 'Nama tampilan'.localized(context),
              errorText: _error?.localized(context),
              helperText: lockedReason,
              helperMaxLines: 2,
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          FilledButton(
            key: const Key('display-name-save'),
            onPressed: lockedReason == null && !_saving ? _save : null,
            child: _saving
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Text('Simpan'.localized(context)),
          ),
        ],
      ),
    );
  }
}
