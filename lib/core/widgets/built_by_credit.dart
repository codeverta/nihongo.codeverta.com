import 'package:flutter/material.dart';
import 'package:nihongo_master/core/localization/app_localizations.dart';
import 'package:url_launcher/url_launcher.dart';

const _contactEmail = 'contact@codeverta.com';
const _instagramHandle = 'nihongomaster.app';

/// Kredit pembuat aplikasi di bagian bawah halaman profil: Codeverta,
/// PT Zenit Technology Solution, email kontak, dan Instagram.
class BuiltByCredit extends StatelessWidget {
  const BuiltByCredit({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;

    return Padding(
      key: const Key('built-by-credit'),
      padding: const EdgeInsets.only(top: 20, bottom: 8),
      child: Column(
        children: [
          Text.rich(
            const TextSpan(
              text: 'Built by ',
              children: [
                TextSpan(
                  text: 'Codeverta',
                  style: TextStyle(fontWeight: FontWeight.w800),
                ),
              ],
            ),
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(color: muted),
          ),
          const SizedBox(height: 2),
          Text(
            'PT ZENIT TECHNOLOGY SOLUTION',
            textAlign: TextAlign.center,
            style: theme.textTheme.labelSmall?.copyWith(
              color: muted,
              letterSpacing: 1,
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            alignment: WrapAlignment.center,
            children: [
              TextButton.icon(
                key: const Key('credit-email'),
                onPressed: () => _open(
                  context,
                  Uri(scheme: 'mailto', path: _contactEmail),
                ),
                icon: const Icon(Icons.mail_outline_rounded, size: 18),
                label: const Text(_contactEmail),
              ),
              TextButton.icon(
                key: const Key('credit-instagram'),
                onPressed: () => _open(
                  context,
                  Uri.https('www.instagram.com', '/$_instagramHandle/'),
                ),
                icon: const Icon(Icons.camera_alt_outlined, size: 18),
                label: const Text('@$_instagramHandle'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _open(BuildContext context, Uri uri) async {
    try {
      if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
    } catch (_) {
      // Tidak ada aplikasi email atau browser yang bisa membuka tautan.
    }
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Tautan tidak dapat dibuka. Coba lagi.'.localized(context),
          ),
        ),
      );
    }
  }
}
