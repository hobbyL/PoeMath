import 'dart:async';

import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mocktail/mocktail.dart';

import 'package:poemath/core/services/speech/speech_recognition_models.dart';
import 'package:poemath/core/services/speech/offline_asr_model_manager.dart';
import 'package:poemath/core/services/speech/tencent_asr_client.dart';
import 'package:poemath/core/services/speech/tencent_speech_recognition_service.dart';
import 'package:poemath/core/services/tts_service.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/poem.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/data/repositories/settings_repository.dart';
import 'package:poemath/features/poem/poem_read_along_page.dart';
import 'package:poemath/features/poem/providers/poem_providers.dart';
import 'package:poemath/features/poem/widgets/read_along_voice_status_button.dart';

import '../../helpers/app_feedback_test_host.dart';
import '../../helpers/hive_test_helper.dart';
import '../../helpers/streaming_speech_fake.dart';

class _MockTtsService extends Mock implements TtsService {}

class _MockSettingsRepository extends Mock implements SettingsRepository {}

final class _FakeSpeechRecognitionService implements SpeechRecognitionService {
  _FakeSpeechRecognitionService({
    this.startCompleter,
    this.stopCompleter,
    this.startError,
    this.stopError,
  });

  final Completer<void>? startCompleter;
  final Completer<SpeechRecognitionResult>? stopCompleter;
  final Object? startError;
  final Object? stopError;

  int startCalls = 0;
  int stopCalls = 0;
  int cancelCalls = 0;
  bool _isRecording = false;

  @override
  bool get isRecording => _isRecording;

  @override
  Future<void> initialize() async {}

  @override
  Future<void> start() async {
    startCalls++;
    await startCompleter?.future;
    if (startError != null) throw startError!;
    _isRecording = true;
  }

  @override
  Future<SpeechRecognitionResult> stop() async {
    stopCalls++;
    if (stopError != null) {
      _isRecording = false;
      throw stopError!;
    }
    final result =
        await (stopCompleter?.future ??
            Future.value(const SpeechRecognitionResult(text: '床前明月光')));
    _isRecording = false;
    return result;
  }

  @override
  Future<void> cancel() async {
    cancelCalls++;
    _isRecording = false;
  }

  @override
  Future<void> dispose() async {}
}

const _poemId = 'read-along-test-poem';

final _poem = Poem(
  id: _poemId,
  title: '静夜思',
  author: '李白',
  dynasty: '唐',
  content: '床前明月光，\n疑是地上霜。',
  pinyin: '',
  layer: 'core',
);

const _verifiedSettings = SpeechRecognitionSettingsState(
  hasCredentials: true,
  isVerified: true,
);

const _unverifiedSettings = SpeechRecognitionSettingsState(
  hasCredentials: false,
  isVerified: false,
);

