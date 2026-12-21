import 'dart:async';
import 'dart:convert';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/core/event.dart';
import 'package:fl_clash/core/method.dart';
import 'package:fl_clash/core/ohos_concord.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

final _utf8JsonDecoder = utf8.decoder.fuse(json.decoder);

Object? _decodeUtf8Json(Uint8List data) => _utf8JsonDecoder.convert(data);

Future<Object?> _decodeResponse(Uint8List data) async {
  if (data.length < 51200) {
    return _decodeUtf8Json(data);
  }
  return compute(_decodeUtf8Json, data);
}

abstract mixin class ServiceListener {
  void onServiceEvent(CoreEvent event) {}
}

class Service {
  static Service? _instance;
  late MethodChannel methodChannel;

  final ObserverList<ServiceListener> _listeners =
      ObserverList<ServiceListener>();
  OhosConcord? _concord;

  factory Service() {
    _instance ??= Service._internal();
    return _instance!;
  }

  Service._internal() {
    methodChannel = const MethodChannel('$packageName/service');
    if (system.isOhos) {
      _concord = OhosConcord((frame) => _invokeJson(frame), _dispatchEvent);
    }
    methodChannel.setMethodCallHandler((call) async {
      switch (call.method) {
        case 'event':
          final data = call.arguments as String? ?? '';
          final concord = _concord;
          if (concord != null) {
            await concord.onFrame(data);
            return;
          }
          final methodCall = CoreMethodCall.fromJson(
            Map<String, Object?>.from(json.decode(data) as Map),
          );
          for (final event in coreEventsFromData(methodCall.arguments)) {
            _dispatchEvent(event);
          }
          break;
        default:
          throw MissingPluginException();
      }
    });
  }

  void _dispatchEvent(CoreEvent event) {
    for (final listener in List.of(_listeners)) {
      try {
        listener.onServiceEvent(event);
      } catch (error) {
        commonPrint.log(
          'Unable to dispatch Core event ${event.type.name}: $error',
          logLevel: LogLevel.error,
        );
      }
    }
  }

  Future<Object?> _invokeJson(Object value) async {
    final data = await methodChannel.invokeMethod<Uint8List>(
      'invokeMethod',
      json.encode(value),
    );
    if (data == null) {
      return null;
    }
    return _decodeResponse(data);
  }

  Future<CoreMethodResponse?> invokeMethod(CoreMethodCall call) async {
    final concord = _concord;
    if (concord != null) return concord.invoke(call);
    final response = await _invokeJson(call);
    return response == null
        ? null
        : CoreMethodResponse.fromJson(response as Map<String, dynamic>);
  }

  Future<bool> start() async {
    return await methodChannel.invokeMethod<bool>('start') ?? false;
  }

  Future<bool> stop() async {
    return await methodChannel.invokeMethod<bool>('stop') ?? false;
  }

  Future<String> init() async {
    return await methodChannel.invokeMethod<String>('init') ?? '';
  }

  Future<String> syncState(SharedState state) async {
    return await methodChannel.invokeMethod<String>(
          'syncState',
          json.encode(state),
        ) ??
        '';
  }

  Future<bool> shutdown() async {
    try {
      return await methodChannel.invokeMethod<bool>('shutdown') ?? true;
    } finally {
      _concord?.reset();
    }
  }

  Future<DateTime?> getRunTime() async {
    final ms = await methodChannel.invokeMethod<int>('getRunTime') ?? 0;
    if (ms == 0) {
      return null;
    }
    return DateTime.fromMillisecondsSinceEpoch(ms);
  }

  bool get hasListeners {
    return _listeners.isNotEmpty;
  }

  void addListener(ServiceListener listener) {
    _listeners.add(listener);
  }

  void removeListener(ServiceListener listener) {
    _listeners.remove(listener);
  }
}

Service? get service => system.isAndroid || system.isOhos ? Service() : null;
