import 'dart:async';
import 'dart:convert';

import 'package:fl_clash/common/yaml.dart';
import 'package:fl_clash/models/models.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:path/path.dart' as p;

import 'method.dart';

typedef _Json = Map<String, Object?>;
typedef ConcordSend = Future<Object?> Function(_Json);

class OhosConcord {
  OhosConcord(this._send, this._emit);

  final ConcordSend _send;
  final void Function(CoreEvent) _emit;
  final _watchIds = <String, ({int requestId, int subscription})>{};
  final _pendingWatches = <String, Future<_Json>>{};
  final _traffic = <bool, _Json>{};
  final _connections = <int, _Json>{};
  Future<_Json>? _hello;
  int _nextId = 0;
  String? _home;
  _Json? _route;
  _Json _host = {};

  Future<CoreMethodResponse> invoke(CoreMethodCall call) async {
    try {
      await (_hello ??= _request('core.hello', {
        'protocol': {'min': 1, 'max': 1},
        'client': {'name': 'FlClash-ohos', 'version': '0.8.99'},
      }));
      return CoreMethodResponse(id: call.id, result: await _invoke(call));
    } on CoreMethodException catch (error) {
      if (error.isCoreUnavailable) reset();
      return CoreMethodResponse(
        id: call.id,
        error: CoreMethodError(code: error.code, message: error.message),
      );
    }
  }

  void reset() {
    _hello = null;
    _home = null;
    _watchIds.clear();
    _pendingWatches.clear();
    _traffic.clear();
    _connections.clear();
    _route = null;
    _host = {};
  }

  Future<_Json> _request(
    String method, [
    _Json params = const {},
    int? requestId,
  ]) async {
    final id = requestId ?? ++_nextId;
    final response = await _send({
      'jsonrpc': '2.0',
      'id': id,
      'method': method,
      'params': params,
    });
    if (response is! Map || response['id'] != id) {
      throw const CoreMethodException(
        code: 'transport_disconnected',
        message: 'Concord did not answer the current request',
      );
    }
    final error = _object(response['error']);
    if (error.isNotEmpty) {
      final message = error['message']?.toString() ?? method;
      final data = _object(error['data']);
      throw CoreMethodException(
        code:
            message == 'Concord session is unavailable' ||
                message == 'Concord session closed'
            ? 'transport_disconnected'
            : data['code']?.toString() ?? 'concord_error',
        message: message,
        details: error['data'],
      );
    }
    return _object(response['result']);
  }

  Future<void> _notify(String method, _Json params) async {
    await _send({'jsonrpc': '2.0', 'method': method, 'params': params});
  }

  Future<_Json> _watch(String key, String method, [_Json params = const {}]) {
    if (_watchIds.containsKey(key)) return Future.value({});
    return _pendingWatches.putIfAbsent(key, () async {
      try {
        final requestId = ++_nextId;
        final response = await _request(method, {
          ...params,
          'credit': 0,
        }, requestId);
        final sub = response['sub'] as int;
        _watchIds[key] = (requestId: requestId, subscription: sub);
        final snapshot = _object(response['snapshot']);
        if (key == 'connection.watch') {
          _connections
            ..clear()
            ..addEntries(
              _objects(
                snapshot['connections'],
              ).map((row) => MapEntry(row['id'] as int, row)),
            );
        } else if (key.startsWith('traffic.')) {
          _traffic[key == 'traffic.true'] = snapshot;
        } else if (key == 'route.watch') {
          _route = snapshot;
        }
        await _notify(r'$/credit', {'sub': sub, 'n': 2});
        return snapshot;
      } finally {
        _pendingWatches.remove(key);
      }
    });
  }

  Future<void> _unwatch(String key) async {
    await _pendingWatches[key];
    final watch = _watchIds.remove(key);
    if (watch != null) await _notify(r'$/cancel', {'id': watch.requestId});
  }

