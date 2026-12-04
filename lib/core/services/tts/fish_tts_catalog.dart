import 'package:poemath/core/services/tts/tts_models.dart';

enum FishTtsPricing { free, paid, unknown }

/// Synthesis engines from Fish's OpenRouter-compatible public catalog.
final class FishTtsModel {
  const FishTtsModel({
    required this.id,
    required this.name,
    required this.pricing,
  });

  final String id;
  final String name;
  final FishTtsPricing pricing;

  String get priceLabel => switch (pricing) {
    FishTtsPricing.free => '免费',
    FishTtsPricing.paid => '付费',
    FishTtsPricing.unknown => '价格未提供',
  };

  static List<FishTtsModel> parseCatalog(Map<String, dynamic> json) {
    final data = json['data'];
    if (data is! List) throw const FormatException('缺少模型列表');
    final models = <String, FishTtsModel>{};
    for (final item in data) {
      if (item is! Map<String, dynamic>) continue;
      final architecture = item['architecture'];
      if (architecture is! Map<String, dynamic>) continue;
      final output = architecture['output_modalities'];
      if (output is! List || !output.contains('speech')) continue;
      final rawId = item['id'];
      if (rawId is! String || !rawId.startsWith('fish-audio/')) continue;
      final id = rawId.substring('fish-audio/'.length);
      if (!isFishTtsModelId(id)) continue;
      final name = item['name'];
      final pricing = item['pricing'];
      var kind = FishTtsPricing.unknown;
      if (pricing is Map<String, dynamic>) {
        double? amount(Object? value) {
          final parsed = double.tryParse(value?.toString() ?? '');
          return parsed != null && parsed.isFinite && parsed >= 0
              ? parsed
              : null;
        }

        final values = pricing.values.map(amount).toList();
        if (values.any((value) => value != null && value > 0)) {
          kind = FishTtsPricing.paid;
        } else if (amount(pricing['prompt']) == 0 &&
            amount(pricing['completion']) == 0 &&
            values.every((value) => value == 0)) {
          kind = FishTtsPricing.free;
        }
      }
      models.putIfAbsent(
        id,
        () => FishTtsModel(
          id: id,
          name: name is String && name.trim().isNotEmpty ? name.trim() : id,
          pricing: kind,
        ),
      );
    }
    return List.unmodifiable(models.values);
  }
}

bool isFishTtsModelId(String id) =>
    id.trim() == id && RegExp(r'^[a-z0-9][a-z0-9._-]{0,127}$').hasMatch(id);

/// A bounded page of ready-to-use voices; engine models use a separate API.
final class FishTtsVoicePage {
  const FishTtsVoicePage({required this.voices, required this.hasMore});

  final List<WorkerTtsVoice> voices;
  final bool hasMore;

  factory FishTtsVoicePage.fromJson(
    Map<String, dynamic> json, {
    required String language,
    required int page,
    required int pageSize,
  }) {
    final items = json['items'];
    if (items is! List) throw const FormatException('缺少音色列表');
    final voices = <String, WorkerTtsVoice>{};
    for (final item in items) {
      if (item is! Map<String, dynamic> ||
          item['type'] != 'tts' ||
          item['state'] != 'trained' ||
          item['dmca_taken_down'] == true ||
          item['takedown_category'] != null) {
        continue;
      }
      final id = item['_id'];
      final title = item['title'];
      if (id is! String || id.trim().isEmpty || title is! String) continue;
      final languages = item['languages'];
      final locale = languages is List
          ? languages.whereType<String>().firstOrNull
          : null;
      voices.putIfAbsent(
        id,
        () => WorkerTtsVoice(
          shortName: id,
          localName: title.trim().isEmpty ? id : title.trim(),
          locale: locale ?? language,
          gender: '',
          styleList: const ['general'],
        ),
      );
    }
    final total = json['total'];
    final maxOffset = json['max_offset'];
    final bound = json['accessible_upper_bound'];
    final nextOffset = page * pageSize;
    final withinWindow =
        (maxOffset is! num || nextOffset <= maxOffset) &&
        (bound is! num || nextOffset < bound);
    final hasMore = json['has_more'];
    return FishTtsVoicePage(
      voices: List.unmodifiable(voices.values),
      hasMore:
          items.isNotEmpty &&
          withinWindow &&
          (hasMore is bool
              ? hasMore
              : total is num
              ? nextOffset < total
              : items.length == pageSize),
    );
  }
}
