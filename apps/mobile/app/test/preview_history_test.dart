import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pigcode_client/pigcode_client.dart';
import 'package:pigcode_mobile/app_theme.dart';
import 'package:pigcode_mobile/host_scoped_connection.dart';
import 'package:pigcode_mobile/mobile_secure_storage.dart';
import 'package:pigcode_mobile/preview/preview_history.dart';
import 'package:pigcode_mobile/preview/preview_tab.dart';
import 'package:pigcode_mobile/preview/preview_webview_screen.dart';
import 'package:pigcode_transport/pigcode_transport.dart';

class _PreviewHostRpc implements HostRequests {
  _PreviewHostRpc();

  @override
  Stream<Map<String, dynamic>> get notifications => const Stream.empty();

  @override
  Future<Object?> call(String method, Map<String, Object?> params) async {
    final effectiveMethod = method == MobileHostsMethods.rpc
        ? params['method'] as String
        : method;
    switch (effectiveMethod) {
      case MobilePreviewMethods.status:
        return const MobilePreviewStatus(
          enabled: true,
          desktopUrls: [],
        ).toJson();
      case MobilePreviewMethods.fetch:
        final html = utf8.encode('<html><body>OK</body></html>');
        return MobilePreviewFetchResponse(
          status: 200,
          statusText: 'OK',
          headers: const [
            MobilePreviewHeader(name: 'content-type', value: 'text/html'),
          ],
          bodyBase64: base64Encode(html),
          totalBytes: html.length,
          hasMore: false,
        ).toJson();
      case MobilePreviewMethods.closeBody:
        return {'ok': true};
      default:
        throw StateError('Unexpected RPC method: $effectiveMethod');
    }
  }
}

class _FakeRootConnection implements MobileConnection {
  _FakeRootConnection({
    required _PreviewHostRpc rpc,
    required this.computer,
    Completer<void>? doneCompleter,
  }) : _rpc = rpc,
       preview = MobilePreviewCommands(rpc),
       done = (doneCompleter ?? Completer<void>()).future;

  final _PreviewHostRpc _rpc;

  @override
  final ComputerProfile computer;

  @override
  final MobilePreviewCommands preview;

  @override
  final Future<void> done;

  @override
  String get computerId => 'comp-id';

  @override
  String get computerName => computer.name;

  @override
  String get deviceId => 'dev-preview-test';

  @override
  bool get isDirect => false;

  @override
  bool get revoked => false;

  @override
  bool get supportsPreviewTunnel => true;

  @override
  bool get supportsHostProxy => true;

  HostScopedConnection scopedFor(String hostId) => HostScopedConnection(
    parent: this,
    scope: MobileHostScope(
      hostId: hostId,
      rootRpc: _rpc,
      computerId: computerId,
      computerName: hostId,
      supportsPreviewTunnel: true,
    ),
  );

  @override
  Future<MobilePreviewStatus> getPreviewStatus({String? threadId}) =>
      preview.getStatus(threadId: threadId);

  @override
  Future<MobilePreviewFetchResponse> fetchPreview({
    required String url,
    String method = 'GET',
    Map<String, String>? headers,
    Uint8List? bodyBytes,
    String? requestId,
  }) => preview.fetch(
    url: url,
    method: method,
    headers: headers,
    bodyBytes: bodyBytes,
    requestId: requestId,
  );

  @override
  Future<MobilePreviewBodyChunk> readPreviewBody({
    required String bodyStreamId,
    required int offset,
    int? length,
  }) => preview.readBody(
    bodyStreamId: bodyStreamId,
    offset: offset,
    length: length,
  );

  @override
  Future<void> closePreviewBody(String bodyStreamId) =>
      preview.closeBody(bodyStreamId);

