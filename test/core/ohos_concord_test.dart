import 'dart:convert';

import 'package:fl_clash/common/task.dart';
import 'package:fl_clash/core/method.dart';
import 'package:fl_clash/core/ohos_concord.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yaml/yaml.dart';

void main() {
  test(
    'the applied profile keeps the imported proxies and routing rules',
    () async {
      const document = '''
proxies:
  - {name: Example, type: socks5, server: 192.0.2.1, port: 1080}
proxy-groups:
  - {name: Select, type: select, proxies: [Example]}
proxy-providers:
  Local:
    type: inline
    payload: [{name: Backup, type: socks5, server: 192.0.2.2, port: 1080}]
rules:
  - DOMAIN,example.com,Select
  - MATCH,DIRECT
sub-rules:
  nested: ["MATCH,Select"]
''';
      final core = OhosConcord((request) async {
        final result = switch (request['method']) {
          'profile.inspect' => {
            'config': <String, Object?>{'mode': 'rule'},
            'proxies': 1,
            'proxyGroups': 1,
            'rules': 2,
          },
          'profile.preview' => {'document': document},
          _ => <String, Object?>{},
        };
        return {'id': request['id'], 'result': result};
      }, (_) {});

      final response = await core.invoke(
        const CoreMethodCall(
          method: CoreMethod.getConfig,
          arguments: '/app/files/profiles/example.yaml',
        ),
      );
      final config = response.unwrap<Map<String, dynamic>>()!;
      final applied = await makeRealProfileTask(
        MakeRealProfileState(
          profilesPath: '/app/files/profiles',
          profileId: 1,
          rawConfig: {...config, 'rules': config['rule']}..remove('rule'),
          realPatchConfig: const PatchClashConfig(),
          overrideDns: false,
          overrideNtp: false,
          appendSystemDns: false,
          proxyGroups: const [],
          rules: const [],
          addedRules: const [],
          defaultUA: 'FlClash-Test',
        ),
      );
      final yaml = loadYaml(applied.yaml) as YamlMap;
      expect(yaml['proxies'], [containsPair('name', 'Example')]);
      expect(yaml['proxy-groups'][0]['proxies'], ['Example']);
      expect(yaml['proxy-providers']['Local']['payload'][0]['name'], 'Backup');
      expect(yaml['rules'], ['DOMAIN,example.com,Select', 'MATCH,DIRECT']);
      expect(yaml['sub-rules']['nested'], ['MATCH,Select']);
    },
  );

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

  test('Concord proxy groups decode into the selectable app entries', () async {
    final core = OhosConcord(
      (request) async => {
        'id': request['id'],
        'result': request['method'] == 'proxy.groups'
            ? {
                'order': ['GLOBAL', 'Select'],
                'groups': [
                  {
                    'name': 'GLOBAL',
                    'type': 'Selector',
                    'hidden': true,
                    'all': ['DIRECT', 'Select'],
                    'testUrl': '',
                  },
                  {
                    'name': 'Select',
                    'type': 'Selector',
                    'hidden': false,
                    'now': 'Example',
                    'all': ['Example', 'DIRECT'],
                    'testUrl': 'https://example.com/',
                  },
                ],
                'nodes': [
                  {'name': 'Example', 'type': 'Socks5'},
                  {'name': 'DIRECT', 'type': 'Direct'},
                ],
              }
            : <String, Object?>{},
      },
      (_) {},
    );

    final response = await core.invoke(
      const CoreMethodCall(method: CoreMethod.getProxies),
    );
    final groups = await buildGroups(
      ComputeGroupsState(
        proxiesData: ProxiesData.fromJson(
          response.unwrap<Map<String, Object?>>()!,
        ),
        sortType: ProxiesSortType.none,
        delayMap: const {},
        selectedMap: const {},
        defaultTestUrl: 'https://example.com/',
      ),
    );
    final group = groups.singleWhere((item) => item.name == 'Select');
    expect(group.hidden, isFalse);
    expect(group.now, 'Example');
    expect(group.all.map((node) => node.name), ['Example', 'DIRECT']);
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
