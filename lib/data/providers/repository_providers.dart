// lib/data/providers/repository_providers.dart
//
// 层级：data/providers
// 职责：所有 Repository 的 Riverpod Provider。
//       全局单例，App 生命周期内不销毁。

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:poemath/data/repositories/poem_repository.dart';
import 'package:poemath/data/repositories/author_repository.dart';
import 'package:poemath/data/repositories/formula_repository.dart';
import 'package:poemath/data/repositories/poem_progress_repository.dart';
import 'package:poemath/data/repositories/poem_favorite_repository.dart';
import 'package:poemath/data/repositories/review_repository.dart';
import 'package:poemath/data/repositories/math_mistake_repository.dart';
import 'package:poemath/data/repositories/math_worksheet_repository.dart';
import 'package:poemath/data/repositories/math_session_repository.dart';
import 'package:poemath/data/repositories/formula_favorite_repository.dart';
import 'package:poemath/data/repositories/achievement_repository.dart';
import 'package:poemath/data/repositories/challenge_record_repository.dart';
import 'package:poemath/data/repositories/check_in_repository.dart';
import 'package:poemath/data/repositories/user_stats_repository.dart';
import 'package:poemath/data/repositories/learning_activity_repository.dart';
import 'package:poemath/data/repositories/llm_problem_repository.dart';
import 'package:poemath/data/repositories/assistant_conversation_repository.dart';
import 'package:poemath/data/repositories/settings_repository.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/core/services/backup_service.dart';
import 'package:poemath/core/services/secure_credential_store.dart';
import 'package:poemath/core/services/speech/speech_audio_recorder.dart';
import 'package:poemath/core/services/speech/speech_recognition_models.dart';
import 'package:poemath/core/services/speech/tencent_asr_client.dart';
import 'package:poemath/core/services/paddle_ocr_client.dart';
import 'package:poemath/core/services/math_worksheet_ocr_queue.dart';
import 'package:poemath/core/services/speech/tencent_realtime_asr_client.dart';
import 'package:poemath/core/services/speech/preferred_speech_recognition_service.dart';
import 'package:poemath/core/services/speech/mode_aware_speech_recognition_service.dart';
import 'package:poemath/core/services/speech/offline_asr_model_manager.dart';
import 'package:poemath/core/services/speech/offline_asr_native_bridge.dart';
import 'package:poemath/core/services/speech/offline_speech_recognition_service.dart';
import 'package:poemath/core/services/speech/online_asr_native_bridge.dart';
import 'package:poemath/core/services/speech/online_speech_recognition_service.dart';
import 'package:poemath/core/services/speech/rust_offline_asr_native_bridge.dart';
import 'package:poemath/core/services/speech/rust_online_asr_native_bridge.dart';
import 'package:poemath/core/services/speech/tencent_speech_recognition_service.dart';
import 'package:poemath/core/services/sound_service.dart';
import 'package:poemath/core/services/haptic_service.dart';
import 'package:poemath/core/services/notification_service.dart';
import 'package:poemath/core/services/tts/worker_tts_client.dart';
import 'package:poemath/core/services/tts/mimo_tts_client.dart';
import 'package:poemath/core/services/tts/fish_tts_client.dart';
import 'package:poemath/core/services/tts/pcm_stream_player.dart';
import 'package:poemath/core/services/tts_service.dart';
import 'package:poemath/core/services/webdav_service.dart';

// ============ 静态数据 Repository ============

final poemRepositoryProvider = Provider<PoemRepository>((ref) {
  return PoemRepository();
});

final authorRepositoryProvider = Provider<AuthorRepository>((ref) {
  return AuthorRepository();
});

final formulaRepositoryProvider = Provider<FormulaRepository>((ref) {
  return FormulaRepository();
});

// ============ 动态数据 Repository ============

final poemProgressRepositoryProvider = Provider<PoemProgressRepository>((ref) {
  return PoemProgressRepository();
});

final poemFavoriteRepositoryProvider = Provider<PoemFavoriteRepository>((ref) {
  return PoemFavoriteRepository();
});

final reviewRepositoryProvider = Provider<ReviewRepository>((ref) {
  return ReviewRepository();
});

final mathMistakeRepositoryProvider = Provider<MathMistakeRepository>((ref) {
  return MathMistakeRepository();
});

final mathWorksheetRepositoryProvider = Provider<MathWorksheetRepository>((
  ref,
) {
  return MathWorksheetRepository();
});

