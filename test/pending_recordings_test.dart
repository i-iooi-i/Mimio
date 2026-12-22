import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:path/path.dart' as p;
import 'package:speakr_app/api/models.dart';
import 'package:speakr_app/api/providers.dart';
import 'package:speakr_app/api/speakr_api.dart';
import 'package:speakr_app/features/library/library_controller.dart';
import 'package:speakr_app/features/live/live_controller.dart';
import 'package:speakr_app/features/live/recording_upload_queue.dart';
import 'package:speakr_app/features/live/pending_recordings.dart';
import 'package:speakr_app/features/live/widgets/pending_uploads.dart';
import 'package:speakr_app/services/audio/live_audio_recorder.dart';
import 'package:speakr_app/services/credentials_store.dart';
import 'package:speakr_app/services/connection_settings.dart';
import 'package:speakr_app/widgets/server_connection_settings.dart';
import 'connection_settings_test.dart' show MemoryCredentials;

class _Recorder implements LiveAudioRecorder {
  int stops = 0;
  bool stopFails = false;
  bool active = false;
  late String destination;
  @override
  bool get supportsSystemAudio => false;
  @override
  bool get supportsProcessLoopback => false;
  @override
  bool get supportsVideo => false;
  @override
  Future<bool> requestMicPermission() async => true;
  @override
  Stream<double> get audioLevel => const Stream.empty();
  @override
  Future<void> start({
    required String path,
    required bool micEnabled,
    required SystemAudioMode systemMode,
    int? processLoopbackPid,
    int? videoHwnd,
  }) async {
    active = true;
    destination = path;
    await File(path).writeAsBytes([1, 2, 3]);
  }

  @override
  Future<bool> isRecording() async => active;
  @override
  Future<String?> stop() async {
    stops++;
    if (stopFails) throw StateError('still active');
    active = false;
    return destination;
  }

  @override
  Future<void> dispose() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Api implements SpeakrApi {
  _Api(this.credentials);
  final MemoryCredentials credentials;
  final attempts = <String>[];
  final transmitting = Completer<void>();
  final keys = <String?>[];
  int? status = 401;
  Completer<void>? gate;
  DateTime? date;
  @override
  Future<Recording> uploadRecording({
    required File file,
    String? language,
    int? minSpeakers,
    int? maxSpeakers,
    List<int> tagIds = const [],
    int? folderId,
    DateTime? fileLastModified,
    DateTime? meetingDate,
    String? idempotencyKey,
    CancelToken? cancelToken,
    int? connectionVersion,
    String? notes,
    void Function(int sent, int total)? onProgress,
    Duration? sendTimeout,
  }) async {
    attempts.add(credentials.saved.token);
    keys.add(idempotencyKey);
    date = meetingDate?.toUtc();
    expect(await file.readAsBytes(), [1, 2, 3]);
    expect(folderId, 7);
    expect(minSpeakers, 3);
    expect(tagIds, [10]);
    onProgress?.call(4, 10);
    if (!transmitting.isCompleted) transmitting.complete();
    if (gate != null) {
      await Future.any([gate!.future, cancelToken!.whenCancel]);
      if (cancelToken.isCancelled) throw cancelToken.cancelError!;
    }
    if (status != null) throw SpeakrApiException(status, 'private details');
    return const Recording(id: 1);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => initializeDateFormatting());
  late Directory root;
  late _Recorder recorder;
  late MemoryCredentials credentials;
  late _Api api;
  ProviderContainer session() {
    final container = ProviderContainer(
      overrides: [
        pendingDirectoryProvider.overrideWith((_) async => root),
        credentialsStoreProvider.overrideWithValue(credentials),
        connectionVerifierProvider.overrideWithValue(
          (_) async => UploadHealth.ready,
        ),
        speakrApiProvider.overrideWithValue(api),
        recordingControllerProvider.overrideWith(
          (ref) => RecordingController(
            ref,
            recorder: recorder,
            backgroundUploads: true,
          ),
        ),
        tagsProvider.overrideWith(
          (_) async => [const Tag(id: 10, name: 'work')],
        ),
      ],
    );
    addTearDown(container.dispose);
    return container;
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('mimio-test-');
    addTearDown(() => root.delete(recursive: true));
    recorder = _Recorder();
    credentials = MemoryCredentials();
    api = _Api(credentials);
  });
  Future<RecordingController> begin(ProviderContainer container) async {
    await container.read(tagsProvider.future);
    final controller = container.read(recordingControllerProvider.notifier);
    await controller.start(
      micEnabled: true,
      systemMode: SystemAudioMode.off,
      videoEnabled: false,
    );
    controller.setFolder(7);
    controller.setSpeakers(3);
    controller.toggleTag('Work');
    return controller;
  }