  Future<Object?> _invoke(CoreMethodCall call) async {
    final args = call.arguments;
    final fields = _object(args);
    switch (call.method) {
      case CoreMethod.initClash:
        final home = fields['home-dir'] as String;
        await _request('core.init', {
          'home': home,
          'sdkInt': fields['version'],
        });
        _home = home;
        return true;
      case CoreMethod.getIsInit:
        return _home != null;
      case CoreMethod.forceGc:
        await _request('core.releaseMemory');
        return true;
      case CoreMethod.shutdown:
        await _request('engine.stop');
        for (final key in _watchIds.keys.toList()) {
          await _unwatch(key);
        }
        _home = null;
        return true;
      case CoreMethod.validateConfig:
        final result = await _request('config.validate', {
          'profile': {'path': args},
        });
        return _objects(
          result['issues'],
        ).map((issue) => issue['message']).join('\n');
      case CoreMethod.validateProxies:
        final proxies = args as List;
        final result = await _request('validate.proxies', {'proxies': proxies});
        final messages = List<String>.filled(proxies.length, '');
        for (final issue in _objects(result['issues'])) {
          messages[issue['index'] as int] = issue['message'] as String;
        }
        return messages;
      case CoreMethod.getConfig:
        // Inspection returns counts for the nodes, groups and rules. The
        // configuration writer needs the complete document to keep them.
        final preview = await _request('profile.preview', {
          'compose': {
            'source': {'path': args},
          },
          'document': true,
        });
        final document = preview['document'];
        if (document is! String) {
          throw const CoreMethodException(
            code: 'empty_result',
            message: 'Concord did not return the full profile document',
          );
        }
        return compute(_profileConfig, document);
      case CoreMethod.dumpRuleSet:
        return (await _request('ruleSet.dump', {
              'profile': {'path': args},
            }))['text'] ??
            '';
      case CoreMethod.setupConfig:
        final home = _home;
        if (home == null) return 'Concord has not been initialized';
        final result = await _request('config.apply', {
          'source': {
            'whole': {
              'path': p.join(home, 'config.yaml'),
              'selection': fields['selected-map'] ?? const {},
              'options': {'testUrl': fields['test-url'] ?? ''},
              if (_host.isNotEmpty) 'host': _host,
            },
          },
        });
        for (final warning in _objects(result['warnings'])) {
          _emitLog(
            'warning',
            '${warning['path'] ?? ''} ${warning['message'] ?? ''}'.trim(),
          );
        }
        return '';
      case CoreMethod.updateConfig:
        final controller = fields['external-controller'];
        if (controller is String) {
          _host = {'externalController': controller};
        }
        final geo = _object(fields['geox-url']);
        await _request('config.patch', {
          ..._host,
          'mixedPort': fields['mixed-port'],
          'allowLan': fields['allow-lan'],
          'mode': fields['mode'],
          'logLevel': fields['log-level'],
          'ipv6': fields['ipv6'],
          'tcpConcurrent': fields['tcp-concurrent'],
          'unifiedDelay': fields['unified-delay'],
          'authentication': fields['authentication'],
          'geoAutoUpdate': fields['geo-auto-update'],
          'geoUpdateInterval': fields['geo-update-interval'],
          'geoxUrl': {
            for (final entry in geo.entries)
              entry.key.toLowerCase(): entry.value,
          },
        });
        return '';
      case CoreMethod.getProxies:
        return _proxies(await _request('proxy.groups'));
      case CoreMethod.changeProxy:
        return _request('proxy.select', {
          'group': fields['group-name'],
          'proxy': fields['proxy-name'],
        });
      case CoreMethod.asyncTestDelay:
        return _request('delay.test', {
          'proxy': fields['proxy-name'],
          'url': fields['test-url'],
          'timeout': fields['timeout'],
        });
      case CoreMethod.probe:
      case CoreMethod.outboundIp:
        final single = call.method == CoreMethod.probe;
        final result = await _request('probe.outboundIp', {
          'proxy': fields['proxy-name'] ?? '',
          'urls': single ? [fields['url']] : fields['urls'],
          'timeout': fields['timeout'],
        });
        return _routeFields(result);
      case CoreMethod.serviceCheck:
        final checked = await _request('probe.services', {
          'proxy': fields['proxy-name'] ?? '',
          'names': fields['names'],
          'timeout': fields['timeout'],
        });
        return _objects(checked['items'])
            .map(
              (item) => {
                ..._routeFields(item),
                'checked-at': item['checkedAt'],
              },
            )
            .toList();
      case CoreMethod.getTraffic:
      case CoreMethod.getTotalTraffic:
        final onlyProxy = args == true;
        await _watch('traffic.$onlyProxy', 'traffic.watch', {
          'onlyProxy': onlyProxy,
        });
        final traffic = _traffic[onlyProxy] ?? const {};
        final total = call.method == CoreMethod.getTotalTraffic;
        return {
          'up': traffic[total ? 'totalUp' : 'up'],
          'down': traffic[total ? 'totalDown' : 'down'],
        };
      case CoreMethod.resetTraffic:
        await _request('traffic.reset');
        _traffic.clear();
        return null;
      case CoreMethod.getConnections:
      case CoreMethod.getConnectionCount:
        await _watch('connection.watch', 'connection.watch');
        if (call.method == CoreMethod.getConnectionCount)
          return _connections.length;
        return {'connections': _connections.values.map(_connection).toList()};
      case CoreMethod.closeConnections:
        await _request('connection.close', {'all': true});
        return true;
      case CoreMethod.closeConnection:
        final id = int.tryParse(args.toString());
        if (id == null) return false;
        await _request('connection.close', {
          'ids': [id],
        });
        return true;
      case CoreMethod.resetConnections:
        await _request('network.reset');
        return true;
      case CoreMethod.getExternalProviders:
        return _objects(
          (await _request('provider.list'))['providers'],
        ).map(_provider).toList();
      case CoreMethod.getExternalProvider:
        final provider = await _request('provider.get', {'name': args});
        return provider.isEmpty ? null : _provider(provider);
      case CoreMethod.updateGeoData:
        await _request('geo.update', {'type': args.toString().toUpperCase()});
        return '';
      case CoreMethod.updateExternalProvider:
        await _request('provider.update', {'name': args});
        return '';
      case CoreMethod.sideLoadExternalProvider:
        await _request('provider.sideLoad', {
          'name': fields['providerName'],
          'data': fields['data'],
        });
        return '';
      case CoreMethod.startLog:
        await _watch('log.watch', 'log.watch', {'ignoreLogLevel': true});
        await _watch('dns.watch', 'dns.watch');
        await _watch('events.watch', 'events.watch');
        await _watch('connection.watch', 'connection.watch');
        return null;
      case CoreMethod.stopLog:
        await _unwatch('log.watch');
        await _unwatch('dns.watch');
        return true;
      case CoreMethod.startListener:
        await _request('engine.start');
        await _watch('events.watch', 'events.watch');
        return true;
      case CoreMethod.stopListener:
        await _request('engine.stop');
        return true;
      case CoreMethod.getMemoryStats:
        final stats = await _request('core.stats', {'view': 'summary'});
        final process = _object(stats['process']);
        return {
          'rss': stats['rss'],
          'heapInuse': process['nativeHeapInUseBytes'],
        };
      case CoreMethod.crash:
        await _request('debug.crash');
        return true;
      case CoreMethod.clearEffect:
        await _request('profile.clearEffect', {'profileId': args});
        return '';
      case CoreMethod.updateDns:
        await _request('network.update', {
          'dnsServers': args
              .toString()
              .split(',')
              .where((item) => item.isNotEmpty)
              .toList(),
        });
        return null;
      case CoreMethod.watchRoute:
        if (args == true) {
          await _watch('route.watch', 'route.watch');
        } else {
          await _unwatch('route.watch');
        }
        return _route == null ? null : _routeSnapshot(_route!);
      case CoreMethod.message:
        return null;
    }
  }