final mathSessionRepositoryProvider = Provider<MathSessionRepository>((ref) {
  return MathSessionRepository();
});

final challengeRecordRepositoryProvider = Provider<ChallengeRecordRepository>((
  ref,
) {
  return ChallengeRecordRepository();
});

final formulaFavoriteRepositoryProvider = Provider<FormulaFavoriteRepository>((
  ref,
) {
  return FormulaFavoriteRepository();
});

final achievementRepositoryProvider = Provider<AchievementRepository>((ref) {
  return AchievementRepository();
});

final checkInRepositoryProvider = Provider<CheckInRepository>((ref) {
  return CheckInRepository();
});

final userStatsRepositoryProvider = Provider<UserStatsRepository>((ref) {
  return UserStatsRepository();
});

final learningActivityRepositoryProvider = Provider<LearningActivityRepository>(
  (ref) {
    return LearningActivityRepository();
  },
);

/// 应用题题库仓储。
///
/// **不叫 `llmProblemRepositoryProvider`**：features 层保留了这个名字做别名，
/// 两侧同名会让同时 import 二者的页面触发 `ambiguous_import`。数据层用短名，
/// features 层沿用旧名，与 `poemRepositoryProvider`/`poemRepoProvider` 同构。
final llmProblemRepoDataProvider = Provider<LlmProblemRepository>((ref) {
  return LlmProblemRepository();
});

final conversationRepositoryProvider = Provider<ConversationRepository>((ref) {
  return ConversationRepository();
});

final settingsRepositoryProvider = Provider<SettingsRepository>((ref) {
  final credentialStore = ref.watch(secureCredentialStoreProvider);
  return SettingsRepository(credentialStore: credentialStore);
});

/// The selected speech backend is device-local state shared by every speech
/// entry point. Watch the keyed Hive change so already-mounted pages refresh
/// immediately after the settings page saves a new mode.
final speechRecognitionModeProvider = Provider<SpeechRecognitionMode>((ref) {
  final settings = ref.watch(settingsRepositoryProvider);
  final subscription = HiveBoxes.settings
      .watch(key: SettingsRepository.speechRecognitionModeKey)
      .listen((_) => ref.invalidateSelf());
  ref.onDispose(() => unawaited(subscription.cancel()));
  return settings.speechRecognitionMode;
});

/// 页面转场与内容入场共用偏好，保存或恢复设置后随仓储一起刷新。
final pageAnimationsEnabledProvider = Provider<bool>((ref) {
  final settings = ref.watch(settingsRepositoryProvider);
  final subscription = HiveBoxes.settings
      .watch(key: SettingsRepository.pageAnimationsEnabledKey)
      .listen((_) => ref.invalidateSelf());
  ref.onDispose(subscription.cancel);
  return settings.pageAnimationsEnabled;
});

// ============ 服务 Provider ============

final soundServiceProvider = Provider<SoundService>((ref) {
  final settings = ref.watch(settingsRepositoryProvider);
  final service = SoundService(settings);
  ref.onDispose(service.dispose);
  return service;
});

final hapticServiceProvider = Provider<HapticService>((ref) {
  final settings = ref.watch(settingsRepositoryProvider);
  return HapticService(settings);
});

final backupServiceProvider = Provider<BackupService>((ref) {
  return BackupService(secureStore: ref.watch(secureCredentialStoreProvider));
});

final secureCredentialStoreProvider = Provider<SecureCredentialStore>((ref) {
  return SecureCredentialStore();
});

final webDavServiceProvider = Provider<WebDavService>((ref) {
  final service = WebDavService();
  ref.onDispose(service.dispose);
  return service;
});

final ttsServiceProvider = Provider<TtsService>((ref) {
  final settings = ref.watch(settingsRepositoryProvider);
  final service = TtsService(
    settings,
    cloudClient: ref.watch(workerTtsClientProvider),
    mimoClient: ref.watch(mimoTtsClientProvider),
    fishClient: ref.watch(fishTtsClientProvider),
    pcmPlayerFactory: AudioStreamPcmPlayer.new,
    onPlaybackStateChanged:
        NotificationService.instance.setSpeechPlaybackActive,
  );
  ref.onDispose(service.dispose);
  return service;
});

final tencentAsrClientProvider = Provider<TencentAsrClient>((ref) {
  final client = TencentAsrClient();
  ref.onDispose(client.close);
  return client;
});

final paddleOcrClientProvider = Provider<PaddleOcrClient>((ref) {
  final client = PaddleOcrClient();
  ref.onDispose(client.close);
  return client;
});

