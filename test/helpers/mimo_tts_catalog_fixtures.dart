Map<String, Object> mimoModelsFixture() => {
  'object': 'list',
  'data': [
    for (final id in [
      'mimo-v2.5-tts',
      'mimo-future-tts',
      'mimo-v2.5-tts-voiceclone',
      'mimo-v2.5-tts-voicedesign',
      'mimo-future-asr',
      'mimo-future-pro',
      'mimo-future-tts',
    ])
      {'id': id, 'object': 'model', 'owned_by': 'xiaomi'},
  ],
};
