import 'dart:async';
import 'dart:collection';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';

import '../../api/providers.dart';
import '../../api/speakr_api.dart';
import '../../services/credentials_store.dart';
import '../library/library_controller.dart';
import 'pending_recordings.dart';

/// App-scoped. Only newly finalized recordings and explicitly confirmed retries
/// enter this queue. Discovering files on disk never starts a transfer.
final recordingUploadsProvider =
    StateNotifierProvider<RecordingUploadQueue, Map<String, TransferStatus>>(
      (ref) => RecordingUploadQueue(ref),
    );

enum TransferPhase { queued, sending, stopped }

class TransferStatus {
  const TransferStatus(this.phase, {this.percent, this.message});
  final TransferPhase phase;
  final int? percent;
  final String? message;
  bool get busy => phase != TransferPhase.stopped;
}

class _Job {
  _Job(this.item, this.version);
  final PendingRecording item;
  final int version;
  final token = CancelToken();
  final result = Completer<String?>();
}

/// Serialize disk/network work, independent of the recorder and its navigation.
class RecordingUploadQueue extends StateNotifier<Map<String, TransferStatus>> {
  RecordingUploadQueue(this._ref)
    : _store = _ref.read(credentialsStoreProvider),
      super(const {}) {
    _store.connectionVersion.addListener(_connectionChanged);
  }

  final Ref _ref;
  final CredentialsStore _store;
  final _waiting = Queue<_Job>();
  _Job? _active;
  Completer<void>? _draining;
  Future<void> get idle => _draining?.future ?? Future.value();

  static const _changed =
      'Connection changed. Confirm the account before retrying.';
  static const _cancelled = 'Transfer cancelled. The local file was kept.';

  Future<String?> enqueue(PendingRecording item, {int? version}) {
    final key = item.uploadKey;
    if (state[key]?.busy == true) return Future.value('Already queued');
    final job = _Job(item, version ?? _store.connectionVersion.value);
    _waiting.add(job);
    state = {...state, key: const TransferStatus(TransferPhase.queued)};
    if (_draining == null) {
      _draining = Completer<void>();
      unawaited(_drain());
    }
    return job.result.future;
  }

  void cancel(String key) {
    final active = _active;
    if (active != null && active.item.uploadKey == key) {
      active.token.cancel(_cancelled);
      return;
    }
    for (final job in _waiting.toList()) {
      if (job.item.uploadKey == key) {
        _waiting.remove(job);
        _finish(job, _cancelled);
        return;
      }
    }
  }

  void _connectionChanged() {
    _active?.token.cancel(_changed);
    while (_waiting.isNotEmpty) {
      _finish(_waiting.removeFirst(), _changed);
    }
  }

  void _finish(_Job job, String? message) {
    final next = {...state}..remove(job.item.uploadKey);
    if (message != null) {
      next[job.item.uploadKey] = TransferStatus(
        TransferPhase.stopped,
        message: message,
      );
    }
    state = next;
    job.result.complete(message);
  }

  Future<void> _drain() async {
    try {
      while (mounted && _waiting.isNotEmpty) {
        final job = _active = _waiting.removeFirst();
        state = {
          ...state,
          job.item.uploadKey: const TransferStatus(TransferPhase.sending),
        };
        final message = await _send(job);
        if (!mounted) return;
        _active = null;
        _finish(job, message);
      }
    } finally {
      _draining?.complete();
      _draining = null;
    }
  }

  Future<String?> _send(_Job job) async {
    final item = job.item;
    final token = job.token;
    try {
      final creds = await _store.read();
      if (creds == null || item.server != serverFingerprint(creds.baseUrl)) {
        return 'Reconnect to the original server to retry.';
      }
      final stat = await item.file.stat();
      if (stat.size <= 0 || stat.size != item.bytes) {
        return 'Local file missing or changed. Check local recordings.';
      }
      if (job.version != _store.connectionVersion.value) return _changed;
      if (token.isCancelled) throw token.cancelError!;
      await _ref
          .read(speakrApiProvider)
          .uploadRecording(
            idempotencyKey: item.uploadKey,
            meetingDate: item.startedAt,
            file: item.file,
            minSpeakers: item.speakers,
            maxSpeakers: item.speakers,
            tagIds: item.tagIds,
            folderId: item.folderId,
            fileLastModified: stat.modified,
            sendTimeout: item.file.path.endsWith('.mp4')
                ? const Duration(hours: 2)
                : null,
            connectionVersion: job.version,
            cancelToken: token,
            onProgress: (sent, total) {
              if (!mounted ||
                  _active != job ||
                  token.isCancelled ||
                  total <= 0) {
                return;
              }
              final percent = (sent * 100 ~/ total).clamp(0, 100);
              if (state[item.uploadKey]?.percent == percent) return;
              state = {
                ...state,
                item.uploadKey: TransferStatus(
                  TransferPhase.sending,
                  percent: percent,
                ),
              };
            },
          );
      if (token.isCancelled) throw token.cancelError!;
    } catch (e) {
      if (token.isCancelled) {
        return token.cancelError?.error == _changed ? _changed : _cancelled;
      }
      final code = e is SpeakrApiException ? e.statusCode : null;
      return switch (code) {
        401 || 403 =>
          'Upload denied. Check the API token and upload permission in server settings.',
        413 => 'The file exceeds the server upload limit.',
        507 => 'The server has insufficient storage.',
        _ =>
          'Upload unconfirmed. Check the library before retrying to avoid duplicates.',
      };
    }

    // Only an acknowledged upload removes the original. Never navigate or
    // reset recording state from here: another meeting may already be live.
    await item.acknowledge();
    if (mounted) {
      _ref.invalidate(pendingRecordingsProvider);
      _ref.read(uploadKickProvider.notifier).state++;
    }
    return null;
  }

  @override
  void dispose() {
    _store.connectionVersion.removeListener(_connectionChanged);
    _active?.token.cancel();
    _active?.result.complete(_cancelled);
    for (final job in _waiting) {
      job.result.complete(_cancelled);
    }
    super.dispose();
  }
}