final paddleOcrSentenceRecognizerProvider =
    Provider<PaddleOcrSentenceRecognizer>(
      (ref) => ref.watch(paddleOcrClientProvider).recognizeSentence,
    );

final paddleOcrDocumentRecognizerProvider =
    Provider<PaddleOcrDocumentRecognizer>(
      (ref) => ref.watch(paddleOcrClientProvider).recognizeDocument,
    );

final mathWorksheetOcrQueueProvider = Provider<MathWorksheetOcrQueue>((ref) {
  final queue = MathWorksheetOcrQueue(
    ref.watch(mathWorksheetRepositoryProvider),
    ref.watch(paddleOcrDocumentRecognizerProvider),
    ref.watch(settingsRepositoryProvider).loadPaddleOcrSettings,
  );
  ref.onDispose(queue.dispose);
  return queue;
});

final paddleOcrCharacterRecognizerProvider =
    Provider<PaddleOcrSentenceRecognizer>((ref) {
      final client = ref.watch(paddleOcrClientProvider);
      return ({
        required imageBytes,
        required token,
        required model,
        required cancelToken,
      }) => client.recognizeSentence(
        imageBytes: imageBytes,
        token: token,
        model: model,
        cancelToken: cancelToken,
        singleCharacter: true,
      );
    });

final tencentRealtimeAsrClientProvider = Provider<TencentRealtimeAsrClient>((
  ref,
) {
  final client = TencentRealtimeAsrClient();
  ref.onDispose(client.close);
  return client;
});

final offlineAsrNativeBridgeProvider = Provider<OfflineAsrNativeBridge>((ref) {
  return RustOfflineAsrNativeBridge();
});

final onlineAsrNativeBridgeProvider = Provider<OnlineAsrNativeBridge>((ref) {
  return RustOnlineAsrNativeBridge();
});

final offlineAsrModelManagerProvider = Provider<OfflineAsrModelManager>((ref) {
  final manager = TencentOfflineAsrModelManager(
    bridge: ref.watch(offlineAsrNativeBridgeProvider),
  );
  ref.onDispose(() => unawaited(manager.dispose()));
  return manager;
});

/// Pages own and dispose their recording service, so leaving one cannot cancel another.
final speechRecognitionServiceFactoryProvider =
    Provider<SpeechRecognitionService Function()>((ref) {
      final client = ref.watch(tencentAsrClientProvider);
      final realtime = ref.watch(tencentRealtimeAsrClientProvider);
      final settings = ref.watch(settingsRepositoryProvider);
      final modelManager = ref.watch(offlineAsrModelManagerProvider);
      final bridge = ref.watch(offlineAsrNativeBridgeProvider);
      final onlineBridge = ref.watch(onlineAsrNativeBridgeProvider);
      return () => ModeAwareSpeechRecognitionService(
        settingsRepository: settings,
        tencentFactory: () => PreferredSpeechRecognitionService(
          recorder: RecordSpeechAudioRecorder(),
          sentenceClient: client,
          realtimeClient: realtime,
          settingsRepository: settings,
        ),
        doubaoFactory: () => OnlineSpeechRecognitionService(
          recorder: RecordSpeechAudioRecorder(),
          bridge: onlineBridge,
          mode: SpeechRecognitionMode.doubao,
        ),
        wetypeFactory: () => OnlineSpeechRecognitionService(
          recorder: RecordSpeechAudioRecorder(),
          bridge: onlineBridge,
          mode: SpeechRecognitionMode.wetype,
        ),
        offlineFactory: () => OfflineSpeechRecognitionService(
          recorder: RecordSpeechAudioRecorder(),
          modelManager: modelManager,
          bridge: bridge,
        ),
      );
    });

final workerTtsClientProvider = Provider<WorkerTtsClient>((ref) {
  final client = WorkerTtsClient();
  ref.onDispose(client.close);
  return client;
});

final mimoTtsClientProvider = Provider<MimoTtsClient>((ref) {
  final client = MimoTtsClient();
  ref.onDispose(client.close);
  return client;
});

final fishTtsClientProvider = Provider<FishTtsClient>((ref) {
  final client = FishTtsClient();
  ref.onDispose(client.close);
  return client;
});

final speechRecognitionServiceProvider = Provider<SpeechRecognitionService>((
  ref,
) {
  final service = ref.watch(speechRecognitionServiceFactoryProvider)();
  ref.onDispose(() => unawaited(service.dispose()));
  return service;
});