  Future<void> onFrame(String frame) async {
    final message = _object(json.decode(frame));
    if (message['method'] != r'$/event') return;
    final params = _object(message['params']);
    final sub = params['sub'];
    String? key;
    for (final entry in _watchIds.entries) {
      if (entry.value.subscription == sub) {
        key = entry.key;
        break;
      }
    }
    if (key == null) return;
    if (params['resync'] == true) {
      _watchIds.remove(key);
      await _watch(key, key);
      return;
    }
    for (final item in _objects(params['data'])) {
      switch (key) {
        case 'traffic.true':
        case 'traffic.false':
          _traffic[key == 'traffic.true'] = item;
        case 'route.watch':
          _route = item;
          _event('routeChanged', await _routeSnapshot(item));
        case 'log.watch':
          _emitLog(
            item['level']?.toString() ?? 'info',
            item['text']?.toString() ?? '',
          );
        case 'dns.watch':
          _event('dns', {...item, 'time': _time(item['time'])});
        case 'events.watch':
          if (item['type'] == 'delay') {
            _event('delay', item);
          } else if (item['type'] == 'resourceUpdate') {
            if (item['kind'] == 'geo') {
              _event('geoUpdate', {
                'type': item['name'],
                'updating': item['phase'] == 'updating',
                'skipped': item['phase'] == 'unchanged',
                'error': item['error'],
              });
            } else if (item['phase'] == 'updated') {
              _event('loaded', item['name']);
            }
          }
        case 'connection.watch':
          for (final row in _objects(item['opened'])) {
            _connections[row['id'] as int] = row;
            _event('request', _connection(row));
          }
          for (final counter in _objects(item['counters'])) {
            final row = _connections[counter['id']];
            if (row != null) row.addAll(counter);
          }
          for (final id in (item['closed'] as List? ?? const [])) {
            _connections.remove(id);
          }
      }
    }
    await _notify(r'$/credit', {'sub': sub, 'n': 1});
  }

