import 'dart:io';

import 'package:absorb/main.dart' as app;
import 'package:absorb/screens/login_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';

const initiallyInner = bool.fromEnvironment('ABSORB_TEST_INNER');

Future<void> waitFor(
  WidgetTester tester,
  bool Function() condition,
  String description,
) async {
  final deadline = DateTime.now().add(const Duration(seconds: 90));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) fail('Timed out: $description');
    await tester.pump(const Duration(milliseconds: 200));
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Stock Absorb shows sign-in on the Duo', (tester) async {
    expect(Platform.isIOS, isTrue);
    final documents = await getApplicationDocumentsDirectory();
    final handshake = Directory('${documents.path}/duo-posture-smoke');
    handshake.createSync();
    final testErrorHandler = FlutterError.onError;
    app.main([]);

    final signIn = find.byType(LoginScreen);
    Future<void> capture(String name, Size expected) async {
      await waitFor(
        tester,
        () => signIn.evaluate().isNotEmpty &&
            View.of(tester.element(signIn)).physicalSize == expected &&
            WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed,
        'visible sign-in on $name at $expected',
      );
      FlutterError.onError = testErrorHandler;
      await tester.pump(Duration(seconds: name == 'live-fold-transition' ? 5 : 25));
      expect(signIn, findsOneWidget);
      expect(View.of(tester.element(signIn)).physicalSize, expected);
      File('${handshake.path}/$name.ready').writeAsStringSync(expected.toString());
      debugPrint('[DuoSmoke] Visible sign-in on $name at $expected');
      await waitFor(
        tester,
        File('${handshake.path}/$name.captured').existsSync,
        'simulator screenshot of $name',
      );
    }

    const inner = Size(2853, 2007);
    const cover = Size(1398, 2034);
    if (initiallyInner) {
      await capture('fresh-inner-cold', inner);
    } else {
      await capture('outer-cold', cover);
      await capture('live-fold-transition', inner);
    }
  }, timeout: const Timeout(Duration(minutes: 5)));
}
