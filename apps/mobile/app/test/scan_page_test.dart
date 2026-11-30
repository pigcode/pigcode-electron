import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pigcode_mobile/main.dart';

void main() {
  testWidgets('ScanPage pastes pairing code from clipboard and returns it', (
    tester,
  ) async {
    String? popped;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: FilledButton(
              onPressed: () async {
                popped = await Navigator.of(context).push<String>(
                  MaterialPageRoute(
                    builder: (_) => ScanPage(
                      readClipboard: () async => '  {"v":1,"secret":"abc"}  ',
                      scannerBuilder: (_, _, _) => const SizedBox.shrink(),
                    ),
                  ),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(ScanPage.pasteButtonKey));
    await tester.pumpAndSettle();

    final submitFinder = find.byKey(ScanPage.pasteSubmitKey);
    expect(tester.widget<FilledButton>(submitFinder).onPressed, isNull);

    await tester.tap(find.byKey(ScanPage.pasteReadClipboardKey));
    await tester.pumpAndSettle();

    expect(tester.widget<FilledButton>(submitFinder).onPressed, isNotNull);
    await tester.tap(submitFinder);
    await tester.pumpAndSettle();

    expect(popped, '{"v":1,"secret":"abc"}');
  });

  testWidgets('ScanPage shows inline notice when clipboard is empty', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: ScanPage(
          readClipboard: () async => '   ',
          scannerBuilder: (_, _, _) => const SizedBox.shrink(),
        ),
      ),
    );

    await tester.tap(find.byKey(ScanPage.pasteButtonKey));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(ScanPage.pasteReadClipboardKey));
    await tester.pumpAndSettle();

    expect(find.text('剪贴板里没有可用文本。'), findsOneWidget);
  });
}
