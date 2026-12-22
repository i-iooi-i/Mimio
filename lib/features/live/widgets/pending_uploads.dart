import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';

import '../../../l10n/strings.dart';
import '../../../theme/appearance.dart';
import '../../../theme/colors.dart';
import '../../../theme/typography.dart';
import '../../../utils/formatters.dart';
import '../live_controller.dart';
import '../pending_recordings.dart';
import '../recording_upload_queue.dart';

class PendingUploads extends ConsumerStatefulWidget {
  const PendingUploads({super.key});

  @override
  ConsumerState<PendingUploads> createState() => _PendingUploadsState();
}

class _PendingUploadsState extends ConsumerState<PendingUploads> {
  bool _saving = false;

  Future<void> _export(PendingRecording item) async {
    setState(() => _saving = true);
    try {
      final folder = await FilePicker.getDirectoryPath();
      if (folder == null) return;
      final saved = await item.exportTo(Directory(folder));
      if (mounted) _notify(tr('Copy saved to {0}', [saved.path]));
    } catch (_) {
      if (mounted) {
        _notify(tr('Could not save a copy. Choose a different folder.'));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _notify(String message) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _retry(PendingRecording item) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: SpeakrColors.surface,
        title: Text(tr('Upload this recording?')),
        content: Text(
          tr(
            'Verify the current account and check the library for duplicates. The local pending file is removed after upload.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(tr('Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(tr('Upload')),
          ),
        ],
      ),
    );
    if (mounted && ok == true) {
      await ref.read(recordingControllerProvider.notifier).retryUpload(item);
    }
  }

  @override
  Widget build(BuildContext context) {
    LanguageScope.watch(context);
    AppearanceScope.watch(context);
    final pending = ref.watch(pendingRecordingsProvider);
    if (pending.hasError) {
      return TextButton(
        onPressed: () => ref.invalidate(pendingDirectoryProvider),
        child: Text(tr('Cannot read local recordings. Retry')),
      );
    }
    final items = pending.value;
    if (items == null || items.isEmpty) return const SizedBox.shrink();
    final transfers = ref.watch(recordingUploadsProvider);
    final active = transfers.values.any((entry) => entry.busy);
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 16, 12, 4),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      decoration: BoxDecoration(
        color: SpeakrColors.surface,
        border: Border.all(color: SpeakrColors.line),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                active ? Icons.cloud_upload_outlined : Icons.cloud_off_outlined,
                size: 20,
                color: SpeakrColors.accent,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  tr(
                    active
                        ? 'Background uploads · {0}'
                        : 'Saved locally · {0} pending',
                    [items.length],
                  ),
                  style: SpeakrText.sans(size: 14, weight: FontWeight.w600),
                ),
              ),
              TextButton(
                onPressed: () => context.push('/settings'),
                child: Text(tr('Server settings')),
              ),
            ],
          ),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 208),
            child: ListView.builder(
              primary: false,
              shrinkWrap: true,
              itemCount: items.length,
              itemBuilder: (_, index) {
                final item = items[index];
                return _row(item, transfers[item.uploadKey]);
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _row(PendingRecording item, TransferStatus? status) {
    final busy = status?.busy == true;
    final queued = status?.phase == TransferPhase.queued;
    final percent = status?.percent;
    final time = DateFormat('yyyy-MM-dd HH:mm:ss', 'en').format(item.startedAt);
    final label = queued
        ? tr('Queued')
        : percent == 100
        ? tr('Awaiting confirmation')
        : percent == null
        ? tr('Uploading')
        : tr('Uploading · {0}%', [percent]);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Divider(height: 1, color: SpeakrColors.line),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                '$time  ·  ${formatBytes(item.bytes)}',
                style: SpeakrText.sans(size: 13, color: SpeakrColors.ink2),
              ),
            ),
            if (busy)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      label,
                      style: SpeakrText.sans(
                        size: 13,
                        color: SpeakrColors.accent,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: tr('Cancel transfer and keep the local file'),
                    onPressed: () => ref
                        .read(recordingUploadsProvider.notifier)
                        .cancel(item.uploadKey),
                    icon: const Icon(Icons.close_rounded, size: 18),
                  ),
                ],
              )
            else
              Wrap(
                spacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (Platform.isWindows)
                    TextButton(
                      onPressed: _saving ? null : () => _export(item),
                      child: Text(tr('Save a copy')),
                    ),
                  if (item.server != null)
                    FilledButton.icon(
                      onPressed: _saving ? null : () => _retry(item),
                      icon: const Icon(Icons.cloud_upload_outlined, size: 17),
                      style: FilledButton.styleFrom(
                        backgroundColor: SpeakrColors.accent,
                        foregroundColor: SpeakrColors.onAccent,
                      ),
                      label: Text(tr('Retry upload')),
                    )
                  else
                    Text(
                      tr('Unverified file'),
                      style: SpeakrText.sans(
                        size: 12,
                        color: SpeakrColors.muted,
                      ),
                    ),
                ],
              ),
          ],
        ),
        if (busy && !queued)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: LinearProgressIndicator(
              value: percent == null ? null : percent / 100,
              color: SpeakrColors.accent,
              backgroundColor: SpeakrColors.navSelected,
              borderRadius: BorderRadius.circular(4),
              minHeight: 4,
            ),
          ),
        if (status?.message != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Text(
              tr(status!.message!),
              style: SpeakrText.sans(size: 12, color: SpeakrColors.ink2),
            ),
          ),
      ],
    );
  }
}
