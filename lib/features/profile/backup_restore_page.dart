// lib/features/profile/backup_restore_page.dart
//
// 层级：features/profile
// 职责：备份与恢复子页面 — 导出备份文件或从备份恢复数据。
//       备份加密口令的设置入口；凭据以口令加密随备份携带。

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:poemath/core/services/backup_history_service.dart';
import 'package:poemath/core/services/cache_activity.dart';
import 'package:poemath/core/services/parent_access_service.dart';
import 'package:poemath/core/widgets/parent_access_boundary.dart';
import 'package:poemath/data/providers/backup_protection_providers.dart';
import 'package:poemath/features/profile/widgets/backup_import_flow.dart';
import 'package:poemath/core/services/backup_service.dart';
import 'package:poemath/core/services/notification_service.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/features/profile/widgets/backup_passphrase_dialog.dart';
import 'package:poemath/features/profile/widgets/credential_export_failed_dialog.dart';

class BackupRestorePage extends ConsumerStatefulWidget {
  const BackupRestorePage({super.key, this.notificationService});

  final NotificationService? notificationService;

  @override
  ConsumerState<BackupRestorePage> createState() => _BackupRestorePageState();
}

class _BackupRestorePageState extends ConsumerState<BackupRestorePage> {
  /// 备份加密口令是否已设置；`null` 表示尚未从安全存储加载完成。
  bool? _hasPassphrase;
  bool _busy = false;
  Future<BackupHistoryOverview>? _history;

  @override
  void initState() {
    super.initState();
    _loadPassphraseState();
    _history = ref.read(backupHistoryProvider).overview();
  }

  Future<void> _loadPassphraseState() async {
    final passphrase = await ref
        .read(secureCredentialStoreProvider)
        .readBackupPassphrase();
    if (mounted) {
      setState(() => _hasPassphrase = passphrase != null);
    }
  }

