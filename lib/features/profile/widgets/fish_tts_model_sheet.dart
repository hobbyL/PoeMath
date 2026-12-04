import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:poemath/core/services/tts/fish_tts_catalog.dart';
import 'package:poemath/core/services/tts/fish_tts_client.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/features/profile/widgets/tts_model_picker.dart';

Future<FishTtsModel?> showFishTtsModelSheet(
  BuildContext context, {
  required Uri base,
  required String? selected,
}) {
  final client = ProviderScope.containerOf(
    context,
    listen: false,
  ).read(fishTtsClientProvider);
  return showTtsModelSheet<FishTtsModel>(
    context,
    title: 'Fish Audio 语音模型',
    selected: selected,
    unlistedDescription: '当前模型 · 官方目录暂未列出 · 价格未提供',
    load: (abort) async => [
      for (final model in await client.listModels(base, abortTrigger: abort))
        TtsModelChoice(
          value: model,
          id: model.id,
          title: '${model.id} · ${model.priceLabel}',
          subtitle: model.name,
        ),
    ],
    errorMessage: (error) =>
        error is FishTtsException ? error.message : '模型目录响应无效，请重试',
  );
}
