import 'package:flutter/material.dart';
import 'package:poemath/core/services/parent_access_service.dart';
import 'package:poemath/core/services/speech/speech_recognition_models.dart';
import 'package:poemath/core/widgets/parent_access_boundary.dart';
import 'package:poemath/data/repositories/settings_repository.dart';

/// All recording entry points share the same device-local, per-vendor consent.
/// The service repeats the check before creating any recording backend.
Future<bool> ensureSpeechRecognitionConsent(
  BuildContext context,
  SettingsRepository settings,
) async {
  final mode = settings.speechRecognitionMode;
  if (mode == SpeechRecognitionMode.offline) return true;
  bool current() =>
      context.mounted &&
      ModalRoute.of(context)?.isCurrent != false &&
      settings.speechRecognitionMode == mode &&
      (WidgetsBinding.instance.lifecycleState == null ||
          WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed);
  if (!current()) return false;
  if (settings.hasSpeechRecognitionConsent(mode)) return true;
  if (!await ensureParentAccess(context) || !current()) return false;
  final authorize = ParentAccessService.instance.captureAuthorization();
  final (name, destination, detail) = switch (mode) {
    SpeechRecognitionMode.tencent => (
      '腾讯云',
      '家长配置的腾讯云语音识别服务',
      '使用家长提供的账户密钥，按腾讯云账户规则处理。',
    ),
    SpeechRecognitionMode.doubao => (
      '豆包输入法',
      '字节跳动的豆包输入法服务',
      '使用非官方协议，还会发送协议所需的设备和会话信息；服务可能变化或失效。',
    ),
    SpeechRecognitionMode.wetype => (
      '微信输入法',
      '腾讯的微信输入法服务',
      '使用非官方协议，还会发送协议所需的设备和会话信息；服务可能变化或失效。',
    ),
    SpeechRecognitionMode.offline => throw StateError('离线识别不需要在线确认'),
  };
  if (!context.mounted) return false;
  final approved = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      scrollable: true,
      title: Text('允许使用$name识别录音？'),
      content: Text(
        '请家长确认：孩子主动录音时，当次音频会直接发送至$destination，'
        '不经过韵算服务器。$detail\n\n'
        '确认后，本机的 AI 助手语音输入、跟读、认字、看图说话和录音测试可使用这一服务。'
        '您也可以在语音识别设置中选择独立离线模式。',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(false),
          child: const Text('暂不使用'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(dialogContext).pop(true),
          child: const Text('同意并继续'),
        ),
      ],
    ),
  );
  if (approved != true || !current()) return false;
  authorize();
  await settings.approveSpeechRecognition(mode);
  return current();
}
