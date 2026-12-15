import 'dart:convert';
import 'dart:io';
import 'dart:ui' show PlatformDispatcher;

import 'package:absorb/main.dart' as app;
import 'package:absorb/providers/library_provider.dart';
import 'package:absorb/screens/app_shell.dart';
import 'package:absorb/screens/login_screen.dart';
import 'package:absorb/services/audio_player_service.dart';
import 'package:absorb/services/narration_script.dart';
import 'package:absorb/services/read_along_script.dart';
import 'package:absorb/widgets/book_detail_sheet.dart';
import 'package:absorb/widgets/folded_book_cover.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_epub_viewer/flutter_epub_viewer.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:home_widget/home_widget.dart';
import 'package:integration_test/integration_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'read_along_metrics.dart';

const server = 'http://127.0.0.1:8765';
const epubId = 'f91d5f43-1d0a-4080-86ef-043c089bd001';
const itemId = 'f91d5f43-1d0a-4080-86ef-043c089bd002';
const narratedId = 'f91d5f43-1d0a-4080-86ef-043c089bd004';
const restore = bool.fromEnvironment('ABSORB_SMOKE_RESTORE');
const testDuo = bool.fromEnvironment('ABSORB_SMOKE_DUO', defaultValue: true);
const coverPreference = 'ereader_show_cover_when_folded';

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