  @override
  Stream<Uint8List> streamPreviewBody(
    String bodyStreamId, {
    int chunkBytes = mobilePreviewChunkBytes,
  }) => preview.streamBody(bodyStreamId, chunkBytes: chunkBytes);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

ComputerProfile _computerProfile(int seed, String name) => ComputerProfile(
  address: 'wss://relay.example.com/ws/v1/connect',
  token: 'tok-$seed',
  computerKey: base64Url.encode(List<int>.filled(32, seed)).replaceAll('=', ''),
  name: name,
);

Widget _wrapApp(Widget child) =>
    MaterialApp(theme: pigcodeTheme(Brightness.light), home: child);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
  });

  group('PreviewHistoryStorage hostId 隔离与兼容性', () {
    test(
      'localHostId preserves legacy storage key while remote hostIds stay isolated',
      () async {
        const computerKey = 'compA';
        final legacyDefault = PreviewHistoryStorage(computerKey);
        final explicitLocal = PreviewHistoryStorage(
          computerKey,
          hostId: localHostId,
        );
        final hostB = PreviewHistoryStorage(computerKey, hostId: 'host-b');
        final hostC = PreviewHistoryStorage(computerKey, hostId: 'host-c');

        await legacyDefault.record('http://localhost:3000/');
        await hostB.record('http://localhost:5173/host-b');
        await hostC.record('http://localhost:8080/host-c');

        // Default positional constructor and explicit localHostId share the exact legacy key
        expect(await explicitLocal.read(), ['http://localhost:3000/']);
        expect(
          await mobileSecureStorage.read(
            key: 'pigcode.mobile.preview-history.v1.$computerKey',
          ),
          jsonEncode(['http://localhost:3000/']),
        );
        expect(
          await mobileSecureStorage.read(
            key: 'pigcode.mobile.preview-history.v1.$computerKey.host:host-b',
          ),
          jsonEncode(['http://localhost:5173/host-b']),
        );

        // No cross-host leakage
        expect(await hostB.read(), ['http://localhost:5173/host-b']);
        expect(await hostC.read(), ['http://localhost:8080/host-c']);

        // Clearing Host B does not touch Local or Host C
        await hostB.clear();
        expect(await hostB.read(), isEmpty);
        expect(await explicitLocal.read(), ['http://localhost:3000/']);
        expect(await hostC.read(), ['http://localhost:8080/host-c']);
      },
    );

    test(
      'clearComputerPreviewHistory clears local and all remote host keys without touching other computers',
      () async {
        const targetKey = 'comp';
        const prefixSiblingKey = 'comp2';

        await PreviewHistoryStorage(targetKey).record('http://localhost:3000/');
        await PreviewHistoryStorage(
          targetKey,
          hostId: 'host-b',
        ).record('http://localhost:5173/');
        await PreviewHistoryStorage(
          targetKey,
          hostId: 'host-c',
        ).record('http://localhost:9000/');

        await PreviewHistoryStorage(
          prefixSiblingKey,
        ).record('http://localhost:4000/');
        await PreviewHistoryStorage(
          prefixSiblingKey,
          hostId: 'host-b',
        ).record('http://localhost:4100/');

        await clearComputerPreviewHistory(targetKey);

        expect(await PreviewHistoryStorage(targetKey).read(), isEmpty);
        expect(
          await PreviewHistoryStorage(targetKey, hostId: 'host-b').read(),
          isEmpty,
        );
        expect(
          await PreviewHistoryStorage(targetKey, hostId: 'host-c').read(),
          isEmpty,
        );

        // Sibling computer whose key starts with `targetKey` must remain untouched
        expect(await PreviewHistoryStorage(prefixSiblingKey).read(), [
          'http://localhost:4000/',
        ]);
        expect(
          await PreviewHistoryStorage(
            prefixSiblingKey,
            hostId: 'host-b',
          ).read(),
          ['http://localhost:4100/'],
        );
      },
    );
  });

  group('PreviewTab 与 MobilePreviewWebViewScreen 多主机历史隔离', () {
    testWidgets(
      'PreviewTab reads and writes host-b history independently and reloads on connection host switch',
      (tester) async {
        final computer = _computerProfile(21, 'Mac A');
        final computerKey = computer.computerKey;
        await PreviewHistoryStorage(
          computerKey,
        ).record('http://localhost:3000/local-app');
        await PreviewHistoryStorage(
          computerKey,
          hostId: 'host-b',
        ).record('http://localhost:5173/remote-b');

        final rpc = _PreviewHostRpc();
        final localConn = _FakeRootConnection(rpc: rpc, computer: computer);
        final hostBConn = localConn.scopedFor('host-b');
        final openedTargets = <Uri>[];

        await tester.pumpWidget(
          _wrapApp(
            Scaffold(
              body: PreviewTab(
                connection: hostBConn,
                threadId: 'thread-1',
                onOpenPreviewUrl: (uri) async => openedTargets.add(uri),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // Shows Host B history, not Local Host A history
        expect(find.text('localhost:5173/remote-b'), findsOneWidget);
        expect(find.text('localhost:3000/local-app'), findsNothing);

        // Launching a port writes into Host B history, not Local Host A
        await tester.enterText(find.byKey(PreviewTab.urlInputKey), '5174');
        await tester.tap(find.byKey(PreviewTab.openButtonKey));
        await tester.pumpAndSettle();

        expect(openedTargets, [Uri.parse('http://localhost:5174/')]);
        expect(
          await PreviewHistoryStorage(computerKey, hostId: 'host-b').read(),
          ['http://localhost:5174/', 'http://localhost:5173/remote-b'],
        );
        expect(await PreviewHistoryStorage(computerKey).read(), [
          'http://localhost:3000/local-app',
        ]);

        // Switching PreviewTab connection from Host B to Local updates displayed history
        await tester.pumpWidget(
          _wrapApp(
            Scaffold(
              body: PreviewTab(
                connection: localConn,
                threadId: 'thread-1',
                onOpenPreviewUrl: (uri) async => openedTargets.add(uri),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('localhost:3000/local-app'), findsOneWidget);
        expect(find.text('localhost:5173/remote-b'), findsNothing);
        expect(find.text('localhost:5174'), findsNothing);
      },
    );

    testWidgets(
      'MobilePreviewWebViewScreen records URL under HostScopedConnection hostId and updates on host switch',
      (tester) async {
        final computer = _computerProfile(22, 'Mac A');
        final computerKey = computer.computerKey;
        final rpc = _PreviewHostRpc();
        final localConn = _FakeRootConnection(rpc: rpc, computer: computer);
        final hostBConn = localConn.scopedFor('host-b');
        final hostCConn = localConn.scopedFor('host-c');

        await tester.pumpWidget(
          _wrapApp(
            MobilePreviewWebViewScreen(
              connection: hostBConn,
              initialUrl: Uri.parse('http://localhost:6001/b-page'),
              webViewBuilder: (_, _) => const Center(child: Text('WebView')),
            ),
          ),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();

        expect(
          await PreviewHistoryStorage(computerKey, hostId: 'host-b').read(),
          ['http://localhost:6001/b-page'],
        );
        expect(await PreviewHistoryStorage(computerKey).read(), isEmpty);

        // Switching connection to Host C records into Host C's isolated history
        await tester.pumpWidget(
          _wrapApp(
            MobilePreviewWebViewScreen(
              connection: hostCConn,
              initialUrl: Uri.parse('http://localhost:6002/c-page'),
              webViewBuilder: (_, _) => const Center(child: Text('WebView')),
            ),
          ),
        );
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pumpAndSettle();

        expect(
          await PreviewHistoryStorage(computerKey, hostId: 'host-c').read(),
          ['http://localhost:6002/c-page'],
        );
        expect(
          await PreviewHistoryStorage(computerKey, hostId: 'host-b').read(),
          ['http://localhost:6001/b-page'],
        );
        expect(await PreviewHistoryStorage(computerKey).read(), isEmpty);

        // Dispose cleanly
        await tester.pumpWidget(_wrapApp(const SizedBox.shrink()));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
      },
    );
  });
}
