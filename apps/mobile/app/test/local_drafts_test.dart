import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pigcode_mobile/attachments/attachment_cache.dart';
import 'package:pigcode_mobile/attachments/draft_attachment.dart';
import 'package:pigcode_mobile/host_scoped_id.dart';
import 'package:pigcode_mobile/local_drafts.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  test(
    'replaying a withdrawal receipt preserves newer edits and appends once',
    () async {
      final initial = ThreadDraftStorage('a', 'thread');
      await initial.save('原草稿');
      final first = await initial.restoreWithdrawal(
        'receipt',
        '撤回的原文',
        fallback: '',
      );
      expect(first, (text: '原草稿\n撤回的原文', appended: true));
      await initial.save('更新过的草稿', previous: '原草稿');
      for (var i = 0; i < localDraftLimit; i++) {
        await ThreadDraftStorage('a', 'other-$i').save('后写的草稿 $i');
      }

      final restarted = ThreadDraftStorage('a', 'thread');
      final repeated = await restarted.restoreWithdrawal(
        'receipt',
        '撤回的原文',
        fallback: '',
      );
      expect(repeated, (text: '更新过的草稿\n撤回的原文', appended: false));
      await restarted.finishWithdrawal('receipt');
      expect(await restarted.read(), '更新过的草稿\n撤回的原文');
    },
  );

  test(
    'stores the thirty most recently edited drafts across computers',
    () async {
      final a = ThreadDraftStorage('a', 'shared');
      final b = ThreadDraftStorage('b', 'shared');
      await a.save('甲电脑的草稿');
      await b.save('乙电脑的草稿');
      for (var i = 0; i < 28; i++) {
        await ThreadDraftStorage('a', 'draft-$i').save('草稿 $i');
      }
      await a.save('甲电脑最近修改');
      await ThreadDraftStorage('b', 'another').save('新草稿');
      expect(await ThreadDraftStorage('a', 'shared').read(), '甲电脑最近修改');
      expect(await ThreadDraftStorage('b', 'shared').read(), isEmpty);

      final clearing = clearComputerDrafts('a');
      await a.save('旧界面的迟到草稿');
      await clearing;
      expect(await ThreadDraftStorage('a', 'shared').read(), isEmpty);
      expect(await ThreadDraftStorage('b', 'another').read(), '新草稿');
    },
  );

  test(
    'isolates local and remote scoped thread drafts sharing the same threadId',
    () async {
      const localRef = HostScopedId.local('th-1');
      const remoteRef = HostScopedId('0123456789abcdef', 'th-1');
      const dottedRef = HostScopedId('0123456789abcdef', 'th.with.dots');

      await saveScopedThreadDraft('comp-a', localRef, '本地草稿');
      await saveScopedThreadDraft('comp-a', remoteRef, '远程草稿');
      await saveScopedThreadDraft('comp-a', dottedRef, '带点号会话草稿');

      expect(await loadScopedThreadDraft('comp-a', localRef), '本地草稿');
      // 本地 HostScopedId.local 与既有 ThreadDraftStorage(key, 'th-1') 兼容
      expect(await ThreadDraftStorage('comp-a', 'th-1').read(), '本地草稿');
      expect(await loadScopedThreadDraft('comp-a', remoteRef), '远程草稿');
      expect(await loadScopedThreadDraft('comp-a', dottedRef), '带点号会话草稿');
    },
  );

  test(
    'clearComputerDrafts wipes both local and remote drafts and their attachment files',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'pigcode-scoped-draft-clear-',
      );
      addTearDown(() => root.delete(recursive: true));
      final cache = AttachmentCacheStore(directory: () async => root);
      final bytes = Uint8List.fromList([1, 2, 3, 4]);

      const localRef = HostScopedId.local('th-1');
      const remoteRef = HostScopedId('0123456789abcdef', 'th-1');

      final localFile = await cache.writeDraftFile(
        'comp-a',
        'local-att',
        'png',
        bytes,
      );
      final remoteFile = await cache.writeDraftFile(
        'comp-a',
        'remote-att',
        'png',
        bytes,
      );
      final otherFile = await cache.writeDraftFile(
        'comp-b',
        'other-att',
        'png',
        bytes,
      );

      final localStore = ThreadDraftStorage.scoped(
        'comp-a',
        localRef,
        attachmentCache: cache,
      );
      final remoteStore = ThreadDraftStorage.scoped(
        'comp-a',
        remoteRef,
        attachmentCache: cache,
      );
      final otherStore = ThreadDraftStorage.scoped(
        'comp-b',
        remoteRef,
        attachmentCache: cache,
      );

      await localStore.save('本地图文');
      await localStore.saveAttachments([
        DraftAttachmentRecord(
          localId: 'local-att',
          fileName: 'local.png',
          mimeType: 'image/png',
          sizeBytes: bytes.length,
          draftFileName: localFile,
          status: 'localOffline',
        ),
      ]);
      await remoteStore.save('远程图文');
      await remoteStore.saveAttachments([
        DraftAttachmentRecord(
          localId: 'remote-att',
          fileName: 'remote.png',
          mimeType: 'image/png',
          sizeBytes: bytes.length,
          draftFileName: remoteFile,
          status: 'localOffline',
        ),
      ]);
      await otherStore.save('乙电脑远程图文');
      await otherStore.saveAttachments([
        DraftAttachmentRecord(
          localId: 'other-att',
          fileName: 'other.png',
          mimeType: 'image/png',
          sizeBytes: bytes.length,
          draftFileName: otherFile,
          status: 'localOffline',
        ),
      ]);

      await clearComputerDrafts('comp-a', attachmentCache: cache);

      expect(await loadScopedThreadDraft('comp-a', localRef), isEmpty);
      expect(await loadScopedThreadDraft('comp-a', remoteRef), isEmpty);
      expect((await localStore.readFull()).attachments, isEmpty);
      expect((await remoteStore.readFull()).attachments, isEmpty);
      expect(await cache.readDraftFile('comp-a', localFile), isNull);
      expect(await cache.readDraftFile('comp-a', remoteFile), isNull);

      expect(await loadScopedThreadDraft('comp-b', remoteRef), '乙电脑远程图文');
      expect(await cache.readDraftFile('comp-b', otherFile), isNotNull);
    },
  );

  test(
    'LRU eviction deletes attachment files of evicted remote scoped drafts',
    () async {
      final root = await Directory.systemTemp.createTemp(
        'pigcode-scoped-draft-evict-',
      );
      addTearDown(() => root.delete(recursive: true));
      final cache = AttachmentCacheStore(directory: () async => root);
      final bytes = Uint8List.fromList([9, 8, 7, 6]);

      const remoteRef = HostScopedId('0123456789abcdef', 'th.evict');
      final remoteFile = await cache.writeDraftFile(
        'comp-a',
        'evict-att',
        'png',
        bytes,
      );
      final remoteStore = ThreadDraftStorage.scoped(
        'comp-a',
        remoteRef,
        attachmentCache: cache,
      );
      await remoteStore.save('将被淘汰的远程草稿');
      await remoteStore.saveAttachments([
        DraftAttachmentRecord(
          localId: 'evict-att',
          fileName: 'evict.png',
          mimeType: 'image/png',
          sizeBytes: bytes.length,
          draftFileName: remoteFile,
          status: 'localOffline',
        ),
      ]);

      for (var i = 0; i < localDraftLimit; i++) {
        await saveScopedThreadDraft(
          'comp-a',
          HostScopedId.local('newer-$i'),
          '新草稿 $i',
          attachmentCache: cache,
        );
      }

      expect(await loadScopedThreadDraft('comp-a', remoteRef), isEmpty);
      expect(await cache.readDraftFile('comp-a', remoteFile), isNull);
    },
  );
}