Future<void> collectAudioStallEvidence(
  WidgetTester tester,
  AudioPlayerService player,
) async {
  const channel = MethodChannel('com.absorb.audio_engine');
  const timeout = Duration(seconds: 5);
  try {
    final state = await channel
        .invokeMapMethod<String, Object?>('engineState')
        .timeout(timeout);
    final buffered = await channel
        .invokeMethod<num>('getBufferedPositionS')
        .timeout(timeout);
    debugPrint(
      '[AudioStall] dartMs=${player.position.inMilliseconds} '
      'nativeSeconds=${state?['globalPositionS']} nativeBuffered=$buffered '
      'nativePlaying=${state?['isPlaying']} nativeLoaded=${state?['isLoaded']} '
      'expectedItem=${state?['itemId'] == itemId}',
    );
  } catch (error) {
    debugPrint(
      '[AudioStall] Native snapshot unavailable (${error.runtimeType})',
    );
  }

  final client = HttpClient()..userAgent = 'Absorb-CI-range-audit';
  final uri = Uri.parse('$server/public/session/local-session/track/1');
  Directory? temp;
  var startedLocalCheck = false;
  try {
    final range = await client.getUrl(uri).timeout(timeout);
    range.headers.set(HttpHeaders.rangeHeader, 'bytes=0-1');
    final partial = await range.close().timeout(timeout);
    final length = await partial
        .fold(0, (count, bytes) => count + bytes.length)
        .timeout(timeout);
    debugPrint(
      '[AudioStall] Fixture probe status=${partial.statusCode} bytes=$length '
      'contentRange=${partial.headers.value(HttpHeaders.contentRangeHeader)}',
    );

    final request = await client.getUrl(uri).timeout(timeout);
    final response = await request.close().timeout(timeout);
    if (response.statusCode != HttpStatus.ok || response.contentLength <= 0) {
      debugPrint(
        '[AudioStall] Fixture download failed: status=${response.statusCode}',
      );
      return;
    }
    temp = await Directory.systemTemp.createTemp('absorb-fixture-audio-');
    final file = File('${temp.path}/harbor.m4a');
    await response.pipe(file.openWrite()).timeout(timeout);
    final bytes = await file.length();
    if (bytes != response.contentLength) {
      debugPrint(
        '[AudioStall] Fixture download was incomplete: bytes=$bytes expected=${response.contentLength}',
      );
      return;
    }

    // This is a diagnostic after the streaming assertion failed. It plays the
    // same bytes without AVFoundation's HTTP transport and cannot pass the test.
    startedLocalCheck = true;
    await channel.invokeMethod<void>('pause').timeout(timeout);
    final loaded = await channel
        .invokeMapMethod<String, Object?>('load', {
          'tracks': [
            {'url': file.path, 'isLocal': true},
          ],
          'speed': 1.0,
        })
        .timeout(timeout);
    await channel.invokeMethod<void>('play').timeout(timeout);
    final watch = Stopwatch()..start();
    num? position;
    do {
      await tester.pump(const Duration(milliseconds: 200));
      position = await channel
          .invokeMethod<num>('getPositionS')
          .timeout(timeout);
    } while ((position ?? 0) < 2 && watch.elapsed < timeout);
    debugPrint(
      '[AudioStall] Same-file local playback bytes=$bytes '
      'duration=${loaded?['durationS']} nativeSeconds=$position',
    );
  } catch (error) {
    debugPrint(
      '[AudioStall] Fixture/local check unavailable (${error.runtimeType})',
    );
  } finally {
    client.close(force: true);
    try {
      if (startedLocalCheck)
        await channel.invokeMethod<void>('stop').timeout(timeout);
      await temp?.delete(recursive: true);
    } catch (error) {
      debugPrint(
        '[AudioStall] Temporary audio cleanup unavailable (${error.runtimeType})',
      );
    }
  }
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

Future<void> changeHinge(WidgetTester tester, {required bool folded}) async {
  final client = HttpClient();
  try {
    final change = folded ? 'fold' : 'unfold';
    final request = await client.postUrl(Uri.parse('$server/fixture/hinge/$change'));
    final response = await request.close().timeout(const Duration(seconds: 35));
    expect(response.statusCode, HttpStatus.ok);
    await response.drain<void>();
  } finally {
    client.close();
  }
  await until(tester, () {
    final view = View.of(tester.element(find.byType(EpubViewer).first));
    final size = view.physicalSize / view.devicePixelRatio;
    return folded ? size.width < 550 : size.width > 650;
  }, folded ? 'reader on the cover screen' : 'reader on the inner screen');
  await tester.pump(const Duration(milliseconds: 600));
  final size = View.of(tester.element(find.byType(EpubViewer).first)).physicalSize;
  debugPrint('[NativeSmoke] ${folded ? 'Folded' : 'Unfolded'} reader: $size physical pixels');
}

final visibleCover = find.descendant(
  of: find.byType(FoldedBookCover),
  matching: find.widgetWithText(FilledButton, 'Continue Reading'),
);

Future<void> tapReaderControl(WidgetTester tester, String tooltip) async {
  final button = find.byTooltip(tooltip).hitTestable();
  if (button.evaluate().isEmpty) {
    await tester.tapAt(tester.getCenter(find.byType(EpubViewer).first));
  }
  await until(tester, () => button.evaluate().isNotEmpty, 'reader $tooltip control');
  await tester.tap(button.first);
  await tester.pump();
}

Future<void> assertCoverSetting(WidgetTester tester, {required bool enabled, bool? changeTo}) async {
  await tapReaderControl(tester, 'Reader Settings');
  await tapText(tester, 'Reading');
  final label = find.text('Show cover when folded');
  await until(tester, () => label.evaluate().isNotEmpty, 'iPhone Duo cover setting');
  final tile = find.ancestor(of: label, matching: find.byType(SwitchListTile));
  expect(tester.widget<SwitchListTile>(tile).value, enabled);
  if (changeTo != null) {
    await tapText(tester, 'Show cover when folded');
    expect(tester.widget<SwitchListTile>(tile).value, changeTo);
    final preferences = await SharedPreferences.getInstance();
    await preferences.reload();
    expect(preferences.getBool(coverPreference), changeTo);
  }
  Navigator.of(tester.element(label)).pop();
  await until(tester, () => label.evaluate().isEmpty, 'reader settings closes');
}

Future<void> closeReader(WidgetTester tester) async {
  final viewer = find.byType(EpubViewer);
  Navigator.of(tester.element(viewer.first)).pop();
  await until(tester, () => viewer.evaluate().isEmpty, 'reader closes');
}

Future<void> startSizeCapture(WidgetTester tester) async {
  await tapReaderControl(tester, 'Reader Settings');
  await tapText(tester, 'Reading');
  await tapText(tester, 'Start Read Along size capture');
  await until(tester, () => find.text('Start Read Along size capture').evaluate().isEmpty,
    'capture started and settings closed');
  final viewer = tester.widget<EpubViewer>(find.byType(EpubViewer).first);
  expect(await viewer.epubController.webViewController!.evaluateJavascript(
    source: 'Boolean(window.__absorbSizingCapture)',
  ), isTrue);
}

void expectSafeDiagnosticValue(Object? value) {
  const keys = {
    'capture', 'iOS', 'start', 'copy', 'reader', 'displayPx', 'displayScale',
    'folded', 'baseFontPx', 'sideMarginPx', 'scroll', 'spread', 'sentenceView',
    'readAlong', 'schema', 'screen', 'events', 'kind', 'paint', 'rangesSupported',
    'samples', 'phase', 'ms', 'host', 'section', 'frame', 'tracked', 'nearby',
    'body', 'inkActive', 'layout', 'visual', 'dpr', 'rects', 'ancestors', 'tag',
    'px', 'linePx', 'weight', 'spacingPx', 'italic', 'adjust', 'zoom',
    'transformed', 'inlineSize', 'wrapper', 'entering', 'narrationMark',
  };
  const labels = {
    'Absorb Duo Read Along size', 'auto', 'none', 'always', 'transcript-sentence',
    'transcript-word', 'embedded-narration', 'classic', 'ink', 'ink-requested',
    'underline', 'before', 'inserted', 'next-frame', 'settled', 'cleared',
    'at-copy', 'html', 'body', 'div', 'p', 'span', 'em', 'i', 'b', 'strong',
    'a', 'li', 'td', 'blockquote', 'section', 'article', 'ruby', 'rt', 'h1',
    'h2', 'h3', 'h4', 'h5', 'h6', 'absorb-highlight', 'other',
  };
  if (value is Map) {
    expect(value.keys.every(keys.contains), isTrue, reason: 'Unexpected clipboard fields');
    value.values.forEach(expectSafeDiagnosticValue);
  } else if (value is List) {
    value.forEach(expectSafeDiagnosticValue);
  } else if (value is String) {
    expect(labels.contains(value) || RegExp(r'^\d+\.\d+(?:\.\d+)?$').hasMatch(value),
      isTrue, reason: 'Unexpected clipboard text');
  } else {
    expect(value == null || value is bool || value is num, isTrue);
  }
}

Future<void> verifySizeClipboard(WidgetTester tester, Set<String> expectedPaths) async {
  await tapReaderControl(tester, 'Reader Settings');
  await tapText(tester, 'Reading');
  await tapText(tester, 'Copy Read Along size capture');
  final restart = find.text('Start Read Along size capture');
  await until(tester, () => restart.evaluate().isNotEmpty, 'capture copied');
  final raw = (await Clipboard.getData(Clipboard.kTextPlain))!.text!;
  final report = jsonDecode(raw) as Map<String, dynamic>;
  expectSafeDiagnosticValue(report);
  expect(report['reader']['schema'], 1);
  final events = report['reader']['events'] as List;
  expect(events.map((e) => e['kind']).toSet(), expectedPaths);
  expect(events.length, expectedPaths.length > 1 ? 4 : inInclusiveRange(1, 4));
  const phases = {'before', 'inserted', 'next-frame', 'settled', 'cleared'};
  for (final path in expectedPaths) {
    final complete = events.where((event) => event['kind'] == path &&
      (event['samples'] as List).map((s) => s['phase']).toSet().containsAll(phases));
    expect(complete, isNotEmpty, reason: '$path must include a complete capture');
    for (final sample in complete.first['samples'] as List) {
      expect(sample['tracked']['ancestors'].first['px'], greaterThan(0));
      final rect = sample['tracked']['rects'].first as List;
      expect(rect[2], greaterThan(0));
      expect(rect[3], greaterThan(0));
      expect(sample['section']['layout'], hasLength(2));
    }
  }
  expect(raw.toLowerCase(), isNot(contains(RegExp(
    r'keeper|lighthouse|127\.0\.0\.1|fixture-password|local-absorb-fixture|chapter0\.xhtml|'
    r'f91d5f43|local-fixture-user|demo author|epubcfi',
  ))));
  final viewer = tester.widget<EpubViewer>(find.byType(EpubViewer).first);
  expect(await viewer.epubController.webViewController!.evaluateJavascript(
    source: 'Boolean(window.__absorbSizingCapture)',
  ), isFalse);
  Navigator.of(tester.element(restart)).pop();
  await until(tester, () => restart.evaluate().isEmpty, 'capture settings closed');
  debugPrint('[NativeSmoke] Copied size capture for $expectedPaths with ${events.length} safe records');
}

Future<Map<String, dynamic>> sampleSizing(WidgetTester tester, String key) async {
  final viewer = tester.widget<EpubViewer>(find.byType(EpubViewer).first);
  final webView = viewer.epubController.webViewController!;
  final raw = await webView.evaluateJavascript(source: 'absorbSizing()');
  final data = jsonDecode(raw as String) as Map<String, dynamic>;
  expect(data['tracked'], isNotNull);
  expect(data['untracked'], isNotNull);
  debugPrint('[ReadAlongSize] $key ${jsonEncode(data)}', wrapWidth: 4096);
  return data;
}

Future<void> prepareSizing(WidgetTester tester, EpubController controller) async {
  final webView = controller.webViewController!;
  await webView.evaluateJavascript(source: '$readAlongMetrics\ntrue;');
  final watch = Stopwatch()..start();
  while (watch.elapsed < const Duration(seconds: 25)) {
    await tester.pump(const Duration(milliseconds: 200));
    if (await webView.evaluateJavascript(source: 'Boolean(absorbSizingContent())') == true) return;
  }
  fail('EPUB chapter is unavailable for typography measurement');
}

Future<void> checkPaintOnlyRange(WidgetTester tester) async {
  final viewer = tester.widget<EpubViewer>(find.byType(EpubViewer).first);
  final controller = viewer.epubController;
  await prepareSizing(tester, controller);
  final raw = await controller.webViewController!.evaluateJavascript(source: r'''
    (() => {
      const doc = absorbSizingContent().document;
      const view = doc.defaultView;
      if (!view.CSS?.highlights || typeof view.Highlight !== 'function') return 'unsupported';
      const text = doc.getElementById('p1').firstChild;
      const range = doc.createRange();
      range.setStart(text, 0);
      range.setEnd(text, 6);
      const size = () => [view.getComputedStyle(text.parentElement).fontSize, range.getBoundingClientRect().toJSON()];
      const before = size();
      const css = doc.createElement('style');
      css.textContent = '::highlight(absorb-sizing-probe) { color: coral; }';
      doc.head.appendChild(css);
      const withStylesheet = size();
      view.CSS.highlights.set('absorb-sizing-probe', new view.Highlight(range));
      const active = size();
      const originalText = text === doc.getElementById('p1').firstChild;
      view.CSS.highlights.delete('absorb-sizing-probe');
      css.remove();
      return JSON.stringify({before, withStylesheet, active, after: size(), originalText});
    })()
  ''' );
  if (raw == 'unsupported') {
    debugPrint('[NativeSmoke] Paint-only CSS ranges unavailable in this WKWebView');
    return;
  }
  final sizes = jsonDecode(raw as String) as Map<String, dynamic>;
  expect(sizes['originalText'], isTrue);
  // WKWebView can report a different computed font size during restyling
  // even when the glyph's rect is identical. Keep both observations.
  debugPrint('[PaintOnlyRange] ${jsonEncode(sizes)}', wrapWidth: 4096);
}

Future<void> measureTranscript(WidgetTester tester, String position) async {
  final viewer = tester.widget<EpubViewer>(find.byType(EpubViewer).first);
  final controller = viewer.epubController;
  final webView = controller.webViewController!;
  await prepareSizing(tester, controller);
  await webView.evaluateJavascript(source: '${readAlongBootstrap(0xffba4938)}\ntrue;');
  for (final policy in ['default', 'no-adjust', 'book-rule']) {
    if (policy == 'book-rule') {
      await controller.setFontSize(fontSize: 23);
      await tester.pump(const Duration(milliseconds: 300));
    }
    await webView.evaluateJavascript(source: 'absorbSizingPolicy("$policy"); __absorbRA.start(); true');
    for (final (mode, wordMode) in [('sentence', false), ('word', true)]) {
      final key = '$position/$policy/transcript-$mode';
      await sampleSizing(tester, '$key/before');
      final match = await webView.evaluateJavascript(
        source: '__absorbRA.locate("The keeper noted the arrival", $wordMode, -1)',
      );
      expect(jsonDecode(match as String)['found'], isTrue);
      await tester.pump(const Duration(milliseconds: 300));
      final active = await sampleSizing(tester, '$key/active');
      expect((active['marked'] as int), greaterThan(0));
      expect(active['tracked']['parent'], 'ABSORB-HIGHLIGHT');
      await webView.evaluateJavascript(source: '__absorbRA.clear(); true');
      final after = await sampleSizing(tester, '$key/after');
      expect(after['marked'], 0);
    }
  }
  await webView.evaluateJavascript(source: '__absorbRA.stop(); absorbSizingPolicy("default"); true');
  await controller.setFontSize(fontSize: 16);
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> measureNarrated(WidgetTester tester, String position) async {
  final viewer = tester.widget<EpubViewer>(find.byType(EpubViewer).first);
  final controller = viewer.epubController;
  final webView = controller.webViewController!;
  await prepareSizing(tester, controller);
  await webView.evaluateJavascript(source: '${narrationBootstrap(0xffba4938)}\ntrue;');
  for (final policy in ['default', 'no-adjust']) {
    await webView.evaluateJavascript(source: 'absorbSizingPolicy("$policy"); __absorbMO.clear(); true');
    final key = '$position/$policy/narrated';
    await sampleSizing(tester, '$key/before');
    await webView.evaluateJavascript(source: '__absorbMO.show("chapter0.xhtml", "p1", 0.5, null, null)');
    await tester.pump(const Duration(milliseconds: 300));
    final active = await sampleSizing(tester, '$key/active');
    expect((active['marked'] as int), 1);
    await webView.evaluateJavascript(source: '__absorbMO.clear(); true');
    final after = await sampleSizing(tester, '$key/after');
    expect(after['marked'], 0);
  }
  await webView.evaluateJavascript(source: 'absorbSizingPolicy("default"); true');
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    '${testDuo ? 'Duo fold and ' : ''}reader capture, EPUB resume and native playback after '
    '${restore ? 'backup restore' : 'clean sign-in'}',
    (tester) async {
      expect(Platform.isIOS, isTrue);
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
        try {
          await until(
            tester,
            () =>
                player.isPlaying &&
                player.position >= start + const Duration(seconds: 3),
            'native playback advances by three seconds',
          );
        } catch (_) {
          await collectAudioStallEvidence(tester, player);
          rethrow;
        }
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
        await startSizeCapture(tester);
        await measureTranscript(tester, testDuo ? 'cold-inner' : 'standard-iphone');
        await verifySizeClipboard(tester, {'transcript-sentence', 'transcript-word'});
        await checkPaintOnlyRange(tester);
        if (testDuo) {
          await assertCoverSetting(tester, enabled: false);
          await changeHinge(tester, folded: true);
          expect(find.byType(FoldedBookCover), findsNothing);
          await measureTranscript(tester, 'outer');
          await changeHinge(tester, folded: false);
          await measureTranscript(tester, 'after-unfold');
          debugPrint('[NativeSmoke] Default-off fold leaves the EPUB visible');
          await assertCoverSetting(tester, enabled: false, changeTo: true);
        }

        await tapReaderControl(tester, 'Chapters');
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
        if (testDuo) {
          final viewer = find.byType(EpubViewer).first;
          final controller = tester.widget<EpubViewer>(viewer).epubController;
          await changeHinge(tester, folded: true);
          await until(tester, () => visibleCover.hitTestable().evaluate().isNotEmpty,
            'downloaded cover image visible on the folded screen');
          expect(tester.widget<EpubViewer>(viewer).epubController, same(controller));
          await tester.tap(visibleCover.hitTestable());
          await tester.pump();
          expect(visibleCover, findsNothing);
          await changeHinge(tester, folded: false);
          await readLocation(tester, expected: saved);

          await changeHinge(tester, folded: true);
          await until(tester, () => visibleCover.hitTestable().evaluate().isNotEmpty,
            'cover reappears after the next fold');
          await changeHinge(tester, folded: false);
          expect(visibleCover, findsNothing);
          expect(tester.widget<EpubViewer>(viewer).epubController, same(controller));
          expect((await readLocation(tester, expected: saved)).startCfi, saved);
          debugPrint('[NativeSmoke] Folded art, dismissal, refold and exact EPUB place verified');
        }

        await closeReader(tester);
        await tapText(tester, 'Read');
        final resumed = await readLocation(tester, expected: saved);
        expect(resumed.startCfi, saved);
        if (testDuo) await assertCoverSetting(tester, enabled: true);
        debugPrint('[NativeSmoke] Native EPUB reopened at $saved');
        await closeReader(tester);

        if (testDuo) {
          showBookDetailSheet(tester.element(shell), itemId);
          await tapText(tester, 'Read');
          await readLocation(tester);
          await changeHinge(tester, folded: true);
          await tester.pump(const Duration(seconds: 2));
          expect(visibleCover, findsNothing);
          await readLocation(tester);
          await changeHinge(tester, folded: false);
          await closeReader(tester);
          debugPrint('[NativeSmoke] Missing cover leaves the folded reader available');
        }

        showBookDetailSheet(tester.element(shell), narratedId);
        await tapText(tester, 'Read');
        await readLocation(tester);
        await measureNarrated(tester, testDuo ? 'inner-narrated-before-play' : 'standard-narrated-before-play');
        if (testDuo) {
          await changeHinge(tester, folded: true);
          await until(tester, () => visibleCover.hitTestable().evaluate().isNotEmpty,
            'cover visible while measuring the narrated EPUB');
          await tester.tap(visibleCover.hitTestable());
          await tester.pump();
          await measureNarrated(tester, 'outer-narrated-before-play');
          await changeHinge(tester, folded: false);
          await measureNarrated(tester, 'after-unfold-narrated-before-play');
        }
        await startSizeCapture(tester);
        await tapReaderControl(tester, 'Read along');
        await until(tester, () => player.currentItemId == narratedId && player.isPlaying,
          'embedded EPUB narration starts in the native player');
        if (testDuo) {
          final beforeFold = player.position;
          await changeHinge(tester, folded: true);
          await until(tester, () => visibleCover.hitTestable().evaluate().isNotEmpty,
            'cover shown during read-along');
          await until(tester, () => player.isPlaying && player.position >= beforeFold + const Duration(seconds: 2),
            'narration advances while folded');
          final beforeUnfold = player.position;
          await changeHinge(tester, folded: false);
          expect(visibleCover, findsNothing);
          await until(tester, () => player.isPlaying && player.position >= beforeUnfold + const Duration(seconds: 2),
            'narration advances after unfolding');
          debugPrint('[NativeSmoke] EPUB read-along kept playing on both screens');
        } else {
          // Cross the first synthetic SMIL clip boundary with enough time for
          // the previous mark to clear and the next mark to settle.
          await until(tester, () => player.position >= const Duration(seconds: 2),
            'embedded narration settles before seeking to the next clip');
          await player.seekTo(const Duration(seconds: 14));
          await until(tester, () => player.isPlaying && player.position >= const Duration(seconds: 15),
            'embedded narration continues past the clip boundary');
        }
        expect(player.currentItemId, narratedId);
        await readLocation(tester);
        await verifySizeClipboard(tester, {'embedded-narration'});
        await player.pause();
        if (!testDuo) {
          debugPrint('[NativeSmoke] Standard iPhone coverage: no Duo, no hinge or both-display validation');
        }
        await closeReader(tester);
        debugPrint('[NativeSmoke] EPUB reader closed safely with read-along enabled');
        // Closing the reader wakes the live library. Let its in-flight work
        // finish before the test binding disposes the entire application.
        final library = tester.element(shell).read<LibraryProvider>();
        await library.loadPersonalizedView().timeout(const Duration(seconds: 30));
        await Future.wait([
          library.loadPlaylists(),
          library.loadCollections(),
        ]).timeout(const Duration(seconds: 30));
        await tester.pump();
        expect(shell, findsOneWidget);
      } finally {
        FlutterError.onError = bindingErrorHandler;
      }
    },
    timeout: const Timeout(Duration(minutes: 10)),
  );
}