  test(
    '401 unlocks settings, restart then retry with rotated credentials stops only once',
    () async {
      final initial = session();
      final controller = await begin(initial);
      await controller.stopAndUpload();
      await initial.read(recordingUploadsProvider.notifier).idle;
      final state = initial.read(recordingControllerProvider);
      expect(state.started || state.uploading, isFalse);
      expect(
        initial.read(recordingUploadsProvider).values.single.message,
        isNot(contains('private details')),
      );
      final recovered = session();
      final item = (await recovered.read(
        pendingRecordingsProvider.future,
      )).single;
      final metadata = await File('${item.file.path}.json').readAsString();
      expect(metadata, isNot(contains(credentials.saved.token)));
      expect(metadata, isNot(contains(credentials.saved.baseUrl)));
      final copy = await item.exportTo(root);
      expect(await copy.readAsBytes(), [1, 2, 3]);
      await expectLater(
        item.exportTo(root),
        throwsA(isA<FileSystemException>()),
      );
      await credentials.write(credentials.saved.copyWith(token: 'new-token'));
      api.status = null;
      api.gate = Completer<void>();
      final retry = recovered.read(recordingControllerProvider.notifier);
      final uploading = retry.retryUpload(item);
      await retry.retryUpload(item);
      await retry.cancel();
      expect(recovered.read(recordingControllerProvider).uploading, isFalse);
      expect(
        recovered.read(recordingUploadsProvider).values.single.busy,
        isTrue,
      );
      api.gate!.complete();
      await uploading;
      expect(recorder.stops, 1);
      expect(api.attempts, ['old-token', 'new-token']);
      expect(api.date, item.startedAt.toUtc());
      expect(api.keys, [item.uploadKey, item.uploadKey]);
      expect(await PendingRecording.list(root), isEmpty);
      expect(await copy.exists(), isTrue);
      expect(recovered.read(uploadKickProvider), 1);
    },
  );

  test(
    'network or permission errors preserve media and never redirect to a different server',
    () async {
      final container = session();
      final controller = await begin(container);
      api.status = 503;
      await controller.stopAndUpload();
      final item = (await PendingRecording.list(root)).single;
      await container.read(recordingUploadsProvider.notifier).idle;
      api.status = 403;
      await controller.retryUpload(item);
      await credentials.write(
        credentials.saved.copyWith(baseUrl: 'https://different.example'),
      );
      await controller.retryUpload(item);
      expect(api.attempts.length, 2);
      expect(await item.file.exists(), isTrue);
      expect(container.read(recordingControllerProvider).uploading, isFalse);
      await (await begin(container)).cancel();
      expect(
        (await PendingRecording.list(root)).single.file.path,
        item.file.path,
      );
    },
  );

  test('slow transfer cannot delay or reset a subsequent recording', () async {
    final container = session();
    final queue = container.read(recordingUploadsProvider.notifier);
    api.status = null;
    api.gate = Completer<void>();
    final first = await begin(container);
    await first.stopAndUpload().timeout(const Duration(seconds: 2));
    await api.transmitting.future;
    expect(container.read(recordingUploadsProvider).values.single.percent, 40);
    final second = await begin(container);
    expect(container.read(recordingControllerProvider).started, isTrue);
    final visible = await container.read(pendingRecordingsProvider.future);
    expect(visible, hasLength(1));
    expect(visible.single.file.path, isNot(recorder.destination));
    api.gate!.complete();
    await queue.idle;
    expect(container.read(recordingControllerProvider).started, isTrue);
    expect(container.read(recordingControllerProvider).speakers, 3);
    expect(await File(recorder.destination).exists(), isTrue);
    await second.stopAndUpload();
    await queue.idle;
    expect(api.attempts, hasLength(2));
    expect(api.keys.toSet(), hasLength(2));
    expect(await PendingRecording.list(root), isEmpty);
  });

  test(
    'transfers are serialized and cancelling the first preserves its media',
    () async {
      final container = session();
      final queue = container.read(recordingUploadsProvider.notifier);
      api.status = null;
      api.gate = Completer<void>();
      await (await begin(container)).stopAndUpload();
      await api.transmitting.future;
      final original = recorder.destination;
      await (await begin(container)).stopAndUpload();
      final entries = container.read(recordingUploadsProvider);
      expect(entries.values.map((s) => s.phase), [
        TransferPhase.sending,
        TransferPhase.queued,
      ]);
      expect(api.attempts, hasLength(1));
      queue.cancel(entries.keys.first);
      api.gate!.complete();
      await queue.idle;
      expect(api.attempts, hasLength(2));
      expect((await PendingRecording.list(root)).single.file.path, original);
      expect(container.read(uploadKickProvider), 1);
    },
  );

