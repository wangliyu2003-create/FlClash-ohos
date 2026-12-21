import 'dart:convert';

import 'package:fl_clash/core/method.dart';
import 'package:fl_clash/core/ohos_concord.dart';
import 'package:fl_clash/models/models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('applies the existing profile and selected proxies', () async {
    final requests = <Map<String, Object?>>[];
    final core = OhosConcord((request) async {
      requests.add(request);
      return {'id': request['id'], 'result': <String, Object?>{}};
    }, (_) {});

    final initialized = await core.invoke(
      const CoreMethodCall(
        method: CoreMethod.initClash,
        arguments: {'home-dir': '/app/files', 'version': 26},
      ),
    );
    expect(initialized.unwrap<bool>(), isTrue);

    final applied = await core.invoke(
      const CoreMethodCall(
        method: CoreMethod.setupConfig,
        arguments: {
          'selected-map': {'Select': 'Osaka'},
          'test-url': 'https://example.com/',
        },
      ),
    );
    expect(applied.unwrap<String>(), isEmpty);
    expect(requests.map((request) => request['method']), [
      'core.hello',
      'core.init',
      'config.apply',
    ]);
    final params = requests.last['params'] as Map;
    final source = params['source'] as Map;
    expect((source['whole'] as Map)['selection'], {'Select': 'Osaka'});
    expect((source['whole'] as Map)['options'], {
      'testUrl': 'https://example.com/',
    });
  });

  test(
    'translates traffic snapshots and cancels the original stream request',
    () async {
      final requests = <Map<String, Object?>>[];
      final events = <CoreEvent>[];
      final core = OhosConcord((request) async {
        requests.add(request);
        if (request['id'] == null) return null;
        return {
          'id': request['id'],
          'result': request['method'] == 'traffic.watch'
              ? {
                  'sub': 91,
                  'snapshot': {
                    'up': 4,
                    'down': 8,
                    'totalUp': 40,
                    'totalDown': 80,
                  },
                }
              : <String, Object?>{},
        };
      }, events.add);

      final rate = await core.invoke(
        const CoreMethodCall(method: CoreMethod.getTraffic),
      );
      expect(rate.result, {'up': 4, 'down': 8});
      await core.onFrame(
        json.encode({
          'method': r'$/event',
          'params': {
            'sub': 91,
            'data': [
              {'up': 2, 'down': 3, 'totalUp': 42, 'totalDown': 83},
            ],
          },
        }),
      );
      final total = await core.invoke(
        const CoreMethodCall(method: CoreMethod.getTotalTraffic),
      );
      expect(total.result, {'up': 42, 'down': 83});

      await core.invoke(const CoreMethodCall(method: CoreMethod.shutdown));
      final watch = requests.singleWhere(
        (request) => request['method'] == 'traffic.watch',
      );
      final cancel = requests.singleWhere(
        (request) => request['method'] == r'$/cancel',
      );
      expect(cancel['params'], {'id': watch['id']});
      expect(events, isEmpty);
    },
  );
}