void main() {
  late _MockTtsService tts;
  late _MockSettingsRepository settings;

  setUp(() async {
    await setUpHiveForTesting();
    tts = _MockTtsService();
    settings = _MockSettingsRepository();
    for (final mode in SpeechRecognitionMode.values) {
      when(() => settings.hasSpeechRecognitionConsent(mode)).thenReturn(true);
    }
    when(() => tts.stop()).thenAnswer((_) async {});
    when(() => settings.hapticEnabled).thenReturn(false);
    when(() => settings.soundEnabled).thenReturn(false);
    when(() => settings.speechRecognitionMode)
        .thenReturn(SpeechRecognitionMode.tencent);
    // 默认已配置腾讯云，未配置场景单独覆盖。
    when(() => settings.loadSpeechRecognitionSettings())
        .thenAnswer((_) async => _verifiedSettings);
  });
  tearDown(tearDownHiveForTesting);

  testWidgets('实时文字在停止前显示并替换修订，仅最终结果计分，重录清空旧文字', (tester) async {
    final finalResult = Completer<SpeechRecognitionResult>();
    final speech = StreamingSpeechFake()
      ..startText = '床前明'
      ..pendingResult = finalResult;
    await _pumpPage(tester, speech, tts, settings, useFactory: true);
    await tester.tap(find.text('读一读'));
    await tester.pump();
    await tester.pump();

    final live = find.byKey(const ValueKey('read-along-live-transcript'));
    expect(tester.widget<Text>(live).data, '床前明');
    expect(speech.stops, 0);
    expect(find.text('内容匹配参考分'), findsNothing);

    speech.transcripts.add('床前明月关');
    await tester.pump();
    await tester.pump();
    expect(tester.widget<Text>(live).data, '床前明月关');
    speech.transcripts.add('床前明月光');
    await tester.pump();
    await tester.pump();
    expect(tester.widget<Text>(live).data, '床前明月光');
    expect(find.text('床前明月关'), findsNothing);
    expect(speech.stops, 0);

    await tester.tap(find.text('录音中'));
    await tester.pump();
    expect(tester.widget<Text>(live).data, '床前明月光');
    expect(find.text('内容匹配参考分'), findsNothing);
    finalResult.complete(
      const SpeechRecognitionResult(text: '床前明月光', mode: 'realtime'),
    );
    await tester.pumpAndSettle();
    expect(find.text('100%', skipOffstage: false), findsOneWidget);
    expect(speech.transcripts.hasListener, isFalse);
    expect(speech.finalizedTranscripts.hasListener, isFalse);
    speech.transcripts.add('迟到的旧文字');
    await tester.pump();
    await tester.pump();
    expect(find.text('迟到的旧文字'), findsNothing);

    await tester.tap(find.text('重读'));
    await tester.pumpAndSettle();
    speech.startText = null;
    await tester.tap(find.text('读一读'));
    await tester.pump();
    expect(live, findsNothing);
    speech.transcripts.add('新一轮文字');
    await tester.pump();
    await tester.pump();
    expect(tester.widget<Text>(live).data, '新一轮文字');
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
    expect(speech.disposals, 1);
    expect(speech.transcripts.hasListener, isFalse);
    expect(speech.finalizedTranscripts.hasListener, isFalse);
  });

  testWidgets('流式识别确认读完后自动结束，新的识别文字会延后自动结束', (tester) async {
    final speech = StreamingSpeechFake();
    await _pumpPage(tester, speech, tts, settings, useFactory: true);
    await tester.tap(find.text('读一读'));
    await tester.pump();
    await tester.pump();

    speech.transcripts.add('床前明月光');
    speech.finalizedTranscripts.add('床前明月光');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 800));
    expect(speech.stops, 0);

    speech.transcripts.add('疑是地上霜');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1199));
    expect(speech.stops, 0);

    speech.finalizedTranscripts.add('疑是地上霜');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1200));
    await tester.pump();

    expect(speech.stops, 1);
    expect(find.text('100%', skipOffstage: false), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('实时额度耗尽显示回退原因，结束后使用一句话最终结果', (tester) async {
    final speech = StreamingSpeechFake()..usedFallback = true;
    await _pumpPage(tester, speech, tts, settings, useFactory: true);
    await tester.tap(find.text('读一读'));
    await tester.pump();
    expect(find.text('实时识别额度已用完，将在录音结束后识别。'), findsOneWidget);
    expect(speech.stops, 0);
    await tester.tap(find.text('录音中'));
    await tester.pumpAndSettle();
    expect(find.text('实时识别额度已用完，本次使用一句话识别。'), findsOneWidget);
    expect(find.text('100%', skipOffstage: false), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('跟读页首帧应直接显示诗句内容', (tester) async {
    final speech = _FakeSpeechRecognitionService();

    await _pumpPage(tester, speech, tts, settings, settleAnimations: false);
    await tester.pump();

    expect(find.text('床前明月光，'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(tester.getSize(find.byType(ListView)).height, greaterThan(0));

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('模式保存后已挂载的跟读页即时切换识别门槛', (tester) async {
    var selectedMode = SpeechRecognitionMode.tencent;
    when(() => settings.speechRecognitionMode).thenAnswer((_) => selectedMode);
    when(() => settings.loadSpeechRecognitionSettings())
        .thenAnswer((_) async => _unverifiedSettings);
    final speech = _FakeSpeechRecognitionService();

    await _pumpPage(tester, speech, tts, settings);
    await tester.pump();

    final button = find.widgetWithText(FilledButton, '读一读（需配置）');
    expect(button, findsOneWidget);

    await tester.tap(button);
    await tester.pump();

    expect(find.text('需要配置语音识别'), findsOneWidget);
    expect(find.text('去设置'), findsOneWidget);
    expect(speech.startCalls, 0);

    await tester.tap(find.text('取消'));
    await tester.pump();

    expect(find.text('需要配置语音识别'), findsNothing);
    expect(speech.startCalls, 0);

    // 模拟设置页先持久化模式；当前页面通过共享模式 Provider 收到通知。
    selectedMode = SpeechRecognitionMode.wetype;
    await tester.runAsync(
      () => HiveBoxes.settings.put(
        SettingsRepository.speechRecognitionModeKey,
        selectedMode.name,
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.widgetWithText(FilledButton, '读一读（需配置）'), findsNothing);
    final readButton = find.widgetWithText(FilledButton, '读一读');
    expect(readButton, findsOneWidget);
    await tester.tap(readButton);
    await tester.pump();
    await tester.pump();
    expect(speech.startCalls, 1);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('离线模式模型就绪时可跟读，且不读取腾讯云验证状态', (tester) async {
    when(() => settings.speechRecognitionMode)
        .thenReturn(SpeechRecognitionMode.offline);
    final offlineModelManager = _FakeOfflineAsrModelManager(ready: true);
    final speech = _FakeSpeechRecognitionService();

    await _pumpPage(
      tester,
      speech,
      tts,
      settings,
      offlineModelManager: offlineModelManager,
    );
    expect(find.text('读一读（需安装模型）'), findsNothing);
    await tester.tap(find.text('读一读'));
    await tester.pump();
    await tester.pump();

    expect(speech.startCalls, 1);
    verifyNever(() => settings.loadSpeechRecognitionSettings());
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('离线模式模型未安装时显示安装引导且不开始录音', (tester) async {
    when(() => settings.speechRecognitionMode)
        .thenReturn(SpeechRecognitionMode.offline);
    final offlineModelManager = _FakeOfflineAsrModelManager(ready: false);
    final speech = _FakeSpeechRecognitionService();

    await _pumpPage(
      tester,
      speech,
      tts,
      settings,
      offlineModelManager: offlineModelManager,
    );
    final button = find.widgetWithText(FilledButton, '读一读（需安装模型）');
    expect(button, findsOneWidget);
    await tester.tap(button);
    await tester.pump();

    expect(find.text('需要安装离线模型'), findsOneWidget);
    expect(speech.startCalls, 0);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('点击读一读立即显示准备状态且重复点击不重复启动', (tester) async {
    final start = Completer<void>();
    final speech = _FakeSpeechRecognitionService(startCompleter: start);

    await _pumpPage(tester, speech, tts, settings);
    await tester.tap(find.text('读一读'));
    await tester.tap(find.text('读一读'));
    await tester.pump();

    expect(find.text('准备录音'), findsOneWidget);
    expect(find.text('听一听'), findsNothing);
    expect(find.text('读一读'), findsNothing);

    start.complete();
    await tester.pump();
    await tester.pump();

    expect(speech.startCalls, 1);
    expect(find.text('录音中'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('录音状态显示秒数与聆听提示，点击后进入识别状态并展示结果', (tester) async {
    final recognition = Completer<SpeechRecognitionResult>();
    final speech = _FakeSpeechRecognitionService(stopCompleter: recognition);

    await _pumpPage(tester, speech, tts, settings);
    await tester.pump();
    await tester.tap(find.text('读一读'));
    await tester.pump();
    await tester.pump();

    expect(find.byKey(const ValueKey('read-along-voice-bars')), findsOneWidget);
    expect(find.text('录音中'), findsOneWidget);
    expect(find.text('0秒'), findsOneWidget);
    expect(find.text('正在聆听… 0/15 秒'), findsOneWidget);

    await tester.pump(const Duration(seconds: 1));
    expect(find.text('1秒'), findsOneWidget);
    expect(find.text('正在聆听… 1/15 秒'), findsOneWidget);

    await tester.tap(find.text('录音中'));
    await tester.pump();
    expect(find.text('识别中'), findsOneWidget);
    expect(find.byKey(const ValueKey('read-along-voice-dots')), findsOneWidget);
    expect(speech.stopCalls, 1);

    recognition.complete(const SpeechRecognitionResult(text: '床前明月光'));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));

    final renderedTexts = tester
        .widgetList<Text>(find.byType(Text, skipOffstage: false))
        .map((text) => text.data)
        .whereType<String>()
        .toList();
    expect(
      find.text('100%', skipOffstage: false),
      findsOneWidget,
      reason: '$renderedTexts',
    );
    expect(find.text('系统识别到的文字', skipOffstage: false), findsOneWidget);
    expect(find.text('床前明月光', skipOffstage: false), findsOneWidget);
  });

  testWidgets('腾讯云识别失败时提示重试并回到空闲状态', (tester) async {
    final speech = _FakeSpeechRecognitionService(
      stopError: const TencentAsrException(
        '腾讯云识别失败',
        kind: TencentAsrErrorKind.response,
      ),
    );

    await _pumpPage(tester, speech, tts, settings);
    await tester.tap(find.text('读一读'));
    await tester.pump();
    await tester.pump();

    await tester.tap(find.text('录音中'));
    await tester.pump();
    await tester.pump();

    expect(find.text('腾讯云识别失败'), findsOneWidget);
    expect(find.text('读一读'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('页面退出后录音启动完成会继续取消服务', (tester) async {
    final start = Completer<void>();
    final speech = _FakeSpeechRecognitionService(startCompleter: start);

    await _pumpPage(tester, speech, tts, settings);
    await tester.pump();
    await tester.tap(find.text('读一读'));
    await tester.pump();
    expect(find.text('准备录音'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    expect(speech.cancelCalls, 1);

    start.complete();
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));

    expect(speech.cancelCalls, 2);
    expect(speech.isRecording, isFalse);
  });

  testWidgets('录音启动失败后恢复空闲操作并提示原因', (tester) async {
    final speech = _FakeSpeechRecognitionService(
      startError: const SpeechRecognitionException('录音设备不可用'),
    );

    await _pumpPage(tester, speech, tts, settings);
    await tester.tap(find.text('读一读'));
    await tester.pump();
    await tester.pump();

    expect(find.text('听一听'), findsOneWidget);
    expect(find.text('读一读'), findsOneWidget);
    expect(find.text('录音设备不可用'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('录音达到十五秒后自动进入识别状态', (tester) async {
    final recognition = Completer<SpeechRecognitionResult>();
    final speech = _FakeSpeechRecognitionService(stopCompleter: recognition);

    await _pumpPage(tester, speech, tts, settings);
    await tester.tap(find.text('读一读'));
    await tester.pump();
    await tester.pump();

    await tester.pump(const Duration(seconds: 15));

    expect(speech.stopCalls, 1);
    expect(find.text('识别中'), findsOneWidget);

    recognition.complete(const SpeechRecognitionResult(text: '床前明月光'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('减少动画时状态按钮仍显示稳定的语义和图形', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        builder: appFeedbackTestBuilder,
        home: MediaQuery(
          data: MediaQueryData(
            disableAnimations: true,
            accessibleNavigation: true,
          ),
          child: Scaffold(
            body: ReadAlongVoiceStatusButton(
              status: ReadAlongVoiceStatus.recording,
              elapsedSeconds: 3,
              onPressed: null,
            ),
          ),
        ),
      ),
    );

    expect(find.byKey(const ValueKey('read-along-voice-bars')), findsOneWidget);
    expect(find.text('录音中'), findsOneWidget);
    expect(find.text('3秒'), findsOneWidget);
    final semantics = tester.getSemantics(
      find.byType(ReadAlongVoiceStatusButton),
    );
    expect(semantics.label, '录音中，已录制 3 秒');
    expect(semantics.flagsCollection.isButton, isTrue);
    expect(semantics.flagsCollection.isEnabled, Tristate.isFalse);
  });
}

Future<void> _pumpPage(
  WidgetTester tester,
  SpeechRecognitionService speech,
  TtsService tts,
  SettingsRepository settings, {
  bool settleAnimations = true,
  bool useFactory = false,
  OfflineAsrModelManager? offlineModelManager,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        settingsRepositoryProvider.overrideWithValue(settings),
        if (offlineModelManager != null)
          offlineAsrModelManagerProvider.overrideWithValue(offlineModelManager),
        ttsServiceProvider.overrideWithValue(tts),
        poemByIdProvider(_poemId).overrideWith((ref) => _poem),
        speechRecognitionServiceFactoryProvider.overrideWithValue(() => speech),
      ],
      child: MaterialApp(
        builder: appFeedbackTestBuilder,
        home: MediaQuery(
          data: const MediaQueryData(
            disableAnimations: true,
            accessibleNavigation: true,
          ),
          child: PoemReadAlongPage(
            poemId: _poemId,
            speechRecognitionService: useFactory ? null : speech,
          ),
        ),
      ),
    ),
  );
  if (settleAnimations) {
    await tester.pump(const Duration(seconds: 1));
  }
}

final class _FakeOfflineAsrModelManager implements OfflineAsrModelManager {
  _FakeOfflineAsrModelManager({required this.ready});

  final bool ready;
  int checks = 0;

  @override
  OfflineAsrModelState get state => OfflineAsrModelState(
    phase: ready ? OfflineAsrModelPhase.ready : OfflineAsrModelPhase.missing,
  );

  @override
  Stream<OfflineAsrModelState> get stateChanges => const Stream.empty();

  @override
  Future<String> get modelDirectoryPath async => '/test/offline-model';

  @override
  Future<bool> isReady() async {
    checks++;
    return ready;
  }

  @override
  Future<void> downloadAndInstall() async {}

  @override
  Future<void> deleteModel() async {}

  @override
  Future<void> cancelDownload() async {}

  @override
  Future<void> dispose() async {}
}
