import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:poemath/core/services/parent_access_service.dart';
import 'package:poemath/core/services/tts/mimo_tts_catalog.dart';
import 'package:poemath/core/services/tts/mimo_tts_client.dart';
import 'package:poemath/core/widgets/parent_access_boundary.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/features/profile/widgets/tts_model_picker.dart';

Future<MimoTtsModel?> showMimoTtsModelSheet(
  BuildContext context, {
  required Uri base,
  required String apiKey,
  required String selected,
}) {
  assertParentAccess(context);
  final authorize = ParentAccessService.instance.captureAuthorization();
  final client = ProviderScope.containerOf(
    context,
    listen: false,
  ).read(mimoTtsClientProvider);
  return showTtsModelSheet<MimoTtsModel>(
    context,
    title: 'MiMo 语音模型',
    selected: selected,
    load: (abort) async {
      authorize();
      final models = await client.listModels(
        base: base,
        apiKey: apiKey,
        abortTrigger: abort,
      );
      authorize();
      return [
        for (final model in models)
          TtsModelChoice(
            value: model,
            id: model.id,
            title: model.id,
            subtitle: model.unavailableReason,
            enabled: model.unavailableReason == null,
          ),
      ];
    },
    errorMessage: (error) =>
        error is MimoTtsException ? error.message : '模型目录读取失败，请重试',
  );
}