  Future<void> _configurePassphrase() async {
    if (_busy) return;
    setState(() => _busy = true);
    final secureStore = ref.read(secureCredentialStoreProvider);
    try {
      if (!await ensureParentAccess(context) || !mounted) return;
      final result = await showBackupPassphraseSetupDialog(
        context,
        hasExisting: _hasPassphrase ?? false,
      );
      if (result == null || !mounted) return;
      ParentAccessService.instance.assertAllowed();
      if (result.isEmpty) {
        await secureStore.deleteBackupPassphrase();
      } else {
        await secureStore.saveBackupPassphrase(result);
      }
      final passphrase = await secureStore.readBackupPassphrase();
      if (!mounted) return;
      setState(() => _hasPassphrase = passphrase != null);
      AppFeedback.show(
        context,
        result.isEmpty ? '备份加密口令已清除' : '备份加密口令已保存 ✓',
        kind: AppFeedbackKind.success,
      );
    } on Object catch (error) {
      if (mounted) {
        AppFeedback.show(context, '口令保存失败：$error', kind: AppFeedbackKind.error);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return AppScaffold(
      appBar: AppBar(title: const Text('备份与恢复')),
      body: SafeArea(
        child: AnimatedPageBody(
          padding: const EdgeInsets.all(SpacingTokens.lg),
          children: [
            // 两个并排卡片
            Row(
              children: [
                Expanded(
                  child: _ActionCard(
                    icon: Icons.upload_file_rounded,
                    title: '导出备份',
                    subtitle: '保存备份文件',
                    color: theme.colorScheme.primary,
                    onTap: () => _exportBackup(context, ref),
                  ),
                ),
                const SizedBox(width: SpacingTokens.md),
                Expanded(
                  child: _ActionCard(
                    icon: Icons.download_rounded,
                    title: '从备份恢复',
                    subtitle: '选择备份文件',
                    color: theme.colorScheme.primary,
                    onTap: () => _importBackup(context, ref),
                  ),
                ),
              ],
            ),

            const SizedBox(height: SpacingTokens.lg),
            // 备份加密口令
            AppTile(
              icon: Icons.password_rounded,
              iconColor: theme.colorScheme.primary,
              title: '备份加密口令',
              subtitle: switch (_hasPassphrase) {
                true => '已设置，整份备份将加密保存',
                false => '未设置，学习和聊天内容以明文导出',
                null => '用于加密学习记录、聊天内容和凭据',
              },
              onTap: _configurePassphrase,
            ),

            const SizedBox(height: SpacingTokens.sm),
            _historySection(context),
            const SizedBox(height: SpacingTokens.lg),
            // 提示信息
            ColoredCard(
              color: theme.semantic.caution,
              child: Row(
                children: [
                  Icon(
                    Icons.info_outline_rounded,
                    color: theme.semantic.caution,
                    size: 20,
                  ),
                  const SizedBox(width: SpacingTokens.sm),
                  Expanded(
                    child: Text(
                      '备份包含学习记录、打卡、设置、助手聊天、教材阅读与学习进度、数学课本作答和家长核对、看图表达文字历史，以及看图题库版本、题图和各孩子的启用选择。'
                      '数学练习卷归档还会携带整份试卷原图、结构化题目和绘图作答。录音文件、教材 PDF、书目登记、课程审核文件与未完成练习草稿保留在本机。诗词、公式等静态数据由应用内置。',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _exportBackup(BuildContext context, WidgetRef ref) async {
    if (_busy) return;
    setState(() => _busy = true);
    final backup = ref.read(backupServiceProvider);
    final store = ref.read(secureCredentialStoreProvider);
    final history = ref.read(backupHistoryProvider);
    try {
      if (!await ensureParentAccess(context) || !context.mounted) return;
      final passphrase = await store.readBackupPassphrase();
      if (!context.mounted) return;
      if (passphrase?.trim().isNotEmpty != true &&
          !await _confirmUnencryptedArchive(context)) {
        return;
      }
      if (!context.mounted) return;
      final archive = await _exportAcceptingCredentialFailure(
        backup,
        passphrase,
      );
      if (archive == null || !context.mounted) return;
      ParentAccessService.instance.assertAllowed();
      final timestamp = DateTime.now()
          .toIso8601String()
          .replaceAll(':', '-')
          .split('.')
          .first;
      final path = await FilePicker.saveFile(
        dialogTitle: '保存备份文件',
        fileName: 'poemath_backup_$timestamp.zip',
        type: FileType.custom,
        allowedExtensions: ['zip'],
        bytes: archive,
      );
      if (path == null) return;
      await history.markExternalBackup();
      if (context.mounted) {
        AppFeedback.show(context, '备份导出完成', kind: AppFeedbackKind.info);
      }
    } on Object catch (error) {
      if (context.mounted) {
        AppFeedback.show(context, '备份失败：$error', kind: AppFeedbackKind.error);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> _confirmUnencryptedArchive(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('备份文件未加密'),
        content: const Text(
          '这份备份包含学习数据、试卷原图、题目和绘图作答。当前没有设置备份口令，获得文件的人可以直接读取其中内容。仍要导出吗？',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('继续导出'),
          ),
        ],
      ),
    );
    return confirmed == true;
  }

  /// 导出 JSON；凭据读取失败时让用户选「仍然导出（不含密钥）」或取消。
  ///
  /// 返回 `null` 表示用户选择取消。重试时跳过凭据读取，
  /// 保留原口令加密整份学习备份。
  Future<Uint8List?> _exportAcceptingCredentialFailure(
    BackupService backup,
    String? passphrase,
  ) async {
    try {
      return await backup.exportToArchive(
        passphrase: passphrase,
        encryptPayload: passphrase?.trim().isNotEmpty ?? false,
      );
    } on BackupCredentialExportException {
      if (!mounted) return null;
      final proceed = await showCredentialExportFailedDialog(context);
      if (proceed != true) return null;
      return backup.exportToArchive(
        passphrase: passphrase,
        encryptPayload: passphrase?.trim().isNotEmpty ?? false,
        includeCredentials: false,
      );
    }
  }

  Future<void> _importBackup(BuildContext context, WidgetRef ref) =>
      CacheActivity.use(
        TemporaryCacheKind.pickers,
        () => _importBackupFromPicker(context, ref),
      );

  Future<void> _importBackupFromPicker(
    BuildContext context,
    WidgetRef ref,
  ) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      if (!await ensureParentAccess(context) || !context.mounted) return;
      final result = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['zip', 'json'],
      );
      if (result == null || result.files.isEmpty || !context.mounted) return;
      final path = result.files.single.path;
      if (path == null) return;
      final file = File(path);
      if (!context.mounted) return;
      if (path.toLowerCase().endsWith('.zip') || await _looksLikeZip(file)) {
        await _restoreArchiveFile(path, source: '练习卷归档');
      } else {
        final json = await file.openRead().transform(utf8.decoder).join();
        await _restoreJson(json, source: '备份文件');
      }
    } on Object catch (error) {
      if (context.mounted) {
        AppFeedback.show(context, '恢复失败：$error', kind: AppFeedbackKind.error);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> _looksLikeZip(File file) async {
    final handle = await file.open();
    try {
      final header = await handle.read(4);
      return header.length == 4 &&
          header[0] == 0x50 &&
          header[1] == 0x4b &&
          header[2] == 0x03 &&
          header[3] == 0x04;
    } finally {
      await handle.close();
    }
  }

  Future<void> _restoreArchiveFile(
    String filePath, {
    required String source,
  }) async {
    final backup = ref.read(backupServiceProvider);
    final json = await backup.readArchiveBackupJsonFile(filePath);
    if (!mounted) return;
    final result = await previewAndRestoreBackup(
      context,
      ref,
      json,
      archivePath: filePath,
      notifications: widget.notificationService,
      source: source,
    );
    if (!mounted) return;
    setState(() => _history = ref.read(backupHistoryProvider).overview());
    if (result != null) {
      AppFeedback.show(
        context,
        '归档恢复成功，共 ${result.count} 条记录',
        kind: AppFeedbackKind.success,
      );
    }
  }

  Future<void> _restoreJson(String json, {required String source}) async {
    final result = await previewAndRestoreBackup(
      context,
      ref,
      json,
      notifications: widget.notificationService,
      source: source,
    );
    if (!mounted) return;
    setState(() => _history = ref.read(backupHistoryProvider).overview());
    if (result != null) {
      AppFeedback.show(
        context,
        '恢复成功，共 ${result.count} 条记录${result.notificationsApplied ? '' : '，通知设置未完全应用'}',
        kind: result.notificationsApplied
            ? AppFeedbackKind.success
            : AppFeedbackKind.warning,
      );
    }
  }

  Future<void> _restoreSnapshot(BackupSnapshot snapshot) async {
    if (_busy) return;
    setState(() => _busy = true);
    final history = ref.read(backupHistoryProvider);
    try {
      if (!await ensureParentAccess(context) || !mounted) return;
      if (snapshot.isArchive) {
        final protected = await history.readArchive(snapshot.id);
        final json = await ref
            .read(backupServiceProvider)
            .readArchiveBackupJson(protected.bytes);
        if (!mounted) return;
        final result = await previewAndRestoreBackup(
          context,
          ref,
          json,
          archiveBytes: protected.bytes,
          archivePassphrase: protected.passphrase,
          notifications: widget.notificationService,
          source: snapshot.label,
        );
        if (!mounted) return;
        setState(() => _history = ref.read(backupHistoryProvider).overview());
        if (result != null) {
          AppFeedback.show(
            context,
            '回退成功，共 ${result.count} 条记录',
            kind: AppFeedbackKind.success,
          );
        }
        return;
      }
      final json = await history.read(snapshot.id);
      if (mounted) await _restoreJson(json, source: snapshot.label);
    } on Object catch (error) {
      if (mounted) {
        AppFeedback.show(context, '回退失败：$error', kind: AppFeedbackKind.error);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _changeHistoryPreference(Future<void> Function() change) async {
    if (_busy) return;
    setState(() => _busy = true);
    final history = ref.read(backupHistoryProvider);
    try {
      if (!await ensureParentAccess(context) || !mounted) return;
      await change();
    } on Object catch (error) {
      if (mounted) {
        AppFeedback.show(context, '设置保存失败：$error', kind: AppFeedbackKind.error);
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _history = history.overview();
        });
      }
    }
  }

  Widget _historySection(BuildContext context) {
    final theme = Theme.of(context);
    final history = ref.read(backupHistoryProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AppTileGroup(
          children: [
            AppTile(
              icon: Icons.history,
              iconColor: theme.colorScheme.primary,
              title: '本地保护历史',
              subtitle: '最多保留 10 份，不含安全凭据；卸载应用会丢失',
              trailing: TextButton(
                onPressed: _busy
                    ? null
                    : () async {
                        if (_busy) return;
                        setState(() => _busy = true);
                        try {
                          if (!await ensureParentAccess(context) || !mounted) {
                            return;
                          }
                          await history.create();
                        } on Object catch (error) {
                          if (context.mounted) {
                            AppFeedback.show(
                              context,
                              '快照失败：$error',
                              kind: AppFeedbackKind.error,
                            );
                          }
                        } finally {
                          if (mounted) {
                            setState(() {
                              _busy = false;
                              _history = history.overview();
                            });
                          }
                        }
                      },
                child: const Text('立即快照'),
              ),
            ),
            AppTile(
              icon: Icons.schedule,
              iconColor: theme.colorScheme.primary,
              title: '每日本地快照',
              subtitle: '开启后，每天启动或回到应用时保存一次',
              trailing: Switch(
                value: history.dailyEnabled,
                onChanged: _busy
                    ? null
                    : (value) async {
                        await _changeHistoryPreference(() async {
                          await history.setDailyEnabled(value);
                          await history.maybeCreateDaily();
                        });
                      },
              ),
            ),
            AppTile(
              icon: Icons.notification_important_outlined,
              iconColor: theme.colorScheme.primary,
              title: '外部备份提醒',
              subtitle: '超过 7 天未导出或云端备份时在此提醒',
              trailing: Switch(
                value: history.reminderEnabled,
                onChanged: (value) async {
                  await _changeHistoryPreference(
                    () => history.setReminderEnabled(value),
                  );
                },
              ),
            ),
          ],
        ),
        const SizedBox(height: SpacingTokens.sm),
        FutureBuilder<BackupHistoryOverview>(
          future: _history,
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return const AppEmptyState(
                icon: Icons.restore,
                title: '本地历史暂时无法读取',
                description: '请稍后重试。',
              );
            }
            final entries = snapshot.data?.snapshots ?? [];
            final unreadable = snapshot.data?.unreadableCount ?? 0;
            return Column(
              children: [
                if (unreadable > 0) ...[
                  ColoredCard(
                    color: theme.colorScheme.error,
                    child: Text('有 $unreadable 份历史备份无法读取，原始文件已保留。其他备份可正常使用。'),
                  ),
                  const SizedBox(height: SpacingTokens.sm),
                ],
                if (entries.isEmpty)
                  const AppEmptyState(
                    icon: Icons.restore,
                    title: '暂无保护快照',
                    description: '恢复备份前会自动保护当前数据，可在这里找回。',
                  )
                else
                  AppTileGroup(
                    children: [
                      for (final entry in entries)
                        AppTile(
                          icon: Icons.restore,
                          iconColor: theme.colorScheme.primary,
                          title: entry.label,
                          subtitle: entry.createdAt
                              .toLocal()
                              .toString()
                              .split('.')
                              .first,
                          onTap: _busy ? null : () => _restoreSnapshot(entry),
                        ),
                    ],
                  ),
              ],
            );
          },
        ),
      ],
    );
  }
}

class _ActionCard extends StatelessWidget {
  const _ActionCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.color,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return ColoredCard(
      color: color,
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: color, size: 40),
          const SizedBox(height: SpacingTokens.sm),
          Text(
            title,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: SpacingTokens.xs),
          Text(
            subtitle,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}
