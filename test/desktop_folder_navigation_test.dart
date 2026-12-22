import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:speakr_app/api/models.dart';
import 'package:speakr_app/api/providers.dart';
import 'package:speakr_app/desktop/library/library_desktop_screen.dart';
import 'package:speakr_app/desktop/shell/desktop_shell.dart';
import 'package:speakr_app/desktop/shell/desktop_sidebar.dart';
import 'package:speakr_app/features/auto_upload/auto_upload_controller.dart';
import 'package:speakr_app/features/library/library_controller.dart';
import 'package:speakr_app/features/live/pending_recordings.dart';
import 'package:speakr_app/l10n/strings.dart';
import 'package:speakr_app/services/preferences/time_format_preference.dart';
import 'package:speakr_app/services/preferences/time_format_providers.dart';
import 'package:speakr_app/theme/typography.dart';

void main() {
  testWidgets(
    'sidebar destinations replace previous filters and show the counted recordings',
    (tester) async {
      await initializeDateFormatting('zh_CN');
      applyLanguage('zh');
      tester.view.physicalSize = const Size(1250, 990);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final queries = <Map<String, dynamic>>[];
      final dio = Dio();
      addTearDown(dio.close);
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (o, h) {
            final q = o.queryParameters;
            queries.add(Map.of(q));
            final visible =
                q['archived'] == null &&
                q['status'] == null &&
                q['tag_id'] == null &&
                q['q'] == null &&
                q['folder_id'] != 9;
            h.resolve(
              Response(
                requestOptions: o,
                statusCode: 200,
                data: {
                  'recordings': [
                    if (visible)
                      for (var i = 1; i <= 6; i++)
                        {
                          'id': i,
                          'folder_id': 7,
                          'title': 'Sample $i',
                          'created_at': '2026-01-01T10:00:00Z',
                        },
                  ],
                },
              ),
            );
          },
        ),
      );
      final router = GoRouter(
        initialLocation: '/library',
        routes: [
          GoRoute(
            path: '/library',
            builder: (_, _) => const DesktopShell(
              active: DesktopShellRoute.library,
              child: LibraryDesktopScreen(),
            ),
          ),
        ],
      );
      addTearDown(router.dispose);
      final container = ProviderContainer(
        overrides: [
          dioProvider.overrideWithValue(dio),
          foldersProvider.overrideWith(
            (_) async => const [
              Folder(id: 7, name: 'Folder A'),
              Folder(id: 9, name: 'Folder B'),
            ],
          ),
          tagsProvider.overrideWith(
            (_) async => const [Tag(id: 3, name: 'Tag C')],
          ),
          pendingFilesProvider.overrideWith((_) async => []),
          pendingRecordingsProvider.overrideWith((_) async => []),
          timeFormatPreferenceProvider.overrideWith(
            (_) async => TimeFormatPreference.system,
          ),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(
            theme: buildSpeakrTheme(),
            routerConfig: router,
          ),
        ),
      );
      await tester.pumpAndSettle();
      Finder nav(String name) => find.descendant(
        of: find.byType(DesktopSidebar),
        matching: find.text(name),
      );
      Future<void> select(String label) async {
        await tester.tap(nav(label));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }

      void checkFolder() {
        expect(queries.last['folder_id'], 7);
        expect(queries.last.keys, isNot(contains('archived')));
        expect(queries.last.keys, isNot(contains('tag_id')));
        expect(queries.last.keys, isNot(contains('q')));
        expect(queries.last.keys, isNot(contains('status')));
        expect(container.read(libraryFilterProvider).statusKey, 'all');
        expect(find.textContaining('Sample '), findsNWidgets(6));
      }

      await select('已归档');
      expect(queries.last['archived'], 'true');
      expect(nav('6'), findsNWidgets(2));
      await select('Folder A');
      checkFolder();
      await select('Tag C');
      expect(queries.last['tag_id'], 3);
      expect(queries.last.keys, isNot(contains('folder_id')));
      await select('Folder A');
      checkFolder();
      for (final status in ['已标记重点', '转录中']) {
        await select(status);
        await select('Folder A');
        checkFolder();
      }
      await tester.tap(find.byTooltip('搜索 (Ctrl+K)'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'absent');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(queries.last['q'], 'absent');
      await select('Folder A');
      checkFolder();
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty,
      );
      await select('Folder B');
      expect(find.text('此文件夹暂无录音'), findsOneWidget);
      await select('全部录音');
      expect(find.textContaining('Sample '), findsNWidgets(6));
    },
  );
}
