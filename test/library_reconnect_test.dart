import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:speakr_app/api/auth_interceptor.dart';
import 'package:speakr_app/api/providers.dart';
import 'package:speakr_app/api/speakr_api.dart';
import 'package:speakr_app/desktop/library/library_desktop_screen.dart';
import 'package:speakr_app/features/auto_upload/auto_upload_controller.dart';
import 'package:speakr_app/features/library/library_controller.dart';
import 'package:speakr_app/features/library/library_load_error.dart';
import 'package:speakr_app/features/live/live_controller.dart';
import 'package:speakr_app/features/live/recording_state.dart';
import 'package:speakr_app/l10n/strings.dart';
import 'package:speakr_app/services/connection_settings.dart';
import 'package:speakr_app/services/credentials_store.dart';
import 'package:speakr_app/widgets/server_connection_settings.dart';
import 'connection_settings_test.dart' show MemoryCredentials;
import 'live_preparation_test.dart' show TestRecorder;

void main() {
  testWidgets(
    '401 → replace rejected token → reload library with both new headers',
    (tester) async {
      appLanguage.value = 'zh';
      final store = MemoryCredentials();
      final api = Dio();
      final verifier = Dio();
      addTearDown(api.close);
      addTearDown(verifier.close);
      final requests = <String>[];
      api.interceptors.add(AuthInterceptor(store));
      api.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            final token = options.headers['X-API-Token'] as String;
            expect(options.headers['Authorization'], 'Bearer $token');
            expect(options.uri.path, '/api/v1/recordings');
            requests.add(token);
            if (token == 'old-token') {
              handler.reject(
                DioException(
                  requestOptions: options,
                  response: Response(
                    requestOptions: options,
                    statusCode: 401,
                    data: <String, dynamic>{
                      'message': 'sensitive server response',
                    },
                  ),
                ),
              );
            } else {
              handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: <String, dynamic>{'recordings': []},
                ),
              );
            }
          },
        ),
      );
      verifier.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            expect(options.uri.path, '/api/v1/tokens/current');
            expect(options.followRedirects, false);
            final token = options.headers['X-API-Token'];
            handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: {
                  'id': 2,
                  'scopes': [if (token == 'new-token') 'read', 'upload'],
                },
              ),
            );
          },
        ),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            credentialsStoreProvider.overrideWithValue(store),
            dioProvider.overrideWithValue(api),
            libraryVerifierProvider.overrideWithValue(
              (draft) => ConnectionSettings.verify(
                draft,
                client: verifier,
                requireLibraryRead: true,
              ),
            ),
            foldersProvider.overrideWith((_) async => []),
            pendingFilesProvider.overrideWith((_) async => []),
            recordingControllerProvider.overrideWith(
              (_) => TestRecorder(const RecordingState()),
            ),
          ],
          child: const MaterialApp(
            home: Scaffold(body: LibraryDesktopScreen()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('sensitive server response'), findsNothing);
      expect(find.text('HTTP 401'), findsOneWidget);
      await tester.tap(find.text('更新 API 令牌'));
      await tester.pumpAndSettle();
      final field = find.byKey(const Key('server-token'));
      expect(tester.widget<TextField>(field).obscureText, isTrue);
      expect(tester.widget<TextField>(field).controller!.text, isEmpty);
      await tester.tap(find.text('测试并保存'));
      await tester.pumpAndSettle();
      expect(store.writes, 0);
      await tester.enterText(field, 'upload-only');
      await tester.tap(find.text('测试并保存'));
      await tester.pumpAndSettle();
      expect(find.textContaining('缺少读取权限'), findsOneWidget);
      expect(store.writes, 0);
      await tester.enterText(field, 'new-token');
      await tester.tap(find.text('测试并保存'));
      await tester.pumpAndSettle();
      expect(store.writes, 1);
      expect(store.saved.baseUrl, 'https://old.example');
      expect(requests, ['old-token', 'new-token']);
      expect(find.byType(LibraryLoadError), findsNothing);
      expect(find.byType(ServerConnectionSettings), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    '403 is distinct from network failure and a retry stays available',
    (tester) async {
      appLanguage.value = 'zh';
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 560);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      int retries = 0;
      for (final code in [403, 503]) {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: LibraryLoadError(
                error: SpeakrApiException(code, 'private diagnostics'),
                onRetry: () => retries++,
              ),
            ),
          ),
        );
        expect(find.textContaining('private diagnostics'), findsNothing);
        expect(
          find.text('更新 API 令牌'),
          code == 403 ? findsOneWidget : findsNothing,
        );
        await tester.tap(find.text('重试'));
        expect(tester.takeException(), isNull);
      }
      expect(retries, 2);
    },
  );
}