  test('account change pauses both active and waiting transfers', () async {
    final container = session();
    final queue = container.read(recordingUploadsProvider.notifier);
    api.status = null;
    api.gate = Completer<void>();
    await (await begin(container)).stopAndUpload();
    await api.transmitting.future;
    await (await begin(container)).stopAndUpload();
    credentials.saved = credentials.saved.copyWith(token: 'different');
    credentials.connectionVersion.value++;
    await queue.idle;
    expect(api.attempts, ['old-token']);
    expect(await PendingRecording.list(root), hasLength(2));
    expect(
      container.read(recordingUploadsProvider).values.every((s) => !s.busy),
      isTrue,
    );
    expect(container.read(uploadKickProvider), 0);
  });

  test('failed stop leaves active encoder controllable', () async {
    final container = session();
    final controller = await begin(container);
    recorder.stopFails = true;
    await controller.stopAndUpload();
    expect(container.read(recordingControllerProvider).started, isTrue);
    expect(container.read(recordingControllerProvider).uploading, isFalse);
    expect(api.attempts, isEmpty);
    recorder.stopFails = false;
    await controller.cancel();
  });

  test(
    'ignore foreign, empty and acknowledged files and keep unverified files for export',
    () async {
      final media = PendingRecording.destination(root, true);
      await media.writeAsBytes([1]);
      await File('${media.path}.json').writeAsString('{');
      await File(p.join(root.path, 'other.m4a')).writeAsBytes([2]);
      await PendingRecording.destination(root, false).create();
      expect((await PendingRecording.list(root)).single.server, isNull);
      await File('${media.path}.accepted').create();
      expect(await PendingRecording.list(root), isEmpty);
    },
  );

  test(
    'multipart retry sends the same upload key and original UTC time',
    () async {
      final dio = Dio();
      addTearDown(dio.close);
      final media = PendingRecording.destination(root, false);
      await media.writeAsBytes([1, 2, 3]);
      final item = PendingRecording(media, bytes: 3, startedAt: DateTime.now());
      late Map<String, String> sent;
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            sent = Map.fromEntries((options.data as FormData).fields);
            handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: <String, dynamic>{'id': 1, 'idempotent_replay': true},
              ),
            );
          },
        ),
      );
      final response = await SpeakrApi(dio).uploadRecording(
        file: media,
        idempotencyKey: item.uploadKey,
        meetingDate: item.startedAt,
      );
      expect(response.id, 1);
      expect(sent['idempotency_key'], item.uploadKey);
      expect(sent['meeting_date'], item.startedAt.toUtc().toIso8601String());
    },
  );

  test('changed file on restart is export-only', () async {
    final container = session();
    await (await begin(container)).stopAndUpload();
    await container.read(recordingUploadsProvider.notifier).idle;
    final item = (await PendingRecording.list(root)).single;
    expect(item.server, isNotNull);
    await item.file.writeAsBytes([1, 2]);
    final changed = (await PendingRecording.list(root)).single;
    expect(changed.server, isNull);
    await container
        .read(recordingControllerProvider.notifier)
        .retryUpload(changed);
    expect(api.attempts, hasLength(1));
    expect(await changed.file.exists(), isTrue);
  });

  testWidgets(
    'server settings actually save a replacement token after rejected upload',
    (tester) async {
      final container = session();
      await tester.runAsync(() async {
        await (await begin(container)).stopAndUpload();
        await container.read(recordingUploadsProvider.notifier).idle;
      });
      expect(api.attempts, ['old-token']);
      expect(
        container.read(recordingUploadsProvider).values.single.message,
        isNotNull,
      );
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: ServerConnectionSettings(onSaved: () async {}),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const Key('server-token')),
        'rotated-token',
      );
      await tester.tap(find.text('测试并保存'));
      await tester.pumpAndSettle();
      expect(credentials.saved.token, 'rotated-token');
      expect(credentials.writes, 1);
      expect(recorder.stops, 1);
    },
  );

  testWidgets(
    'narrow recovery panel and cancelled retry never start an upload',
    (tester) async {
      final pending = PendingRecording(
        File('test.m4a'),
        startedAt: DateTime(2026),
        bytes: 1234,
        server: 'server',
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            pendingRecordingsProvider.overrideWith((_) async => [pending]),
          ],
          child: const MaterialApp(
            home: Scaffold(body: SizedBox(width: 320, child: PendingUploads())),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('服务器设置'), findsOneWidget);
      await tester.tap(find.text('重试上传'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
}
