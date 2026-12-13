import 'dart:convert';
import 'dart:io';
import 'dart:ui' show PlatformDispatcher;

import 'package:absorb/main.dart' as app;
import 'package:absorb/screens/app_shell.dart';
import 'package:absorb/screens/login_screen.dart';
import 'package:absorb/services/audio_player_service.dart';
import 'package:absorb/widgets/book_detail_sheet.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_epub_viewer/flutter_epub_viewer.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:home_widget/home_widget.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const server = 'http://127.0.0.1:8765';
const epubId = 'f91d5f43-1d0a-4080-86ef-043c089bd001';
const itemId = 'f91d5f43-1d0a-4080-86ef-043c089bd002';
const restore = bool.fromEnvironment('ABSORB_SMOKE_RESTORE');

class _BackupPicker extends FilePicker {
  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = true,
    int compressionQuality = 30,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async {
    final bytes = utf8.encode(
      jsonEncode({
        'version': 3,
        'accounts': [
          {
            'serverUrl': server,
            'username': 'demo',
            'token': 'local-absorb-fixture',
            'userId': 'local-fixture-user',
            'isLegacyToken': true,
          },
        ],
        'settings': {'defaultSpeed': 1.25, 'hideEbookOnly': false},
      }),
    );
    return FilePickerResult([
      PlatformFile(
        name: 'synthetic-absorb-backup.json',
        size: bytes.length,
        bytes: bytes,
      ),
    ]);
  }
}

Future<void> until(
  WidgetTester tester,
  bool Function() ready,
  String stage, {
  Duration timeout = const Duration(seconds: 55),
}) async {
  final watch = Stopwatch()..start();
  while (watch.elapsed < timeout) {
    await tester.pump(const Duration(milliseconds: 200));
    if (ready()) return;
  }
  fail('Timed out at $stage');
}

Future<void> tapText(WidgetTester tester, String label) async {
  final target = find.text(label);
  await until(tester, () => target.evaluate().isNotEmpty, label);
  await tester.ensureVisible(target.first);
  final hitTarget = target.hitTestable();
  await until(
    tester,
    () => hitTarget.evaluate().isNotEmpty,
    '$label can be tapped',
  );
  await tester.tap(hitTarget.first);
  await tester.pump();
}

Future<Map<String, dynamic>> readProgress() async {
  final client = HttpClient();
  try {
    final request = await client.getUrl(
      Uri.parse('$server/api/me/progress/$epubId'),
    );
    final response = await request.close();
    return jsonDecode(await response.transform(utf8.decoder).join())
        as Map<String, dynamic>;
  } finally {
    client.close();
  }
}

