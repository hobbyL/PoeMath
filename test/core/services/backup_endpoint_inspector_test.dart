import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:poemath/core/services/backup_service.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/hive/hive_value_snapshot.dart';
import 'package:poemath/data/models/image_generation_config.dart';
import 'package:poemath/data/models/llm_provider_config.dart';

import '../../helpers/hive_test_helper.dart';

LlmProviderConfig _provider(String id, String url, {String name = ''}) =>
    LlmProviderConfig(id: id, name: name, baseUrl: url, model: 'model-1');

String _backup(Map<String, Object?> settings) =>
    jsonEncode({'version': 1, 'settings': settings});

Map<String, Object> _changes(LlmEndpointChangeSet? changes) => {
  'added': changes!.added,
  'changed': [
    for (final change in changes.changed)
      [change.label, change.from, change.to],
  ],
  'removed': changes.removed,
  'isEmpty': changes.isEmpty,
};

Map<dynamic, String> _snapshot(Box<dynamic> box) => {
  for (final entry in box.toMap().entries)
    entry.key: HiveValueSnapshot.encode(entry.value),
};

void main() {
  test('Hive 未初始化时无效 JSON、非对象或缺少设置仍可只读探测', () {
    for (final payload in [
      'not json',
      '[]',
      '{"version":1}',
      '{"settings":[]}',
    ]) {
      expect(BackupService.detectLlmEndpointChanges(payload), isNull);
    }
  });

  group('真实设置的地址预检', () {
    setUp(setUpHiveForTesting);
    tearDown(tearDownHiveForTesting);

    test('普通和生图厂商同 ID 独立比较，预览按次读取重开后的本机配置', () async {
      await HiveBoxes.settings.putAll({
        'llm_providers': LlmProviderConfig.encodeList([
          _provider('shared', 'https://chat.example:8443/v1'),
          _provider('removed-chat', 'https://old-chat.example/v1'),
        ]),
        ImageGenerationProviderConfig.providersSettingsKey:
            ImageGenerationProviderConfig.encodeProviders([
              _provider('shared', 'https://image.example:8443/v1'),
              _provider('removed-image', 'https://old-image.example/v1'),
            ]),
      });
      final incoming = <String, Object?>{
        'llm_providers': LlmProviderConfig.encodeList([
          _provider('shared', 'https://chat.example:9443/v1', name: '  文本服务  '),
          _provider('new-chat', 'https://new-chat.example/v1'),
        ]),
        'llm_base_url': 'https://ignored-legacy.example/v1',
        ImageGenerationProviderConfig.providersSettingsKey:
            ImageGenerationProviderConfig.encodeProviders([
              _provider('shared', 'https://image.example:9443/v1'),
              _provider('new-image', 'https://new-image.example/v1'),
            ]),
      };
      final payload = _backup(incoming);
      final backup = BackupService();
      final preview = backup.inspectJson(payload);
      expect(preview.json, payload);
      expect(_changes(preview.endpointChanges), {
        'added': ['new-chat.example', 'new-image.example'],
        'changed': [
          ['文本服务', 'chat.example:8443', 'chat.example:9443'],
          ['图片生成', 'image.example:8443', 'image.example:9443'],
        ],
        'removed': ['old-chat.example', 'old-image.example'],
        'isEmpty': false,
      });

      await HiveBoxes.close();
      await HiveBoxes.init();
      await HiveBoxes.settings.putAll(incoming);
      expect(_changes(backup.inspectJson(payload).endpointChanges), {
        'added': <String>[],
        'changed': <Object>[],
        'removed': <String>[],
        'isEmpty': true,
      });
      // 原预览仍描述其检查当时的差异，不被后续读取覆盖。
      expect(preview.endpointChanges!.added, [
        'new-chat.example',
        'new-image.example',
      ]);
    });

    test('旧配置预检保持原始值与缺键状态，不触发迁移、活动配置修复或写入事件', () async {
      await HiveBoxes.settings.putAll({
        'llm_base_url': ' https://old-chat.example/v1 ',
        'llm_model': 'legacy-model',
        'llm_active_provider_id': 'missing',
        ImageGenerationProviderConfig.settingsKey:
            const JsonEncoder.withIndent('  ').convert({
              'name': '旧图片服务',
              'baseUrl': 'https://old-image.example/v1',
              'model': 'image-model',
            }),
        ImageGenerationProviderConfig.activeProviderSettingsKey:
            'missing-image',
      });
      final settingsBefore = _snapshot(HiveBoxes.settings);
      final metaBefore = _snapshot(HiveBoxes.meta);
      final events = <BoxEvent>[];
      final subscriptions = [
        HiveBoxes.settings.watch().listen(events.add),
        HiveBoxes.meta.watch().listen(events.add),
      ];
      final payload = _backup({
        'llm_providers': '{"broken":true}',
        'llm_base_url': 'https://new-chat.example/v1',
        ImageGenerationProviderConfig.settingsKey: {
          'name': '新图片服务',
          'baseUrl': 'https://new-image.example/v1',
          'model': 'image-model',
        },
      });
      try {
        for (var attempt = 0; attempt < 2; attempt++) {
          expect(
            _changes(BackupService().inspectJson(payload).endpointChanges),
            {
              'added': <String>[],
              'changed': [
                ['默认服务地址', 'old-chat.example', 'new-chat.example'],
                ['新图片服务', 'old-image.example', 'new-image.example'],
              ],
              'removed': <String>[],
              'isEmpty': false,
            },
          );
        }
        await Future<void>.delayed(Duration.zero);
        expect(events, isEmpty);
        expect(_snapshot(HiveBoxes.settings), settingsBefore);
        expect(_snapshot(HiveBoxes.meta), metaBefore);
      } finally {
        for (final subscription in subscriptions) {
          await subscription.cancel();
        }
      }
    });
  });
}
