import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

final pendingDirectoryProvider = FutureProvider<Directory>((ref) async {
  final local = Platform.isWindows
      ? Platform.environment['LOCALAPPDATA']
      : null;
  final root = local != null && local.isNotEmpty
      ? Directory(p.join(local, 'Mimio'))
      : await getApplicationSupportDirectory();
  return Directory(
    p.join(root.path, 'pending-recordings'),
  ).create(recursive: true);
});

// A new capture lives beside finalized files and must never appear as a retry.
final activeCapturePathProvider = StateProvider<String?>((ref) => null);

final pendingRecordingsProvider =
    FutureProvider.autoDispose<List<PendingRecording>>((ref) async {
      final active = ref.watch(activeCapturePathProvider);
      final directory = await ref.watch(pendingDirectoryProvider.future);
      return PendingRecording.list(directory, excluding: active);
    });

// A token rotation must not change the destination. Never persist the token
// or the server address alongside a recording.
String serverFingerprint(String url) =>
    sha256.convert(utf8.encode(url)).toString();

class PendingRecording {
  const PendingRecording(
    this.file, {
    required this.startedAt,
    required this.bytes,
    this.server,
    this.speakers,
    this.folderId,
    this.tagIds = const [],
  });

  final File file;
  final DateTime startedAt;
  final int bytes;
  final String? server;
  final int? speakers;
  final int? folderId;
  final List<int> tagIds;

  // Stable across restarts and token rotation if an upload response was lost.
  String get uploadKey => sha256
      .convert(
        utf8.encode(
          'mimio:${p.basename(file.path)}:${startedAt.microsecondsSinceEpoch}:$bytes',
        ),
      )
      .toString();
  File get _metadata => File('${file.path}.json');
  File get _accepted => File('${file.path}.accepted');

  static File destination(Directory directory, bool video) {
    final stamp = DateTime.now().millisecondsSinceEpoch;
    return File(
      p.join(directory.path, 'speakr_$stamp.${video ? "mp4" : "m4a"}'),
    );
  }

  Future<void> remember() async {
    await _metadata.writeAsString(
      jsonEncode({
        'startedAt': startedAt.toUtc().toIso8601String(),
        'server': server,
        'bytes': bytes,
        'speakers': speakers,
        'folderId': folderId,
        'tagIds': tagIds,
      }),
      flush: true,
    );
  }

  // Only invoked after a successful server response. A locked file or
  // interrupted cleanup must not turn into another upload.
  Future<void> acknowledge() async {
    try {
      await _accepted.create();
    } on FileSystemException {
      /* Still try to remove the media. */
    }
    try {
      await file.delete();
      if (await _metadata.exists()) await _metadata.delete();
      if (await _accepted.exists()) await _accepted.delete();
    } on FileSystemException {
      /* Keep the receipt if the media remains. */
    }
  }

  Future<File> exportTo(Directory directory) async {
    final target = File(
      p.join(directory.path, 'Mimio-${p.basename(file.path)}'),
    );
    await target.create(exclusive: true);
    try {
      await file.copy(target.path);
      if (await target.length() != bytes) throw const FileSystemException();
      return target;
    } catch (_) {
      if (await target.exists()) await target.delete();
      rethrow;
    }
  }

  static Future<List<PendingRecording>> list(
    Directory directory, {
    String? excluding,
  }) async {
    final result = <PendingRecording>[];
    final media = RegExp(r'^speakr_(\d{13})\.(m4a|mp4)$');
    await for (final file in directory.list(followLinks: false)) {
      if (file is! File || file.path == excluding) continue;
      final match = media.firstMatch(p.basename(file.path));
      if (match == null) continue;
      final stat = await file.stat();
      if (stat.size <= 0 || await File('${file.path}.accepted').exists()) {
        continue;
      }
      final fallback = PendingRecording(
        file,
        bytes: stat.size,
        startedAt: DateTime.fromMillisecondsSinceEpoch(int.parse(match[1]!)),
      );
      try {
        final data = jsonDecode(await fallback._metadata.readAsString()) as Map;
        if (data['bytes'] != stat.size) {
          result.add(fallback);
          continue;
        }
        result.add(
          PendingRecording(
            file,
            bytes: stat.size,
            startedAt: DateTime.parse(data['startedAt'] as String).toLocal(),
            server: data['server'] as String?,
            speakers: data['speakers'] as int?,
            folderId: data['folderId'] as int?,
            tagIds: List<int>.from(data['tagIds'] as List),
          ),
        );
      } catch (_) {
        // An interrupted recording may be incomplete. Keep it exportable
        // without guessing its upload destination.
        result.add(fallback);
      }
    }
    return result..sort((a, b) => b.startedAt.compareTo(a.startedAt));
  }
}
