import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../l10n/strings.dart';
import '../services/connection_settings.dart';
import '../theme/appearance.dart';
import '../theme/colors.dart';
import '../theme/typography.dart';

class UploadHealthIndicator extends ConsumerWidget {
  const UploadHealthIndicator({super.key, this.inSettings = false});
  final bool inSettings;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    LanguageScope.watch(context);
    AppearanceScope.watch(context);
    final probe = ref.watch(uploadHealthProvider);
    final health = probe.value;
    final good = health == UploadHealth.ready;
    final warning = health != null && !good;
    final color = warning ? SpeakrColors.accent : SpeakrColors.muted;
    final label = health == null ? tr('Checking…') : tr(health.label);
    final description =
        warning && !inSettings && health != UploadHealth.expiring
        ? tr('{0} · Local recording available', [label])
        : label;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Tooltip(
            message: inSettings ? description : tr('Server settings'),
            child: TextButton.icon(
              onPressed: inSettings ? null : () => context.push('/settings'),
              style: TextButton.styleFrom(
                foregroundColor: color,
                disabledForegroundColor: color,
                backgroundColor: warning
                    ? SpeakrColors.navSelected
                    : Colors.transparent,
              ),
              icon: Icon(
                good
                    ? Icons.cloud_done_outlined
                    : warning
                    ? Icons.cloud_off_outlined
                    : Icons.cloud_outlined,
                size: 17,
              ),
              label: Text(
                description,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: SpeakrText.sans(size: 13, color: color),
              ),
            ),
          ),
        ),
        if (warning || inSettings)
          IconButton(
            tooltip: tr('Check upload access again'),
            onPressed: probe.isLoading
                ? null
                : () => ref.invalidate(uploadHealthProvider),
            icon: Icon(
              Icons.refresh_rounded,
              size: 18,
              color: SpeakrColors.muted,
            ),
          ),
      ],
    );
  }
}
