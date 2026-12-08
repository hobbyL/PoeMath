import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/services/backup_history_service.dart';
import 'package:poemath/core/services/restore_coordinator.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/hive/hive_value_snapshot.dart';
import 'package:poemath/data/models/image_generation_config.dart';
import 'package:poemath/data/providers/backup_protection_providers.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/features/profile/widgets/backup_import_flow.dart';

import '../../helpers/hive_test_helper.dart';
import '../../helpers/parent_access_test_helper.dart';

void main() {
  testWidgets('预览后仍需确认普通和生图服务地址，取消不开始恢复或创建保护快照', (tester) async {
    late Directory root;
    late String settingsBefore;
    late String metaBefore;
    await tester.runAsync(() async {
      await setUpHiveForTesting();
      await unlockParentForTesting();
      root = await Directory.systemTemp.createTemp('endpoint_cancel_');
      await HiveBoxes.settings.put('theme_mode', 'dark');
      settingsBefore = HiveValueSnapshot.encode(HiveBoxes.settings.toMap());
      metaBefore = HiveValueSnapshot.encode(HiveBoxes.meta.toMap());
    });
    addTearDown(
      () => tester.runAsync(() async {
        lockParentForTesting();
        await root.delete(recursive: true);
        await tearDownHiveForTesting();
      }),
    );
    final payload = jsonEncode({
      'version': 1,
      'settings': {
        'theme_mode': 'light',
        'llm_base_url': 'https://new-chat.example/v1',
        ImageGenerationProviderConfig.settingsKey:
            const ImageGenerationProviderConfig(
              name: '图片服务',
              baseUrl: 'https://new-image.example:8443/v1',
              model: 'image-model',
            ).encode(),
      },
    });
    var restoreAttempts = 0;
    Future<RestoreResult?>? pending;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          backupHistoryProvider.overrideWith(
            (ref) => BackupHistoryService(
              backup: ref.read(backupServiceProvider),
              keyProvider: () async => List<int>.generate(32, (i) => i),
              directoryProvider: () async => root,
            ),
          ),
          restoreCoordinatorProvider(null).overrideWith(
            (ref) => RestoreCoordinator(
              backup: ref.read(backupServiceProvider),
              history: ref.read(backupHistoryProvider),
              assistantBarrier: (action) {
                restoreAttempts++;
                return action();
              },
              reconcile: () async => true,
              invalidate: () {},
            ),
          ),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => TextButton(
                onPressed: () {
                  pending = previewAndRestoreBackup(context, ref, payload);
                },
                child: const Text('导入'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('导入'));
    await tester.pumpAndSettle();
    expect(find.text('备份预览'), findsOneWidget);
    expect(find.text('新增：new-chat.example'), findsOneWidget);
    expect(find.text('新增：new-image.example:8443'), findsOneWidget);
    await tester.runAsync(() async {
      await tester.tap(find.text('确认覆盖'));
    });
    await tester.pumpAndSettle();
    expect(find.text('⚠️ 检测到服务地址变更'), findsOneWidget);
    expect(find.text('· new-chat.example'), findsOneWidget);
    expect(find.text('· new-image.example:8443'), findsOneWidget);
    expect(restoreAttempts, 0);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(await pending!, isNull);
    expect(restoreAttempts, 0);
    expect(
      HiveValueSnapshot.encode(HiveBoxes.settings.toMap()),
      settingsBefore,
    );
    expect(HiveValueSnapshot.encode(HiveBoxes.meta.toMap()), metaBefore);
    expect(await tester.runAsync(() => root.list().toList()), isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
