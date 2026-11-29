import 'dart:async';

import 'package:pigcode_transport/pigcode_transport.dart';

import 'sidebar_models.dart';

const localHostId = 'local';

class MobileRpcFailure implements Exception {
  const MobileRpcFailure(this.problem);
  final MobileRpcProblem problem;
}

abstract interface class HostRequests {
  Stream<Map<String, dynamic>> get notifications;
  Future<Object?> call(String method, Map<String, Object?> params);
}

/// 按目标主机隔离 RPC 调用与服务端通知：
/// - `local` 直通当前连接，并屏蔽 `host.event` / `hosts.changed` 控制帧；
/// - 远端主机自动封装为 `host.rpc`，并从 `host.event` 解包归属该主机的通知。
class ScopedHostRequests implements HostRequests {
  ScopedHostRequests(this._root, this.hostId) {
    if (hostId.isEmpty) {
      throw ArgumentError.value(hostId, 'hostId', 'must not be empty');
    }
  }

  final HostRequests _root;
  final String hostId;

  bool get isLocal => hostId == localHostId;

  @override
  Stream<Map<String, dynamic>> get notifications {
    if (isLocal) {
      return _root.notifications.where((event) {
        final method = event['method'];
        return method != 'host.event' && method != 'hosts.changed';
      });
    }
    return _root.notifications.expand((event) sync* {
      if (event['method'] != 'host.event') return;
      final params = event['params'];
      if (params is! Map<String, dynamic>) return;
      if (params['hostId'] != hostId) return;
      final innerMethod = params['method'];
      final innerParams = params['params'];
      if (innerMethod is! String || innerMethod.isEmpty) return;
      if (innerParams is! Map<String, dynamic>) return;
      yield <String, dynamic>{
        'jsonrpc': '2.0',
        'method': innerMethod,
        'params': innerParams,
      };
    });
  }

  @override
  Future<Object?> call(String method, Map<String, Object?> params) {
    if (isLocal) return _root.call(method, params);
    return _root.call('host.rpc', {
      'hostId': hostId,
      'method': method,
      'params': params,
    });
  }
}

/// One receiver owns the encrypted link after authentication. Replies remain
/// associated with their caller even when sidebar notifications arrive between them.
class HostRpc implements HostRequests {
  HostRpc(this._link) {
    unawaited(_receive());
  }

  final SecureLink _link;
  final _pending = <String, Completer<Object?>>{};
  final _notifications = StreamController<Map<String, dynamic>>.broadcast();
  final _done = Completer<void>();
  bool _revoked = false;
  int _nextId = 0;

  Future<void> get done => _done.future;
  bool get revoked => _revoked;

  @override
  Stream<Map<String, dynamic>> get notifications => _notifications.stream;

  @override
  Future<Object?> call(String method, Map<String, Object?> params) async {
    if (_notifications.isClosed) throw const ConnectionFailure('closed');
    final id = 'phone-${++_nextId}';
    final response = Completer<Object?>();
    _pending[id] = response;
    final result = response.future.timeout(const Duration(seconds: 8));
    unawaited(
      _link
          .send({
            'jsonrpc': '2.0',
            'id': id,
            'method': method,
            'params': params,
          })
          .catchError((Object error, StackTrace stack) {
            if (!response.isCompleted) response.completeError(error, stack);
          }),
    );
    try {
      return await result;
    } finally {
      _pending.remove(id);
    }
  }

  Future<void> _receive() async {
    try {
      while (true) {
        final value = await _link.receive(timeout: null);
        if (value['jsonrpc'] != '2.0') continue;
        final id = value['id'];
        if (id == null && value['method'] is String) {
          _notifications.add(value);
          continue;
        }
        final reply = _pending.remove(id);
        if (reply == null || reply.isCompleted) continue;
        _resolve(reply, value);
      }
    } on ConnectionFailure catch (failure) {
      _revoked = failure.code == 'device-revoked';
    } finally {
      for (final reply in _pending.values) {
        if (!reply.isCompleted) {
          reply.completeError(
            ConnectionFailure(_revoked ? 'device-revoked' : 'closed'),
          );
        }
      }
      _pending.clear();
      unawaited(_notifications.close());
      _done.complete();
    }
  }

  void _resolve(Completer<Object?> reply, Map<String, dynamic> value) {
    try {
      if (value['error'] case final Map<String, dynamic> error) {
        reply.completeError(MobileRpcFailure(MobileRpcProblem.fromJson(error)));
      } else {
        reply.complete(value['result']);
      }
    } catch (error, stack) {
      reply.completeError(error, stack);
    }
  }
}
