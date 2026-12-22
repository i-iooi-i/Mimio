import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../api/speakr_api.dart';
import '../../l10n/strings.dart';
import '../../theme/appearance.dart';
import '../../theme/colors.dart';
import '../../theme/typography.dart';
import '../../widgets/server_connection_settings.dart';

/// Present a recovery action without displaying raw server or proxy responses.
class LibraryLoadError extends StatelessWidget {
  const LibraryLoadError({
    super.key,
    required this.error,
    required this.onRetry,
  });

  final Object error;
  final VoidCallback onRetry;

  Future<void> _updateToken(BuildContext context) async {
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialog) => Dialog(
        backgroundColor: SpeakrColors.surface,
        insetPadding: const EdgeInsets.all(16),
        child: SizedBox(
          width: 480,
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  tr('Update API token'),
                  style: SpeakrText.sans(size: 20, weight: FontWeight.w600),
                ),
                const SizedBox(height: 8),
                ServerConnectionSettings(
                  recoverLibrary: true,
                  // Saving invalidates the API provider and all library queries.
                  onSaved: () async {
                    if (dialog.mounted) Navigator.pop(dialog);
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    LanguageScope.watch(context);
    AppearanceScope.watch(context);
    final status = switch (error) {
      SpeakrApiException(:final statusCode) => statusCode,
      _ => null,
    };
    final auth = status == 401 || status == 403;
    final title = switch (status) {
      401 => 'Reconnect to Speakr',
      403 => 'Library access denied',
      _ => 'Could not load recordings',
    };
    final explanation = switch (status) {
      401 =>
        'Speakr rejected the saved credentials. Check the server address or enter a new API token. You can still record locally.',
      403 =>
        'The server denied access. Check that the token has read access to recordings.',
      _ => 'Check the server address and network connection, then retry.',
    };
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 40),
      children: [
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 510),
            child: Container(
              decoration: BoxDecoration(
                color: SpeakrColors.surface,
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: SpeakrColors.line),
              ),
              padding: const EdgeInsets.all(24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      CircleAvatar(
                        radius: 19,
                        backgroundColor: SpeakrColors.navSelected,
                        child: Icon(
                          auth ? Icons.key_rounded : Icons.cloud_off_outlined,
                          color: SpeakrColors.accent,
                          size: 20,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          tr(title),
                          style: SpeakrText.sans(
                            size: 19,
                            weight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (status != null)
                        Text(
                          'HTTP $status',
                          style: SpeakrText.mono(
                            size: 11,
                            color: SpeakrColors.muted,
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Text(
                    tr(explanation),
                    style: SpeakrText.sans(
                      size: 14,
                      color: SpeakrColors.ink2,
                      height: 1.6,
                    ),
                  ),
                  const SizedBox(height: 20),
                  Wrap(
                    spacing: 12,
                    runSpacing: 8,
                    children: [
                      if (auth)
                        FilledButton(
                          onPressed: () => _updateToken(context),
                          child: Text(tr('Update API token')),
                        )
                      else
                        FilledButton(
                          onPressed: () => context.push('/settings'),
                          child: Text(tr('Server settings')),
                        ),
                      OutlinedButton(
                        onPressed: onRetry,
                        child: Text(tr('Retry')),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}