  Future<_Json> _routeSnapshot(_Json route) async {
    final general = await _request('config.general');
    return {..._routeFields(route), 'picks': general['selections'] ?? const {}};
  }

  void _emitLog(String level, String text) => _event('log', {
    'LogLevel': level,
    'Payload': text,
    'dateTime': DateTime.now().toIso8601String(),
  });

  void _event(String type, Object? data) =>
      _emit(CoreEvent.fromJson({'type': type, 'data': data}));
}

_Json _profileConfig(String document) {
  final config = yaml.decode(document);
  if (config is! _Json) {
    throw const CoreMethodException(
      code: 'invalid_result',
      message: 'Concord returned a profile that is not a YAML mapping',
    );
  }
  // CoreController reads the legacy wire key before building the runtime YAML.
  if (config.containsKey('rules')) {
    config['rule'] = config.remove('rules');
  }
  return config;
}

_Json _object(Object? value) => value is Map ? _Json.from(value) : {};

Iterable<_Json> _objects(Object? value) =>
    value is List ? value.whereType<Map>().map(_Json.from) : const [];

String _time(Object? value) =>
    DateTime.fromMillisecondsSinceEpoch(value as int? ?? 0).toIso8601String();

_Json _routeFields(_Json item) => {
  ...item,
  'core-epoch': item['epoch'],
  'picks-version': item['version'],
};

_Json _proxies(_Json result) => {
  'all': result['order'] ?? const [],
  'proxies': {
    for (final node in _objects(result['nodes'])) node['name'] as String: node,
    for (final group in _objects(result['groups']))
      group['name'] as String: {
        ...group,
        'all': group['all'] ?? const [],
        'testUrl': group['testUrl'],
      },
  },
};

_Json _provider(_Json item) {
  final info = _object(item['subscriptionInfo']);
  return {
    ...item,
    'type': item['type'] == 'rule' ? 'Rule' : 'Proxy',
    'vehicle-type': item['vehicleType'],
    'update-at': _time(item['updatedAt']),
    if (info.isNotEmpty)
      'subscription-info': {
        'Upload': info['upload'],
        'Download': info['download'],
        'Total': info['total'],
        'Expire': info['expire'],
      },
  };
}

_Json _connection(_Json row) => {
  ...row,
  'id': row['id'].toString(),
  'start': _time(row['start']),
  'metadata': {
    'network': row['network'],
    'sourceIP': row['sourceIp'],
    'sourcePort': row['sourcePort']?.toString(),
    'destinationIP': row['destinationIp'],
    'destinationPort': row['destinationPort']?.toString(),
    'host': row['host'],
    'dnsMode': row['dnsMode'],
    'remoteDestination': row['remoteDestination'],
    'sourceGeoIP': row['sourceGeoIp'],
    'destinationGeoIP': row['destinationGeoIp'],
    'destinationIPASN': row['destinationAsn'],
    'sourceIPASN': row['sourceAsn'],
    'specialRules': row['specialRules'],
    'specialProxy': row['specialProxy'],
  },
};
