Map<String, Object?> fishModelEntry(String id, {String? price = '0'}) => {
  'id': 'fish-audio/$id',
  'name': 'Fish Audio: $id',
  'architecture': {
    'input_modalities': ['text'],
    'output_modalities': ['speech'],
  },
  if (price != null) 'pricing': {'prompt': price, 'completion': '0'},
};

Map<String, Object?> fishVoiceEntry(
  String id,
  String title, {
  String language = 'zh',
}) => {
  '_id': id,
  'title': title,
  'type': 'tts',
  'state': 'trained',
  'languages': [language],
};

Map<String, Object?> fishModelsFixture() => {
  'data': [
    fishModelEntry('s2.1-pro-free'),
    fishModelEntry('s3-pro', price: '0.000015'),
    fishModelEntry('future-tts', price: null),
  ],
};

Map<String, Object?> fishVoicesFixture({bool english = false}) => {
  'total': 1,
  'has_more': false,
  'items': [
    fishVoiceEntry(
      english ? 'en-reference' : 'zh-reference',
      english ? 'English Reader' : '中文朗读',
      language: english ? 'en' : 'zh',
    ),
  ],
};