Future<EpubLocation> readLocation(
  WidgetTester tester, {
  String? expected,
  String? differentFrom,
}) async {
  final viewerFinder = find.byType(EpubViewer);
  await until(
    tester,
    () => viewerFinder.evaluate().isNotEmpty,
    'native EPUB viewer',
  );
  final controller = tester
      .widget<EpubViewer>(viewerFinder.first)
      .epubController;
  final watch = Stopwatch()..start();
  while (watch.elapsed < const Duration(seconds: 50)) {
    await tester.pump(const Duration(milliseconds: 200));
    try {
      final location = await controller.getCurrentLocation().timeout(
        const Duration(seconds: 2),
      );
      final cfi = location.startCfi;
      if (cfi.startsWith('epubcfi(') &&
          (expected == null || cfi == expected) &&
          cfi != differentFrom) {
        return location;
      }
    } catch (_) {
      // The viewer is mounted before the native WKWebView and epub.js are ready.
    }
  }
  fail('The EPUB viewer did not report a position');
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'Native playback and EPUB resume after ${restore ? 'backup restore' : 'clean sign-in'}',
    (tester) async {
      expect(Platform.isIOS, isTrue);
      // Exercise media after the fixture user has dismissed the stock Siri
      // prompt. SpringBoard alerts are outside Flutter's test hit testing.
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('siri_auth_asked', true);
      final bindingErrorHandler = FlutterError.onError;
      final dispatcherErrorHandler = PlatformDispatcher.instance.onError;
      final signIn = find.byType(LoginScreen);
      try {
        app.main([]);
        await until(
          tester,
          () => signIn.evaluate().isNotEmpty,
          'fresh sign-in form',
        );
      } finally {
        // Production records errors in its own log. Hand error reporting back
        // to the integration binding before running assertions in the app.
        FlutterError.onError = bindingErrorHandler;
        PlatformDispatcher.instance.onError = dispatcherErrorHandler;
      }
      FlutterError.onError = (details) {
        // Flutter emits this debug-only ink layering warning in the book
        // sheet. Keep other framework exceptions visible to the test.
        if (details.exceptionAsString().startsWith(
          'ListTile background color or ink splashes may be invisible.',
        )) {
          return;
        }
        bindingErrorHandler?.call(details);
      };
      try {
        if (restore) {
          final normalPicker = FilePicker.platform;
          FilePicker.platform = _BackupPicker();
          addTearDown(() => FilePicker.platform = normalPicker);
          await tapText(tester, 'Import');
          await tapText(tester, 'Restore');
        } else {
          await tapText(tester, 'https://');
          await tapText(tester, 'http://');
          final fields = find.descendant(
            of: signIn,
            matching: find.byType(EditableText),
          );
          await until(
            tester,
            () => fields.evaluate().length >= 3,
            'login fields',
          );
          for (final (index, value) in [
            '127.0.0.1:8765',
            'demo',
            'fixture-password',
          ].indexed) {
            await tester.ensureVisible(fields.at(index));
            await tester.enterText(fields.at(index), value);
            await tester.pump();
          }
          FocusManager.instance.primaryFocus?.unfocus();
          await tester.pump(const Duration(milliseconds: 250));
          await tapText(tester, 'Sign In');
        }
        final shell = find.byType(AppShell);
        await until(
          tester,
          () => shell.evaluate().isNotEmpty,
          'successful sign-in',
        );
        debugPrint(
          '[NativeSmoke] Signed into synthetic Audiobookshelf, restored=$restore',
        );
        await tapText(tester, 'Get Started');
        await tapText(
          tester,
          'Got it',
        ); // The beta-build logging notice follows Welcome.
        await tester.pump(const Duration(milliseconds: 400));
        // Simulate changing from a book with cover art and a podcast episode
        // to the audiobook with no supplied cover in the fixture.
        await HomeWidget.saveWidgetData<String>(
          'widget_cover_path',
          '/tmp/stale.jpg',
        );
        await HomeWidget.saveWidgetData<String>(
          'np_episode_id',
          'fixture-episode',
        );
        expect(
          await HomeWidget.getWidgetData<String>('widget_cover_path'),
          '/tmp/stale.jpg',
        );
        expect(
          await HomeWidget.getWidgetData<String>('np_episode_id'),
          'fixture-episode',
        );
        // Enter via the same detail sheet used by the library tiles. This bypasses
        // the native UIKit tab bar, which is outside Flutter's test hit-testing.
        showBookDetailSheet(tester.element(shell), itemId);
        await tapText(tester, 'Absorb');
        debugPrint('[NativeSmoke] Tapped Absorb in the native book detail');

        final player = AudioPlayerService();
        await until(
          tester,
          () => player.currentItemId == itemId && player.isPlaying,
          'native audio starts',
        );
        final start = player.position;
        await until(
          tester,
          () =>
              player.isPlaying &&
              player.position >= start + const Duration(seconds: 3),
          'native playback advances by three seconds',
        );
        debugPrint(
          '[NativeSmoke] Native playback advanced from $start to ${player.position}',
        );
        final advanced = player.position;
        await tester.pump(const Duration(seconds: 10));
        expect(player.isPlaying, isTrue);
        expect(player.position, greaterThan(advanced));
        await player.pause();
        debugPrint('[NativeSmoke] Native playback survived ten more seconds');
        expect(
          await HomeWidget.getWidgetData<String>('widget_cover_path'),
          isNull,
        );
        expect(await HomeWidget.getWidgetData<String>('np_episode_id'), isNull);
        debugPrint(
          '[NativeSmoke] Missing widget cover and episode replaced stale values',
        );

        showBookDetailSheet(tester.element(shell), epubId);
        await tapText(tester, 'Read');
        final first = await readLocation(tester);
        await tester.tapAt(tester.getCenter(find.byType(EpubViewer).first));
        final chapters = find.byTooltip('Chapters').hitTestable();
        await until(
          tester,
          () => chapters.evaluate().isNotEmpty,
          'reader chapters control',
        );
        await tester.tap(chapters.first);
        await tapText(tester, 'Second Lighthouse');
        final saved = (await readLocation(
          tester,
          differentFrom: first.startCfi,
        )).startCfi;
        final sync = Stopwatch()..start();
        while ((await readProgress())['ebookLocation'] != saved &&
            sync.elapsed < const Duration(seconds: 35)) {
          await tester.pump(const Duration(milliseconds: 500));
        }
        expect((await readProgress())['ebookLocation'], saved);
        final viewer = find.byType(EpubViewer);
        Navigator.of(tester.element(viewer.first)).pop();
        await until(tester, () => viewer.evaluate().isEmpty, 'reader closes');
        await tapText(tester, 'Read');
        final resumed = await readLocation(tester, expected: saved);
        expect(resumed.startCfi, saved);
        debugPrint('[NativeSmoke] Native EPUB reopened at $saved');
      } finally {
        FlutterError.onError = bindingErrorHandler;
      }
    },
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
