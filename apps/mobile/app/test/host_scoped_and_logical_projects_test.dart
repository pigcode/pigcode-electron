import 'dart:ui' show Brightness, Color;

import 'package:flutter_test/flutter_test.dart';
import 'package:pigcode_client/pigcode_client.dart';
import 'package:pigcode_mobile/host_scoped_id.dart';
import 'package:pigcode_mobile/logical_projects.dart';

MobileHostDescriptor _host(
  String id, {
  String? name,
  MobileHostKind? kind,
  MobileHostBadgeColor badgeColor = MobileHostBadgeColor.blue,
  MobileHostStatus status = MobileHostStatus.connected,
  bool proxySupported = true,
}) => MobileHostDescriptor(
  id: id,
  name: name ?? id,
  kind:
      kind ??
      (id == localHostId ? MobileHostKind.local : MobileHostKind.headless),
  badgeColor: badgeColor,
  status: status,
  proxySupported: proxySupported,
);

MobileProjectSummary _project(String id, String name) =>
    MobileProjectSummary(id: id, name: name);

void main() {
  group('HostScopedId', () {
    test('local id preserves legacy plain storageKey and wireThreadId', () {
      const a = HostScopedId.local('th-1');
      const b = HostScopedId(localHostId, 'th-1');

      expect(a.isLocal, isTrue);
      expect(b.isLocal, isTrue);
      expect(a.hostId, localHostId);
      expect(a.id, 'th-1');
      expect(a.storageKey, 'th-1');
      expect(a.wireThreadId, 'th-1');
      expect(a.toString(), 'th-1');
      expect(a, b);
      expect(a.hashCode, b.hashCode);
    });

    test('remote id encodes with host namespace prefix', () {
      const scoped = HostScopedId('nas-1', 'th-1');

      expect(scoped.isLocal, isFalse);
      expect(scoped.hostId, 'nas-1');
      expect(scoped.id, 'th-1');
      expect(scoped.storageKey, 'host:nas-1:th-1');
      expect(scoped.wireThreadId, 'host:nas-1:th-1');
      expect(scoped.toString(), 'host:nas-1:th-1');
    });

    test(
      'parseWireThreadId and parseStorageKey round-trip including colons',
      () {
        const localPlain = HostScopedId.local('th-plain');
        const localWithColons = HostScopedId.local('ns:sub:th-1');
        const remotePlain = HostScopedId('nas-1', 'th-42');
        const remoteWithColons = HostScopedId('nas-1', 'ns:sub:th-42');

        for (final item in [
          localPlain,
          localWithColons,
          remotePlain,
          remoteWithColons,
        ]) {
          expect(HostScopedId.parseWireThreadId(item.wireThreadId), item);
          expect(HostScopedId.parseStorageKey(item.storageKey), item);
        }

        final parsedRemoteColons = HostScopedId.parseWireThreadId(
          'host:nas-1:ns:sub:th-42',
        );
        expect(parsedRemoteColons.hostId, 'nas-1');
        expect(parsedRemoteColons.id, 'ns:sub:th-42');
      },
    );

    test('parseWireThreadId normalizes host:local:<id> to local', () {
      final parsed = HostScopedId.parseWireThreadId('host:local:th-1');
      expect(parsed, const HostScopedId.local('th-1'));
      expect(parsed.isLocal, isTrue);
      expect(parsed.storageKey, 'th-1');
      expect(parsed.wireThreadId, 'th-1');

      final parsedWithColons = HostScopedId.parseWireThreadId(
        'host:local:ns:th-2',
      );
      expect(parsedWithColons, const HostScopedId.local('ns:th-2'));
    });

    test(
      'parseWireThreadId falls back to local for malformed host prefixes',
      () {
        for (final raw in const [
          'host:',
          'host:abc:',
          'host::th-1',
          'host:abc',
          '',
        ]) {
          final parsed = HostScopedId.parseWireThreadId(raw);
          expect(parsed.isLocal, isTrue, reason: 'raw=$raw');
          expect(parsed.id, raw, reason: 'raw=$raw');
          expect(parsed, HostScopedId.local(raw), reason: 'raw=$raw');
        }
      },
    );

    test('value equality separates colliding ids across hosts', () {
      const localThread = HostScopedId.local('th-1');
      final nasThread = HostScopedId('nas-1', 'th-1');
      final nasThreadCopy = HostScopedId(
        String.fromCharCodes('nas-1'.codeUnits),
        String.fromCharCodes('th-1'.codeUnits),
      );
      final labThread = HostScopedId('lab-2', 'th-1');
      final nasOtherThread = HostScopedId('nas-1', 'th-2');

      expect(identical(nasThread, nasThreadCopy), isFalse);
      expect(nasThread, nasThreadCopy);
      expect(nasThread.hashCode, nasThreadCopy.hashCode);
      expect(localThread, isNot(nasThread));
      expect(nasThread, isNot(labThread));
      expect(nasThread, isNot(nasOtherThread));

      final set = <HostScopedId>{}
        ..add(localThread)
        ..add(nasThread)
        ..add(nasThreadCopy)
        ..add(labThread);
      expect(set, hasLength(3));
      expect(set.contains(const HostScopedId('nas-1', 'th-1')), isTrue);
    });
  });

  group('LogicalProjectGroup & groupLogicalProjects', () {
    test('normalizeLogicalProjectKey trims and lowercases', () {
      expect(normalizeLogicalProjectKey('  PigCode  '), 'pigcode');
      expect(normalizeLogicalProjectKey('\tAPI-Server\n'), 'api-server');
      expect(normalizeLogicalProjectKey('   '), '');
    });

    test('returns empty list for empty input', () {
      expect(groupLogicalProjects(const []), isEmpty);
    });

    test(
      'merges case and whitespace variants across hosts while preserving order',
      () {
        final local = _host(localHostId, name: 'Studio Mac');
        final nas = _host(
          'nas-1',
          name: 'Home NAS',
          badgeColor: MobileHostBadgeColor.green,
        );
        final lab = _host(
          'lab-1',
          name: 'Lab Linux',
          badgeColor: MobileHostBadgeColor.amber,
        );

        final groups = groupLogicalProjects([
          HostProjectBinding(
            host: local,
            project: _project('p-local', 'Pigcode'),
          ),
          HostProjectBinding(
            host: nas,
            project: _project('p-nas-1', ' pigcode '),
          ),
          HostProjectBinding(
            host: nas,
            project: _project('p-api', 'api-server'),
          ),
          HostProjectBinding(host: lab, project: _project('p-lab', 'PIGCODE')),
        ]);

        expect(groups, hasLength(2));

        final pigcode = groups[0];
        expect(pigcode.key, 'pigcode');
        expect(pigcode.name, 'Pigcode');
        expect(pigcode.isMultiHost, isTrue);
        expect(pigcode.primary.host.id, localHostId);
        expect(pigcode.primary.project.id, 'p-local');
        expect(pigcode.hosts.map((h) => h.id), [localHostId, 'nas-1', 'lab-1']);
        expect(pigcode.bindings.keys, [localHostId, 'nas-1', 'lab-1']);
        expect(pigcode.bindings['nas-1']?.project.id, 'p-nas-1');
        expect(pigcode.bindings['lab-1']?.project.id, 'p-lab');
        expect(() => pigcode.hosts.add(lab), throwsUnsupportedError);
        expect(
          () => pigcode.bindings['extra'] = HostProjectBinding(
            host: lab,
            project: _project('x', 'x'),
          ),
          throwsUnsupportedError,
        );

        final api = groups[1];
        expect(api.key, 'api-server');
        expect(api.name, 'api-server');
        expect(api.isMultiHost, isFalse);
        expect(api.primary.host.id, 'nas-1');
        expect(api.hosts.map((h) => h.id), ['nas-1']);
      },
    );

    test('deduplicates repeated bindings for the same hostId', () {
      final local = _host(localHostId, name: 'Studio Mac');
      final nas = _host('nas-1', name: 'Home NAS');

      final groups = groupLogicalProjects([
        HostProjectBinding(host: local, project: _project('p-1', 'Pigcode')),
        HostProjectBinding(host: local, project: _project('p-2', ' pigcode ')),
        HostProjectBinding(host: nas, project: _project('n-1', 'PIGCODE')),
        HostProjectBinding(host: nas, project: _project('n-2', 'pigcode')),
      ]);

      expect(groups, hasLength(1));
      final group = groups.single;
      expect(group.hosts.map((h) => h.id), [localHostId, 'nas-1']);
      expect(group.bindings[localHostId]?.project.id, 'p-1');
      expect(group.bindings['nas-1']?.project.id, 'n-1');
      expect(group.primary, group.bindings[localHostId]);
      expect(group.name, 'Pigcode');
    });

    test(
      'selects primary preferring local > online interactive > online > offline',
      () {
        final offlineHost = _host(
          'h-offline',
          status: MobileHostStatus.offline,
          proxySupported: true,
        );
        final onlineReadOnly = _host(
          'h-online-ro',
          status: MobileHostStatus.connected,
          proxySupported: false,
        );
        final interactiveFirst = _host(
          'h-int-1',
          status: MobileHostStatus.connected,
          proxySupported: true,
        );
        final interactiveSecond = _host(
          'h-int-2',
          status: MobileHostStatus.connected,
          proxySupported: true,
        );
        final local = _host(
          localHostId,
          status: MobileHostStatus.connected,
          proxySupported: true,
        );

        // 1) offline vs online non-proxy -> online non-proxy wins
        final step1 = groupLogicalProjects([
          HostProjectBinding(
            host: offlineHost,
            project: _project('p1', 'offline-name'),
          ),
          HostProjectBinding(
            host: onlineReadOnly,
            project: _project('p2', 'OFFLINE-NAME'),
          ),
        ]).single;
        expect(step1.primary.host.id, 'h-online-ro');
        expect(step1.name, 'OFFLINE-NAME');

        // 2) online interactive beats online non-proxy and keeps first interactive
        final interactiveGroup = groupLogicalProjects([
          HostProjectBinding(
            host: offlineHost,
            project: _project('p1', 'demo'),
          ),
          HostProjectBinding(
            host: onlineReadOnly,
            project: _project('p2', 'Demo'),
          ),
          HostProjectBinding(
            host: interactiveFirst,
            project: _project('p3', 'DEMO'),
          ),
          HostProjectBinding(
            host: interactiveSecond,
            project: _project('p4', 'dEmO'),
          ),
        ]).single;
        expect(interactiveGroup.primary.host.id, 'h-int-1');
        expect(interactiveGroup.name, 'DEMO');

        // 3) local wins over online interactive even when appearing last
        final localWins = groupLogicalProjects([
          HostProjectBinding(
            host: offlineHost,
            project: _project('p1', 'demo'),
          ),
          HostProjectBinding(
            host: onlineReadOnly,
            project: _project('p2', 'Demo'),
          ),
          HostProjectBinding(
            host: interactiveFirst,
            project: _project('p3', 'DEMO'),
          ),
          HostProjectBinding(host: local, project: _project('p4', 'Demo')),
        ]).single;
        expect(localWins.primary.host.id, localHostId);
        expect(localWins.primary.project.id, 'p4');
        expect(localWins.name, 'Demo');
        expect(localWins.hosts.map((h) => h.id), [
          'h-offline',
          'h-online-ro',
          'h-int-1',
          localHostId,
        ]);

        // 4) equal offline priority keeps the first host
        final offlineSecond = _host(
          'h-offline-2',
          status: MobileHostStatus.connecting,
          proxySupported: false,
        );
        final allOffline = groupLogicalProjects([
          HostProjectBinding(
            host: offlineHost,
            project: _project('p1', 'dormant'),
          ),
          HostProjectBinding(
            host: offlineSecond,
            project: _project('p2', 'DORMANT'),
          ),
        ]).single;
        expect(allOffline.primary.host.id, 'h-offline');
      },
    );

    test('falls back to project id when normalized name is empty', () {
      final local = _host(localHostId);
      final nas = _host('nas-1');

      final separate = groupLogicalProjects([
        HostProjectBinding(host: local, project: _project('p-empty-1', '')),
        HostProjectBinding(host: nas, project: _project('p-empty-2', '   ')),
      ]);

      expect(separate, hasLength(2));
      expect(separate[0].key, 'p-empty-1');
      expect(separate[0].isMultiHost, isFalse);
      expect(separate[1].key, 'p-empty-2');
      expect(separate[1].isMultiHost, isFalse);

      final mergedById = groupLogicalProjects([
        HostProjectBinding(host: nas, project: _project('p-same', '   ')),
        HostProjectBinding(host: local, project: _project('p-same', '')),
      ]);
      expect(mergedById, hasLength(1));
      expect(mergedById.single.key, 'p-same');
      expect(mergedById.single.isMultiHost, isTrue);
      expect(mergedById.single.primary.host.id, localHostId);
    });

    test(
      'supports value equality on HostProjectBinding and LogicalProjectGroup',
      () {
        final local = _host(localHostId);
        final nas = _host('nas-1');
        final entries = [
          HostProjectBinding(host: local, project: _project('p1', 'Pigcode')),
          HostProjectBinding(host: nas, project: _project('p2', 'pigcode')),
        ];

        final first = groupLogicalProjects(entries).single;
        final second = groupLogicalProjects([
          HostProjectBinding(
            host: _host(localHostId),
            project: _project('p1', 'Pigcode'),
          ),
          HostProjectBinding(
            host: _host('nas-1'),
            project: _project('p2', 'pigcode'),
          ),
        ]).single;

        expect(first, second);
        expect(first.hashCode, second.hashCode);
      },
    );
  });

  group('hostBadgeDisplayColor', () {
    test(
      'returns distinct opaque desktop-aligned colors in light and dark modes',
      () {
        final lightExpected = <MobileHostBadgeColor, Color>{
          MobileHostBadgeColor.blue: const Color(0xFF2563EB),
          MobileHostBadgeColor.green: const Color(0xFF16A34A),
          MobileHostBadgeColor.amber: const Color(0xFFD97706),
          MobileHostBadgeColor.violet: const Color(0xFF7C3AED),
          MobileHostBadgeColor.rose: const Color(0xFFE11D48),
          MobileHostBadgeColor.slate: const Color(0xFF475569),
        };
        final darkExpected = <MobileHostBadgeColor, Color>{
          MobileHostBadgeColor.blue: const Color(0xFF60A5FA),
          MobileHostBadgeColor.green: const Color(0xFF4ADE80),
          MobileHostBadgeColor.amber: const Color(0xFFFBBF24),
          MobileHostBadgeColor.violet: const Color(0xFFA78BFA),
          MobileHostBadgeColor.rose: const Color(0xFFFB7185),
          MobileHostBadgeColor.slate: const Color(0xFF94A3B8),
        };

        final lightColors = <Color>{};
        final darkColors = <Color>{};

        for (final badge in MobileHostBadgeColor.values) {
          final light = hostBadgeDisplayColor(badge, Brightness.light);
          final dark = hostBadgeDisplayColor(badge, Brightness.dark);

          expect(light, lightExpected[badge]);
          expect(dark, darkExpected[badge]);
          expect(light.a, 1.0);
          expect(dark.a, 1.0);
          expect(light, isNot(dark));

          lightColors.add(light);
          darkColors.add(dark);
        }

        expect(lightColors, hasLength(MobileHostBadgeColor.values.length));
        expect(darkColors, hasLength(MobileHostBadgeColor.values.length));
      },
    );

    test('hostBadgeSoftBackgroundColor returns distinct translucent tints', () {
      final lightSoft = <Color>{};
      final darkSoft = <Color>{};

      for (final badge in MobileHostBadgeColor.values) {
        final light = hostBadgeSoftBackgroundColor(badge, Brightness.light);
        final dark = hostBadgeSoftBackgroundColor(badge, Brightness.dark);

        expect(light.a, greaterThan(0));
        expect(light.a, lessThan(1));
        expect(dark.a, greaterThan(0));
        expect(dark.a, lessThan(1));

        lightSoft.add(light);
        darkSoft.add(dark);
      }

      expect(lightSoft, hasLength(MobileHostBadgeColor.values.length));
      expect(darkSoft, hasLength(MobileHostBadgeColor.values.length));
    });
  });
}
