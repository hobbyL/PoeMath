// lib/features/math/math_practice_page.dart
//
// 口算练习页：题目展示 → 用户输入 → 判定反馈 → 分步讲解。

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'package:poemath/core/services/sound_service.dart';
import 'package:poemath/core/routing/app_routes.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/utils/logger.dart';
import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/core/utils/responsive_layout.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/core/widgets/celebration_dialog.dart';
import 'package:poemath/core/widgets/confetti_overlay.dart';
import 'package:poemath/data/models/math_session.dart';
import 'package:poemath/data/models/achievement.dart';
import 'package:poemath/data/models/user_stats.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/data/providers/achievement_providers.dart';
import 'package:poemath/domain/daily_goal_activity.dart';
import 'package:poemath/domain/learning_reward_calculator.dart';
import 'package:poemath/domain/pet/pet_reward_policy.dart';
import 'package:poemath/features/home/providers/home_providers.dart';
import 'package:poemath/features/math/providers/math_providers.dart';
import 'package:poemath/features/math/widgets/math_ai_explain_sheet.dart';
import 'package:poemath/features/math/widgets/math_text.dart';
import 'package:poemath/features/math/widgets/number_keypad.dart';
import 'package:poemath/features/math/widgets/session_result_dialog.dart';
import 'package:poemath/features/math/widgets/vertical_calc_widget.dart';
import 'package:poemath/features/math/widgets/vertical_process_input.dart';
import 'package:poemath/math_engine/models/vertical_attempt.dart';
import 'package:poemath/math_engine/math_engine_api.dart';
import 'package:poemath/features/math/math_practice_request.dart';
import 'package:poemath/features/math/practice_clock.dart';
import 'package:poemath/features/math/practice_resume_prompt.dart';
import 'package:poemath/data/repositories/practice_draft_repository.dart';
import 'package:poemath/data/repositories/math_adventure_repository.dart';
import 'package:poemath/data/repositories/activity_settlement_ledger.dart';
import 'package:poemath/domain/math_adventure_catalog.dart';
import 'package:poemath/features/math/adventure/math_adventure_providers.dart';

class MathPracticePage extends ConsumerStatefulWidget {
  const MathPracticePage({
    super.key,
    this.resume = false,
    this.adventureNode,
    this.fromMap = false,
  });
  final bool resume;
  final MathAdventureNode? adventureNode;
  final bool fromMap;

  @override
  ConsumerState<MathPracticePage> createState() => _MathPracticePageState();
}

class _MathPracticePageState extends ConsumerState<MathPracticePage> {
  final _answerController = TextEditingController();
  final _focusNode = FocusNode();
  late final CelebrationController _confettiController;

  /// 当前判定结果（null = 尚未作答）
  AnswerJudgement? _judgement;

  /// 是否展示分步解答
  bool _showSteps = false;

  /// 每题作答记录
  final List<ProblemRecord> _problemRecords = [];

  /// 练习开始时间
  late DateTime _startTime;

  /// 当前 session ID
  late String _sessionId;
  DateTime? _completedAt;
  String? _petRewardIntentJson;
  bool _submitting = false;

  /// 当前连续答对数（答错时清零）
  int _consecutiveCorrect = 0;

  /// 本次练习最佳连续答对数
  int _bestConsecutive = 0;

  /// 当前页面固定使用的题数，避免“再练一组”丢失临时覆盖。
  int? _sessionBatchSize;
  MathPracticeRequest? _request;
  String? _generationError;
  late final PracticeDraftRepository _drafts;
  late final PracticeClock _clock;
  List<MathProblem> _sessionProblems = [];
  int _draftIndex = 0;
  bool _ready = false;
  bool _draftDisabled = false;
  Timer? _draftTimer;
  VerticalAttempt _verticalAttempt = const VerticalAttempt();
  String _verticalField = 'ones';
  MathAdventureRepository? _adventure;
  StreamSubscription<String>? _profileSubscription;
  bool _adventureClaimed = false;
  String? _adventureFeedback;
  Set<MathAdventureRegion> _adventureSouvenirs = const {};
  bool _leavingAdventure = false;
  bool _exitApproved = false;
  String get _draftKind =>
      widget.adventureNode == null ? 'math' : MathAdventureNode.draftKind;
  String? get _draftScope => widget.adventureNode?.scope;

  void _assertAdventure() {
    if (_adventure == null) return;
    _adventure!.assertCurrent();
    if (!_adventureClaimed) throw StateError('探险练习尚未取得草稿');
    _drafts.assertOwner(_draftKind, scope: _draftScope!);
  }

  Future<T> _practiceGuard<T>(Future<T> Function() action) => _drafts.guard(
    () => ActivitySettlementLedger.withGuard(_assertAdventure, () async {
      _assertAdventure();
      return action();
    }),
  );

  @override
  void initState() {
    super.initState();
    _drafts = widget.adventureNode == null
        ? PracticeDraftRepository()
        : ref.read(mathAdventureDraftRepositoryProvider)();
    _startTime = DateTime.now();
    _sessionId = DateTime.now().microsecondsSinceEpoch.toString();
    _confettiController = CelebrationController();
    _clock = PracticeClock()..onPause = _saveOnPause;
    if (widget.adventureNode != null) {
      _adventure = ref.read(mathAdventureRepositoryProvider);
      _profileSubscription = ProfileScope.changes.listen((_) {
        _draftTimer?.cancel();
        _clock.finish();
        _draftDisabled = true;
        if (mounted) {
          setState(() {
            _ready = false;
            _generationError = '学习档案已切换，请返回地图重新进入';
          });
        }
      });
    }
    _answerController.addListener(_queueDraftSave);

    // 延迟到 build 之后初始化题目
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_initialize());
    });
  }

  Future<void> _initialize() async {
    try {
      if (widget.adventureNode != null) {
        await _initializeAdventure();
        return;
      }
      final draft = _drafts.get('math');
      // 本次入口想练什么（口算/竖式卡片各自 setNext 的意图）。
      // 在弹恢复框**之前**同步捕获：`consume()` 会清空 provider，
      // 弹窗 await 后再读就拿不到了。peek() 只读不消费。
      final intent = ref.read(nextMathPracticeRequestProvider.notifier).peek();
      if (draft != null) {
        // 意图分流：从口算/竖式卡片进入时，用户已经选定了方案。
        // 若待恢复的草稿是**另一种**方案（如从竖式入口遇到普通草稿），
        // 不弹恢复框、直接丢弃旧草稿开始新练习 —— 恢复它等于劫持入口
        // 意图（用户点"竖式计算"却被带回普通口算），而静默丢弃 setNext
        // 的请求还会让"开始新练习"也偏离所选方案。
        // 首页 `?resume=1` 与无预设请求的进入（intent == null）不受影响，
        // 仍走原弹窗/直接恢复语义。
        final draftIsVertical =
            (draft['request'] as Map<String, dynamic>?)?['mode'] ==
            ProblemMode.vertical.name;
        final intentIsVertical = intent?.mode == ProblemMode.vertical;
        final sameScheme =
            intent == null || draftIsVertical == intentIsVertical;

        final resume = !sameScheme
            ? false // 意图不同：丢草稿走新练习（下方 remove）。
            : widget.resume
            ? true
            : await choosePracticeResume(context, '口算');
        if (!mounted) return;
        if (resume == null) {
          if (context.canPop()) {
            context.pop();
          } else {
            context.go(AppRoutes.home);
          }
          return;
        }
        if (resume) {
          ref.read(nextMathPracticeRequestProvider.notifier).consume();
          await _restoreDraft(draft);
          return;
        }
        await _drafts.remove('math');
      }
      if (mounted) _generateProblems();
    } catch (error, stack) {
      AppLogger.e(
        '续练初始化失败',
        tag: 'MathPractice',
        error: error,
        stackTrace: stack,
      );
      if (!mounted) return;
      if (_ready) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('练习已恢复，进度或结算暂未保存，请重试')));
      } else {
        setState(
          () => _generationError =
              widget.adventureNode != null && error is StateError
              ? error.message.toString()
              : '上次练习暂时无法恢复，请返回首页放弃草稿后重试',
        );
      }
    }
  }

  Future<void> _initializeAdventure() async {
    final node = widget.adventureNode!;
    node.validate();
    _adventure!.assertCurrent();
    final draft = _drafts.get(_draftKind, scope: _draftScope);
    if (draft != null) {
      final resume = widget.resume
          ? true
          : await choosePracticeResume(context, node.skill.label);
      if (!mounted) return;
      _adventure!.assertCurrent();
      if (resume == null) {
        _returnToMap();
        return;
      }
      if (resume) {
        final request = MathPracticeRequest.fromJson(
          draft['request'] as Map<String, dynamic>,
        );
        if (request.adventureProfileId != _adventure!.profileId ||
            request.adventureNode?.scope != node.scope) {
          throw const FormatException('草稿与探险节点不一致');
        }
        _claimAdventure();
        await _restoreDraft(draft);
        return;
      }
    }
    _prepareAdventureRequest();
    _claimAdventure();
    if (draft != null) {
      await _drafts.remove(
        _draftKind,
        scope: _draftScope,
        sessionId: draft['sessionId'] as String?,
      );
    }
    // 删除会释放 owner；新题组重新取得所有权。
    _claimAdventure();
    if (mounted) _generateProblems();
  }

  void _claimAdventure() {
    _adventure!.assertCurrent();
    _drafts.claim(_draftKind, scope: _draftScope!);
    _adventureClaimed = true;
  }

  void _prepareAdventureRequest() {
    final node = widget.adventureNode!;
    final settings = ref.read(settingsRepositoryProvider);
    if (settings.selectedGrade != node.grade ||
        settings.selectedSemester != node.semester) {
      throw StateError('学习册次已变化，请返回地图选择当前关卡');
    }
    final difficulty = DifficultyLevel.values.byName(settings.mathDifficulty);
    _adventure!.assertCanStart(node, difficulty);
    _request = MathPracticeRequest(
      grade: node.grade,
      semester: node.semester,
      count: settings.mathBatchSize,
      difficulty: difficulty,
      skillId: node.skillId,
      adventureProfileId: _adventure!.profileId,
    );
    _sessionBatchSize = _request!.count;
  }

  void _returnToMap() {
    if (!mounted || _exitApproved) return;
    // 先刷新 PopScope；完成态草稿删除后，页面可能尚未重建。
    setState(() => _exitApproved = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (widget.fromMap && context.canPop()) {
        context.pop();
      } else {
        context.go(AppRoutes.mathAdventure);
      }
    });
  }

  Future<void> _leaveAdventure() async {
    if (_leavingAdventure || _submitting || _isFinishing) return;
    _leavingAdventure = true;
    _draftTimer?.cancel();
    try {
      try {
        _assertAdventure();
      } on StateError {
        // 已由新页面接管或恢复了数据，离开时不能再回写旧快照。
        _draftDisabled = true;
      }
      await _saveDraft();
      if (!mounted) return;
      _returnToMap();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('练习暂未保存，请重试返回。')));
      }
    } finally {
      _leavingAdventure = false;
    }
  }

  Future<void> _restoreDraft(Map<String, dynamic> draft) async {
    final problems = (draft['problems'] as List<dynamic>)
        .map((p) => MathProblem.fromJson(p as Map<String, dynamic>))
        .toList();
    final records = (draft['records'] as List<dynamic>)
        .map((r) => ProblemRecord.fromJson(r as Map<String, dynamic>))
        .toList();
    final index = draft['index'] as int;
    if (problems.isEmpty ||
        index < 0 ||
        index >= problems.length ||
        records.length < index ||
        records.length > index + 1) {
      throw const FormatException('草稿答题位置无效');
    }
    _request = MathPracticeRequest.fromJson(
      draft['request'] as Map<String, dynamic>,
    );
    final modes = _request!.modes;
    final operationCounts = _request!.operationCounts;
    if (operationCounts != null &&
        (problems.length != _request!.count ||
            problems.any(
              (p) => modes == null
                  ? !operationCounts.contains(p.operationCount)
                  : !operationCounts
                        .valuesForMode(p.mode)
                        .contains(p.operationCount),
            ))) {
      throw const FormatException('草稿题目与运算次数不一致');
    }
    if (modes != null &&
        (problems.length != _request!.count ||
            problems.any((p) => !modes.contains(p.mode)))) {
      throw const FormatException('草稿题目与所选题型不一致');
    }
    if (widget.adventureNode != null &&
        (problems.length != _request!.count ||
            problems.any(
              (p) =>
                  p.skillId != widget.adventureNode!.skillId ||
                  p.grade != _request!.grade ||
                  p.semester != _request!.semester,
            ))) {
      throw const FormatException('探险题组与节点不一致');
    }
    _sessionBatchSize = _request!.count;
    _sessionProblems = problems;
    _draftIndex = index;
    _problemRecords.addAll(records);
    _sessionId = draft['sessionId'] as String;
    _startTime = DateTime.parse(draft['startedAt'] as String);
    _completedAt = DateTime.tryParse(draft['completedAt'] as String? ?? '');
    _petRewardIntentJson =
        draft['petRewardIntentJson'] as String? ??
        (_completedAt == null ? null : '');
    _consecutiveCorrect = draft['consecutiveCorrect'] as int? ?? 0;
    _bestConsecutive = draft['bestConsecutive'] as int? ?? 0;
    _clock.start(elapsedMilliseconds: draft['elapsedMilliseconds'] as int);
    if (_completedAt != null) _clock.finish();
    _answerController.text = draft['input'] as String? ?? '';
    if (draft['verticalAttempt'] case final Map<String, dynamic> attempt) {
      _verticalAttempt = VerticalAttempt.fromJson(attempt);
    }
    final currentProblem = problems[index];
    if (VerticalAttempt.supports(currentProblem) &&
        !VerticalAttempt.supportsProcess(currentProblem)) {
      final fields = VerticalAttempt.fieldsFor(currentProblem);
      final legacyInput = _answerController.text;
      // 原先乘法等竖式使用完整答案框，空的逐位草稿需接回已输入的结果。
      if (fields.every((entry) => _verticalAttempt.field(entry.$1).isEmpty) &&
          RegExp(r'^\d+$').hasMatch(legacyInput) &&
          legacyInput.length <= fields.length) {
        final digits = legacyInput.padLeft(fields.length, '0');
        for (var i = 0; i < fields.length; i++) {
          _verticalAttempt = _verticalAttempt.withField(
            fields[i].$1,
            digits[i],
          );
        }
        _answerController.clear();
      }
    }
    // 旧草稿可能停留在已移除的进退位栏，恢复到可填写的结果数位。
    final savedField = draft['verticalField'] as String?;
    _verticalField =
        VerticalAttempt.supports(problems[index]) &&
            VerticalAttempt.fieldsFor(problems[index])
                .any((entry) => entry.$1 == savedField)
        ? savedField!
        : 'ones';
    ref.read(mathProblemsProvider.notifier).state = problems;
    ref.read(mathCurrentIndexProvider.notifier).state = index;
    ref.read(mathAnsweredCountProvider.notifier).state = records.length;
    ref.read(mathCorrectCountProvider.notifier).state = records
        .where((r) => r.isCorrect)
        .length;
    if (records.length > index) {
      final record = records[index];
      _judgement = _judgeRecordedAnswer(problems[index], record);
    }
    _submitting = true;
    if (mounted) setState(() => _ready = true);
    try {
      if (records.isNotEmpty) await _persistProgress();
      if (_completedAt != null && mounted) await _finishSession();
    } finally {
      _submitting = false;
      if (mounted) setState(() {});
    }
  }

  AnswerJudgement _judgeRecordedAnswer(
    MathProblem problem,
    ProblemRecord record,
  ) {
    if (!VerticalAttempt.supports(problem) || record.attempt == null) {
      return MathEngine.judge(problem, record.userAnswer);
    }
    final judgement = VerticalAttempt.fromJson(record.attempt!).judge(problem);
    if (judgement.isCorrect == record.isCorrect) return judgement;
    // 已答题的历史判定与统计保持一致，新规则仅用于之后的作答和重练。
    return AnswerJudgement(
      isCorrect: record.isCorrect,
      diagnosis: record.isCorrect
          ? null
          : const MistakeDiagnosis(
              category: VerticalAttempt.errorCategory,
              template: '这道题按原练习规则记录为答错；重新练习只检查结果各数位。',
            ),
      correctSteps: judgement.correctSteps,
    );
  }

  Future<void> _saveDraft() async {
    if (!_ready ||
        _draftDisabled ||
        _sessionProblems.isEmpty ||
        _request == null) {
      return;
    }
    _assertAdventure();
    await _drafts.save(_draftKind, {
      'sessionId': _sessionId,
      'startedAt': _startTime.toIso8601String(),
      'completedAt': _completedAt?.toIso8601String(),
      'petRewardIntentJson': _petRewardIntentJson,
      'elapsedMilliseconds': _clock.elapsedMilliseconds,
      'request': _request!.toJson(),
      'index': _draftIndex,
      'input': _answerController.text,
      'verticalAttempt': _verticalAttempt.toJson(),
      'verticalField': _verticalField,
      'problems': _sessionProblems.map((p) => p.toJson()).toList(),
      'records': _problemRecords.map((r) => r.toJson()).toList(),
      'consecutiveCorrect': _consecutiveCorrect,
      'bestConsecutive': _bestConsecutive,
    }, scope: _draftScope);
  }

  void _queueDraftSave() {
    if (_draftDisabled) return;
    _draftTimer?.cancel();
    _draftTimer = Timer(const Duration(milliseconds: 200), () {
      unawaited(
        _saveDraft().catchError((Object error, StackTrace stack) {
          AppLogger.e(
            '续练草稿保存失败',
            tag: 'MathPractice',
            error: error,
            stackTrace: stack,
          );
        }),
      );
    });
  }

  void _saveOnPause() {
    _draftTimer?.cancel();
    unawaited(
      _saveDraft().catchError((Object error, StackTrace stack) {
        AppLogger.e(
          '暂停时保存草稿失败',
          tag: 'MathPractice',
          error: error,
          stackTrace: stack,
        );
      }),
    );
  }

  void _generateProblems() {
    final settingsRepo = ref.read(settingsRepositoryProvider);
    final batchSize = _sessionBatchSize ??= ref
        .read(mathBatchSizeOverrideProvider.notifier)
        .consumeOr(settingsRepo.mathBatchSize);
    final defaultDifficulty = DifficultyLevel.values.firstWhere(
      (d) => d.name == settingsRepo.mathDifficulty,
      orElse: () => DifficultyLevel.medium,
    );
    final preferredMode = ref.read(mathPracticeModeProvider);
    final preferredModes = preferredMode == null
        ? ref.read(mathPracticeModesProvider)
        : null;
    final request = _request ??=
        ref.read(nextMathPracticeRequestProvider.notifier).consume() ??
        MathPracticeRequest(
          grade: ref.read(mathGradeProvider),
          semester: ref.read(mathSemesterProvider),
          count: batchSize,
          mode: preferredMode,
          modes: preferredModes,
          difficulty: defaultDifficulty,
          operationCounts: preferredMode == ProblemMode.vertical
              ? null
              : preferredModes == null
              ? settingsRepo.mathOperationCounts?.forMode(preferredMode)
              : settingsRepo.mathOperationCounts?.forModes(preferredModes),
        );
    final grade = request.grade;
    final semester = request.semester;
    final difficulty = request.difficulty;
    var practiceMode = request.mode;
    var practiceModes = request.modes;
    var operationCounts = request.operationCounts;

    if (practiceModes != null) {
      final supported = MathEngine.supportedModes(
        grade: grade,
        semester: semester,
        difficulty: difficulty,
        explicitOperationCounts: operationCounts != null,
      );
      final kept = practiceModes.retaining(supported);
      if (kept != practiceModes) {
        practiceModes = kept;
        operationCounts = operationCounts?.forModes(kept);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              kept == null ? '所选题型不适用于当前年级或难度，已切换为综合练习' : '已移除当前年级或难度不支持的题型',
            ),
          ),
        );
      }
    }

    if (practiceMode != null &&
        !MathEngine.supportedModes(
          grade: grade,
          semester: semester,
          difficulty: difficulty,
          explicitOperationCounts: request.operationCounts != null,
        ).contains(practiceMode)) {
      if (request.skillId != null) {
        setState(() => _generationError = '当前年级或难度不支持此专项模式，请返回选择其他练习');
        ref.read(mathProblemsProvider.notifier).state = [];
        return;
      }
      practiceMode = null;
      operationCounts = operationCounts?.forMode(null);
      ref.read(mathPracticeModeProvider.notifier).state = null;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('所选模式不适用于当前年级或难度，已切换为综合练习')));
    }

    // 草稿冻结实际使用的组合，后续修改常用偏好不改变本轮题型。
    if (practiceMode != request.mode ||
        practiceModes != request.modes ||
        operationCounts != request.operationCounts) {
      _request = MathPracticeRequest(
        grade: grade,
        semester: semester,
        count: request.count,
        difficulty: difficulty,
        mode: practiceMode,
        modes: practiceModes,
        skillId: request.skillId,
        verticalProcessOnly: request.verticalProcessOnly,
        adventureProfileId: request.adventureProfileId,
        operationCounts: operationCounts,
      );
    }

    List<MathProblem> problems;
    try {
      problems = MathEngine.generateBatch(
        grade: grade,
        semester: semester,
        count: request.count,
        mode: practiceMode,
        modes: practiceModes,
        difficulty: difficulty,
        skillId: request.skillId,
        verticalProcessOnly: request.verticalProcessOnly,
        operationCounts: operationCounts,
      );
    } catch (_) {
      ref.read(mathProblemsProvider.notifier).state = [];
      setState(() => _generationError = '当前册次或模式无法生成这一专项，请返回调整选择');
      return;
    }
    _generationError = null;
    _sessionProblems = problems;
    _draftIndex = 0;
    _verticalAttempt = const VerticalAttempt();
    _verticalField = 'ones';
    _draftDisabled = false;
    _ready = true;
    _clock.start();
    _queueDraftSave();

    ref.read(mathProblemsProvider.notifier).state = problems;
    ref.read(mathCurrentIndexProvider.notifier).state = 0;
    ref.read(mathCorrectCountProvider.notifier).state = 0;
    ref.read(mathAnsweredCountProvider.notifier).state = 0;
  }

  @override
  void dispose() {
    unawaited(_profileSubscription?.cancel());
    _draftTimer?.cancel();
    _clock.dispose();
    unawaited(
      _saveDraft().catchError((Object error, StackTrace stack) {
        AppLogger.e(
          '退出时保存草稿失败',
          tag: 'MathPractice',
          error: error,
          stackTrace: stack,
        );
      }),
    );
    _answerController.dispose();
    _focusNode.dispose();
    _confettiController.dispose();
    super.dispose();
  }

  /// 按固定题组和题序写入检查点，恢复后允许幂等重放。
  Future<void> _persistProgress() async {
    final sessionProblems = List<MathProblem>.of(_sessionProblems);
    final bestStreak = _bestConsecutive;
    final records = List<ProblemRecord>.of(_problemRecords);
    final answered = ref.read(mathAnsweredCountProvider);
    final correctCount = ref.read(mathCorrectCountProvider);
    final duration = _clock.elapsedSeconds;
    final sessions = ref.read(mathSessionRepositoryProvider);
    final stats = ref.read(userStatsRepositoryProvider);
    final mistakes = ref.read(mathMistakeRepoProvider);

    // 更新运行中的 session（同一 ID 覆盖写入）
    final session = MathSession(
      id: _sessionId,
      profileId: ProfileScope.currentId,
      grade: _request!.grade,
      problemType: 'mixed',
      totalProblems: answered,
      correctCount: correctCount,
      durationSeconds: duration,
      starsEarned: 0,
      startedAt: _startTime,
      finishedAt: DateTime.now(),
      isComplete: false,
      semester: _request!.semester,
      difficulty: _request!.difficulty.name,
      problemsJson: jsonEncode(records.map((r) => r.toJson()).toList()),
    );
    // 恢复必须排空整个检查点，不能在会话与统计/错题之间截断。
    await _practiceGuard(() async {
      if (_completedAt == null) await sessions.save(session);

      // 增量更新用户统计（每题 +1），与其余练习页共用同一仓储写入路径。
      for (var i = 0; i < records.length; i++) {
        _assertAdventure();
        await stats.recordMathAttempt(
          isCorrect: records[i].isCorrect,
          bestStreak: bestStreak,
          activityId: 'math_attempt:$_sessionId:$i',
        );
        final record = records[i];
        if (!record.isCorrect) {
          _assertAdventure();
          final problem = sessionProblems[i];
          final judgement = _judgeRecordedAnswer(problem, record);
          await mistakes.recordWrong(
            problemText: problem.problemText,
            correctAnswer: problem.answerText,
            userAnswer: record.userAnswer,
            problemType: _problemTypeLabel(problem),
            grade: problem.grade,
            errorType: judgement.diagnosis?.category,
            solutionStepsJson: _stepsToJson(judgement.correctSteps),
            skillId: problem.skillId,
            semester: problem.semester,
            problemJson: jsonEncode(problem.toJson()),
            attemptJson: record.attempt == null
                ? null
                : jsonEncode(record.attempt),
            activityId: 'math_mistake_attempt:$_sessionId:$i',
          );
        }
      }
    });

    if (mounted) {
      ref.invalidate(userStatsProvider);
      ref.invalidate(todayMathCountProvider);
      ref.invalidate(mathMistakeRepoProvider);
    }
  }

  void _submitAnswer() {
    final problem = ref.read(currentProblemProvider);
    if (problem == null || _judgement != null) return;

    if (VerticalAttempt.supports(problem)) {
      if (_verticalAttempt.complete(problem)) {
        _processAnswer(problem, _verticalAttempt.answer(problem));
      }
      return;
    }
    final userAnswer = _answerController.text.trim();
    if (userAnswer.isEmpty) return;

    _processAnswer(problem, userAnswer);
  }

  /// 处理比大小模式的作答。
  void _submitCompareAnswer(String symbol) {
    final problem = ref.read(currentProblemProvider);
    if (problem == null || _judgement != null) return;

    _processAnswer(problem, symbol);
  }

  Future<void> _processAnswer(MathProblem problem, String userAnswer) async {
    if (_submitting) return;
    final process = VerticalAttempt.supports(problem) ? _verticalAttempt : null;
    final judgement =
        process?.judge(problem) ?? MathEngine.judge(problem, userAnswer);
    setState(() {
      _submitting = true;
      _judgement = judgement;
      _showSteps = false;
    });

    // 音效和触觉反馈
    final sound = ref.read(soundServiceProvider);
    final haptic = ref.read(hapticServiceProvider);
    ref.read(mathAnsweredCountProvider.notifier).update((s) => s + 1);
    if (judgement.isCorrect) {
      ref.read(mathCorrectCountProvider.notifier).update((s) => s + 1);
      _consecutiveCorrect++;
      if (_consecutiveCorrect > _bestConsecutive) {
        _bestConsecutive = _consecutiveCorrect;
      }
    } else {
      _consecutiveCorrect = 0;
    }

    // 记录本题详情
    _problemRecords.add(
      ProblemRecord(
        problemText: problem.problemText,
        answerText: problem.answerText,
        userAnswer: userAnswer,
        isCorrect: judgement.isCorrect,
        skillId: problem.skillId,
        problem: problem.toJson(),
        attempt: process?.toJson(),
      ),
    );

    try {
      await _saveDraft();
      await _persistProgress();
      sound.play(judgement.isCorrect ? SoundEffect.correct : SoundEffect.wrong);
      if (judgement.isCorrect) {
        await haptic.medium();
        if (mounted) _confettiController.play();
      } else {
        await haptic.heavy();
      }
    } on Object catch (error, stackTrace) {
      AppLogger.e(
        '答题反馈失败',
        tag: 'MathPractice',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('本题进度暂未保存，下一步会重试，请勿强制关闭应用')),
        );
      }
    } finally {
      _submitting = false;
      if (mounted) setState(() {});
    }
  }

  String _problemTypeLabel(MathProblem problem) {
    if (problem.resultForm == ResultForm.fraction) return 'fraction';
    if (problem.resultForm == ResultForm.decimal) return 'decimal';
    if (problem.resultForm == ResultForm.withRemainder) return 'remainder';
    if (problem.operators.length > 1) return 'mixed';
    final op = problem.operators.first;
    switch (op) {
      case Operator.add:
        return 'addition';
      case Operator.subtract:
        return 'subtraction';
      case Operator.multiply:
        return 'multiplication';
      case Operator.divide:
        return 'division';
    }
  }

  String? _stepsToJson(List<SolutionStep> steps) {
    if (steps.isEmpty) return null;
    // 简单的序列化：description|||expression|||resultHint
    return steps
        .map((s) => '${s.description}|||${s.expression}|||${s.resultHint}')
        .join('\n');
  }

  /// 是否正在结算中，防止多次调用。
  bool _isFinishing = false;

  Future<void> _nextProblem() async {
    if (_submitting || _judgement == null || !mounted) return;
    setState(() => _submitting = true);
    try {
      await _saveDraft();
      await _persistProgress();
      if (!mounted) return;
      if (_draftIndex + 1 >= _sessionProblems.length) {
        if (!_isFinishing) {
          _isFinishing = true;
          await _finishSession();
        }
        return;
      }
      ref.read(mathCurrentIndexProvider.notifier).update((s) => s + 1);
      _draftIndex++;
      _answerController.clear();
      _verticalAttempt = const VerticalAttempt();
      _verticalField = 'ones';
      setState(() {
        _judgement = null;
        _showSteps = false;
      });
      _focusNode.requestFocus();
      await _saveDraft();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('答题进度或结算保存失败，请重试')));
      }
    } finally {
      _submitting = false;
      if (mounted) setState(() {});
    }
  }

  Future<void> _finishSession() async {
    // 结算主体包 `try/finally`：任一 await 抛错（Hive IO、成就检查等）都必须
    // 复位 `_isFinishing`，否则 `_nextProblem` 的防重入守卫会永久拦住后续结算，
    // 用户只能退出页面才能恢复。与 `poem_quiz_page._finishQuiz` 同法。
    try {
      await _settleSession();
    } finally {
      _isFinishing = false;
      if (mounted) setState(() {});
    }
  }

  Future<void> _settleSession() async {
    _assertAdventure();
    if (widget.adventureNode != null &&
        (_problemRecords.length != _request!.count ||
            _sessionProblems.length != _request!.count)) {
      throw StateError('完成整组练习后才能走向下一站');
    }
    final grade = _request!.grade;
    final problems = ref.read(mathProblemsProvider);
    final correctCount = ref.read(mathCorrectCountProvider);
    final completedAt = _completedAt ??= DateTime.now();
    _clock.finish();
    final duration = _clock.elapsedSeconds;

    final stars = LearningRewardCalculator.calculateStars(
      activityType: LearningActivityType.mathPractice,
      totalItems: problems.length,
      successfulItems: correctCount,
    );

    // 保存 session
    final session = MathSession(
      id: _sessionId,
      profileId: ProfileScope.currentId,
      grade: grade,
      problemType: 'mixed',
      totalProblems: problems.length,
      correctCount: correctCount,
      durationSeconds: duration,
      starsEarned: stars,
      startedAt: _startTime,
      finishedAt: completedAt,
      semester: _request!.semester,
      difficulty: _request!.difficulty.name,
      problemsJson: jsonEncode(_problemRecords.map((r) => r.toJson()).toList()),
    );

    final repo = ref.read(mathSessionRepoProvider);
    final activityRepo = ref.read(learningActivityRepositoryProvider);
    final statsRepo = ref.read(userStatsRepoProvider);
    final checkInRepo = ref.read(checkInRepoProvider);
    _petRewardIntentJson ??= activityRepo.capturePetReward(
      id: 'math_practice:${session.id}',
      activityType: LearningActivityType.mathPractice,
      completedAt: completedAt,
      petRewardEvidence: PetRewardEvidence(
        activityCompletedAndSaved: true,
        hasRealParticipation: _problemRecords.isNotEmpty,
      ),
    );
    late final int levelBeforeReward;
    List<Achievement>? adventureAchievements;
    // 关联结算共用一次登记；动画与导航留在屏障外。
    await _practiceGuard(() async {
      await _saveDraft();
      _assertAdventure();
      await repo.save(session);
      _assertAdventure();
      final activityId = 'math_practice:${session.id}';
      await activityRepo.record(
        id: activityId,
        activityType: LearningActivityType.mathPractice,
        totalItems: problems.length,
        successfulItems: correctCount,
        starsEarned: stars,
        durationSeconds: duration,
        completedAt: completedAt,
        petRewardIntentJson: _petRewardIntentJson,
      );
      _assertAdventure();

      // 做题数和连对数已在 _persistProgress() 中逐题更新，只需添加星星
      levelBeforeReward = statsRepo.get().level;
      if (stars > 0) {
        await statsRepo.addStars(stars, activityId: activityId);
      }
      await checkInRepo.updateForDate(
        completedAt,
        activityId: activityId,
        addMathTotal: problems.length,
        addMathCorrect: correctCount,
        addStars: stars,
        addDuration: duration,
      );
      if (widget.adventureNode != null) {
        // 成就也是结算的一部分；失败时仍保留完成态草稿供重试。
        adventureAchievements = await ref
            .read(achievementServiceProvider)
            .check(
              latestSession: session,
              mutation: _drafts,
              ensureCurrent: _assertAdventure,
            );
      }
      if (widget.adventureNode case final node?) {
        // 用完整的逐题记录判定；续练或结算重试也不能只凭计数解锁。
        final passed = _problemRecords.every((record) => record.isCorrect);
        _adventureSouvenirs = const {};
        if (passed) {
          final completion = await _adventure!.complete(
            node: node,
            difficulty: _request!.difficulty,
            totalProblems: _request!.count,
            correctCount: _problemRecords.where((r) => r.isCorrect).length,
            ensureCurrent: _assertAdventure,
          );
          _adventureSouvenirs = completion.newRegions
              .map((id) => MathAdventureRegion.fromId(id)!)
              .toSet();
          final next = MathAdventureCatalog.current(
            MathAdventureCatalog.route(
              grade: node.grade,
              semester: node.semester,
              difficulty: _request!.difficulty,
            ),
            completion.progress.completedSkillIds,
          );
          _adventureFeedback = completion.newRegions.isNotEmpty
              ? '收集到${_adventureSouvenirs.map((r) => r.souvenir).join('、')}！'
              : next == null
              ? '本册小路已走完，新的发现都在纪念册里。'
              : '${node.skill.label}已通过，下一站：${next.label}';
        } else {
          _adventureFeedback =
              '本组有 ${_problemRecords.where((r) => !r.isCorrect).length} 道错题。'
              '先看看错题，再挑战一次；整组全对才能解锁下一站。';
        }
      }
      _assertAdventure();
      _draftDisabled = true;
      try {
        await _drafts.remove(
          _draftKind,
          scope: _draftScope,
          sessionId: _sessionId,
        );
      } catch (_) {
        _draftDisabled = false;
        rethrow;
      }
    });

    _adventure?.assertCurrent();

    // addStars 会同步重算等级；页面仅负责展示升级反馈。
    final updatedStats = statsRepo.get();
    if (updatedStats.level > levelBeforeReward) {
      if (mounted) {
        showCelebration(
          context,
          type: CelebrationType.levelUp,
          subtitle: updatedStats.level < UserStats.levelNames.length
              ? UserStats.levelNames[updatedStats.level]
              : '诗仙',
        );
      }
    }

    // 成就自动检查
    if (!mounted) return;
    final newlyUnlocked =
        adventureAchievements ??
        await ref
            .read(achievementServiceProvider)
            .check(latestSession: session, mutation: _drafts);
    if (!mounted) return;

    // 刷新首页统计 providers
    ref.invalidate(userStatsProvider);
    ref.invalidate(todayCheckInProvider);
    ref.invalidate(todayMathCountProvider);
    ref.invalidate(todayMathPracticeGroupsProvider);
    ref.invalidate(todayMathCheckInAccuracyMetProvider);
    ref.invalidate(unlockedAchievementsCountProvider);
    ref.invalidate(recentSessionsProvider);
    ref.invalidate(totalProblemsCountProvider);
    ref.invalidate(overallAccuracyProvider);

    if (!mounted) return;

    // 成就解锁庆祝
    if (newlyUnlocked.isNotEmpty) {
      _confettiController.play();
      final names = newlyUnlocked.map((a) => a.title).join('、');
      // await 到庆祝弹窗关闭为止，再弹结果对话框（避免两窗重叠）。
      await showCelebration(
        context,
        type: CelebrationType.achievement,
        subtitle: names,
      );
      if (!mounted) return;
    }

    ref.read(soundServiceProvider).playCompletion();
    final action = await showDialog<String>(
      context: context,
      // 允许点击空白收起：返回值 null 走 else 分支（返回上一页）。
      barrierDismissible: true,
      builder: (context) => SessionResultDialog(
        totalProblems: problems.length,
        correctCount: correctCount,
        durationSeconds: duration,
        starsEarned: stars,
        checkInAccuracyRequired:
            ref.read(dailyGoalTypesProvider).contains(DailyGoalActivity.math) &&
            !ref.read(todayMathCheckInAccuracyMetProvider),
        checkInAccuracyPercent: ref
            .read(settingsRepositoryProvider)
            .mathCheckInAccuracyPercent,
        reviewLabel: '看本轮错题（${problems.length - correctCount}）',
        adventureFeedback: _adventureFeedback,
        adventureNode: widget.adventureNode,
        adventureSouvenirs: _adventureSouvenirs,
      ),
    );

    if (!mounted) return;

    if (action == 'review') {
      if (widget.adventureNode != null) {
        await context.push(
          '${AppRoutes.mathSessionDetail}?mistakesOnly=1',
          extra: session,
        );
        if (mounted) _returnToMap();
        return;
      }
      context.pushReplacement(
        '${AppRoutes.mathSessionDetail}?mistakesOnly=1',
        extra: session,
      );
    } else if (action == 'retry') {
      _retrySession();
    } else {
      if (widget.adventureNode != null) {
        _returnToMap();
        return;
      }
      // 'home' 或 dismiss → 返回上一页。
      // 深链直达 /math/practice 时栈内没有上一页，pop 会断言失败（用户卡在
      // 结算后的空白页），此时直接回首页。
      if (context.canPop()) {
        context.pop();
      } else {
        context.go(AppRoutes.home);
      }
    }
  }

  /// 重置答题状态并重新生成同类题目。
  void _retrySession() {
    if (widget.adventureNode != null) {
      try {
        _prepareAdventureRequest();
        _claimAdventure();
      } catch (_) {
        _returnToMap();
        return;
      }
      _adventureFeedback = null;
      _adventureSouvenirs = const {};
    }
    _answerController.clear();
    _problemRecords.clear();
    _consecutiveCorrect = 0;
    _bestConsecutive = 0;
    _isFinishing = false;
    _startTime = DateTime.now();
    _sessionId = DateTime.now().microsecondsSinceEpoch.toString();
    _completedAt = null;
    _petRewardIntentJson = null;
    setState(() {
      _judgement = null;
      _showSteps = false;
    });
    _generateProblems();
  }

  @override
  Widget build(BuildContext context) {
    final page = _buildPractice(context);
    if (widget.adventureNode == null) return page;
    return PopScope<Object?>(
      canPop: _exitApproved || !_ready || _draftDisabled,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) unawaited(_leaveAdventure());
      },
      child: page,
    );
  }

  Widget _buildPractice(BuildContext context) {
    final problems = ref.watch(mathProblemsProvider);
    final currentIndex = ref.watch(mathCurrentIndexProvider);
    final correctCount = ref.watch(mathCorrectCountProvider);
    final problem = ref.watch(currentProblemProvider);
    final theme = Theme.of(context);

    if (!_ready || problems.isEmpty || problem == null) {
      return AppScaffold(
        appBar: AppBar(
          title: Text(widget.adventureNode == null ? '口算练习' : '数学探险'),
          leading: widget.adventureNode == null
              ? null
              : BackButton(onPressed: _returnToMap),
        ),
        body: Center(
          child: _generationError == null
              ? const CircularProgressIndicator()
              : Padding(
                  padding: const EdgeInsets.all(SpacingTokens.lg),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(_generationError!, textAlign: TextAlign.center),
                      if (widget.adventureNode != null) ...[
                        const SizedBox(height: SpacingTokens.md),
                        FilledButton(
                          onPressed: _returnToMap,
                          child: const Text('回到探险地图'),
                        ),
                      ],
                    ],
                  ),
                ),
        ),
      );
    }

    final size = MediaQuery.sizeOf(context);
    final sideBySide =
        size.width >= ResponsiveLayout.mediumBreakpoint &&
        size.width > size.height;
    return AppScaffold(
      appBar: AppBar(
        leading: widget.adventureNode == null
            ? null
            : BackButton(onPressed: _leaveAdventure),
        title: Text('${currentIndex + 1} / ${problems.length}'),
        actions: [
          _buildAiExplainAction(context),
          Padding(
            padding: const EdgeInsets.only(right: SpacingTokens.md),
            child: Center(
              child: Text(
                '✓ $correctCount',
                style: theme.textTheme.titleMedium?.copyWith(
                  color: theme.semantic.success,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ),
        ],
      ),
      bottomNavigationBar: sideBySide ? null : _buildAnswerControls(context),
      body: Stack(
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.adventureNode case final node?)
                SafeArea(
                  top: false,
                  bottom: false,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: SpacingTokens.md,
                      vertical: SpacingTokens.xs,
                    ),
                    child: Text(
                      '${node.region.title} · ${node.skill.label}\n整组全对，解锁下一站',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              // 进度属于整轮练习，横跨题目和答题操作区。
              SafeArea(
                top: false,
                bottom: false,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: SpacingTokens.md,
                    vertical: SpacingTokens.sm,
                  ),
                  child: LinearProgressIndicator(
                    value: (currentIndex + 1) / problems.length,
                    backgroundColor: theme.colorScheme.primary.withValues(
                      alpha: 0.1,
                    ),
                    color: theme.colorScheme.primary,
                    borderRadius: BorderRadius.circular(
                      SpacingTokens.radiusSmall,
                    ),
                  ),
                ),
              ),
              Expanded(
                child: sideBySide && _judgement == null
                    ? SafeArea(
                        top: false,
                        bottom: false,
                        child: Row(
                          key: const ValueKey('math-practice-split-layout'),
                          children: [
                            Expanded(
                              child: SafeArea(
                                top: false,
                                left: false,
                                right: false,
                                child: _buildQuestionArea(context),
                              ),
                            ),
                            Expanded(
                              child: SafeArea(
                                top: false,
                                left: false,
                                right: false,
                                child: Align(
                                  alignment: Alignment.center,
                                  child: SingleChildScrollView(
                                    child: _buildAnswerControls(context),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      )
                    : _buildQuestionArea(
                        context,
                        showNextProblemButton: sideBySide,
                      ),
              ),
            ],
          ),
          ConfettiOverlay(controller: _confettiController),
        ],
      ),
    );
  }

  Widget _buildQuestionArea(
    BuildContext context, {
    bool showNextProblemButton = false,
  }) {
    final currentIndex = ref.watch(mathCurrentIndexProvider);
    final problem = ref.watch(currentProblemProvider)!;
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: SpacingTokens.md,
        vertical: SpacingTokens.sm,
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final filledAnswer = _judgement == null
              ? null
              : _judgement!.isCorrect
              ? problem.answerText
              : _userAnswerOfCurrent();
          final questionText = filledAnswer == null
              ? problem.problemText
              : problem.problemText.replaceFirst(
                  problem.mode.isComparison ? '○' : '?',
                  filledAnswer,
                );
          final questionContent = KeyedSubtree(
            key: ValueKey('q_$currentIndex'),
            child:
                (problem.mode == ProblemMode.vertical
                        ? VerticalCalcWidget(
                            problem: problem,
                            answerText: filledAnswer,
                            answerIsCorrect: _judgement?.isCorrect ?? false,
                          ) as Widget
                        : MathText(
                            questionText,
                            style: TypographyTokens.mathProblemStyle(
                              color: theme.colorScheme.onSurface,
                            ),
                            textAlign: TextAlign.center,
                          ))
                    .animatePage(context)
                    .fadeIn(duration: 350.ms)
                    .slideX(
                      begin: 0.12,
                      end: 0,
                      duration: 350.ms,
                      curve: Curves.easeOutCubic,
                    ),
          );
          final isInlineFeedback = showNextProblemButton && _judgement != null;
          final judgementFeedback = _judgement == null
              ? null
              : _buildJudgementFeedback(context)
                    .animatePage(context)
                    .fadeIn(duration: 300.ms)
                    .scale(
                      begin: const Offset(0.9, 0.9),
                      end: const Offset(1, 1),
                      duration: 300.ms,
                      curve: Curves.easeOutBack,
                    )
                    .then()
                    .shimmer(
                      delay: 200.ms,
                      duration: 600.ms,
                      color: _judgement!.isCorrect
                          ? theme.semantic.success.withValues(alpha: 0.3)
                          : Colors.transparent,
                    );
          final question = Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (isInlineFeedback)
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Flexible(child: questionContent),
                    const SizedBox(width: SpacingTokens.lg),
                    if (_judgement!.isCorrect)
                      judgementFeedback!
                    else
                      ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: constraints.maxWidth * 0.45,
                        ),
                        child: judgementFeedback!,
                      ),
                  ],
                )
              else
                questionContent,
              if (_judgement != null && !isInlineFeedback) ...[
                const SizedBox(height: SpacingTokens.xl),
                judgementFeedback!,
              ],
              if (_judgement != null) ...[
                const SizedBox(height: SpacingTokens.md),
                if (_judgement!.correctSteps.isNotEmpty ||
                    showNextProblemButton)
                  _buildStepsSection(
                    context,
                    showNextProblemButton: showNextProblemButton,
                  ),
              ],
            ],
          );
          return SingleChildScrollView(
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: constraints.maxHeight),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  question,
                  if (_judgement == null && !problem.mode.isComparison)
                    _buildAnswerInput(context),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildJudgementFeedback(BuildContext context) {
    final judgement = _judgement!;
    final problem = ref.read(currentProblemProvider)!;
    final theme = Theme.of(context);

    final feedbackRow = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(
          judgement.isCorrect
              ? Icons.check_circle_rounded
              : Icons.lightbulb_outline_rounded,
          color: judgement.isCorrect
              ? theme.semantic.success
              : theme.colorScheme.error,
          size: 24,
        ),
        const SizedBox(width: SpacingTokens.sm),
        Text(
          judgement.isCorrect ? '回答正确！' : '再想想',
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.bold,
            color: judgement.isCorrect
                ? theme.semantic.success
                : theme.colorScheme.error,
          ),
        ),
        if (!judgement.isCorrect) ...[
          const SizedBox(width: SpacingTokens.md),
          Text(
            '正确答案：${problem.answerText}',
            style: theme.textTheme.bodyMedium?.copyWith(
              fontWeight: FontWeight.w600,
              color: theme.colorScheme.onSurface,
            ),
          ),
        ],
      ],
    );

    if (judgement.isCorrect) return Center(child: feedbackRow);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        feedbackRow,
        if (judgement.diagnosis != null) ...[
          const SizedBox(height: SpacingTokens.xs),
          Text(
            judgement.diagnosis!.message,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildStepsSection(
    BuildContext context, {
    bool showNextProblemButton = false,
  }) {
    final judgement = _judgement!;
    final theme = Theme.of(context);
    final hasSteps = judgement.correctSteps.isNotEmpty;

    return Column(
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (hasSteps)
              TextButton.icon(
                onPressed: () => setState(() => _showSteps = !_showSteps),
                icon: Icon(_showSteps ? Icons.expand_less : Icons.expand_more),
                label: Text(_showSteps ? '收起解题步骤' : '查看解题步骤'),
              ),
            if (hasSteps && showNextProblemButton)
              const SizedBox(width: SpacingTokens.sm),
            if (showNextProblemButton) _buildNextProblemButton(),
          ],
        ),
        if (_showSteps)
          Center(
            child: ConstrainedBox(
              key: const ValueKey('math-practice-steps-content'),
              constraints: const BoxConstraints(
                maxWidth: ResponsiveLayout.mediumBreakpoint,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (var i = 0; i < judgement.correctSteps.length; i++) ...[
                    if (i > 0) const SizedBox(height: SpacingTokens.sm),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Container(
                          key: ValueKey('math-practice-step-marker-${i + 1}'),
                          width: 24,
                          height: 24,
                          decoration: BoxDecoration(
                            color: theme.colorScheme.primary,
                            shape: BoxShape.circle,
                          ),
                          alignment: Alignment.center,
                          child: Text(
                            '${i + 1}',
                            style: theme.textTheme.labelSmall?.copyWith(
                              // 实色主色底与 onPrimary 前景配对，跟随亮暗主题。
                              color: theme.colorScheme.onPrimary,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        const SizedBox(width: SpacingTokens.sm),
                        Flexible(
                          fit: FlexFit.loose,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                judgement.correctSteps[i].description,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: theme.colorScheme.onSurface,
                                ),
                              ),
                              if (judgement
                                      .correctSteps[i]
                                      .resultHint
                                      .isNotEmpty &&
                                  !(i == judgement.correctSteps.length - 1 &&
                                      judgement.correctSteps[i].resultHint ==
                                          ref
                                              .read(currentProblemProvider)!
                                              .answerText))
                                Text(
                                  judgement.correctSteps[i].resultHint,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: theme.colorScheme.primary,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: SpacingTokens.sm),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Container(
                        key: ValueKey(
                          'math-practice-step-marker-${judgement.correctSteps.length + 1}',
                        ),
                        width: 24,
                        height: 24,
                        decoration: BoxDecoration(
                          color: theme.colorScheme.primary,
                          shape: BoxShape.circle,
                        ),
                        alignment: Alignment.center,
                        child: Text(
                          '${judgement.correctSteps.length + 1}',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.onPrimary,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      const SizedBox(width: SpacingTokens.sm),
                      Text(
                        '最终结果：${ref.read(currentProblemProvider)!.answerText}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  /// AppBar 的 AI 解析入口：宽屏图标+文字，窄屏仅图标（参考口算页顶部导航）。
  /// 只做讲解展示，不参与判分/错题/统计；未判分时不显示。
  Widget _buildAiExplainAction(BuildContext context) {
    final problem = ref.read(currentProblemProvider);
    final judgement = _judgement;
    if (problem == null || judgement == null) return const SizedBox.shrink();
    final isWide = MediaQuery.sizeOf(context).width >= 420;
    void open() => showMathAiExplainSheet(
      context,
      problemText: problem.problemText,
      correctAnswer: problem.answerText,
      userAnswer: judgement.isCorrect ? null : _userAnswerOfCurrent(),
      diagnosisCategory: judgement.diagnosis?.category,
    );
    return isWide
        ? TextButton.icon(
            onPressed: open,
            icon: const Icon(Icons.auto_awesome_outlined, size: 18),
            label: const Text('AI 帮我讲'),
          )
        : IconButton(
            onPressed: open,
            // 与宽屏按钮同尺寸（18）：默认 24 的实心图标在仅图标态下偏大。
            icon: const Icon(Icons.auto_awesome_outlined, size: 18),
            tooltip: 'AI 帮我讲',
          );
  }

  /// 回查当前题的作答（只读，不改动记录链路）。
  ///
  /// 按**题目索引**定位，不用题干文本匹配：`_problemRecords` 与
  /// `mathProblemsProvider` 同序（每题作答时 `add` 一条），索引即权威关联。
  /// 文本匹配在题干重复时会命中错误的旧记录（如连出两道同形题，
  /// 第二次作答前显示的是第一次的答案）。
  String? _userAnswerOfCurrent() {
    final index = ref.read(mathCurrentIndexProvider);
    if (index < 0 || index >= _problemRecords.length) return null;
    return _problemRecords[index].userAnswer;
  }

  Widget _buildNextProblemButton() {
    final isLastProblem =
        ref.read(mathCurrentIndexProvider) + 1 >=
        ref.read(mathProblemsProvider).length;
    return FilledButton.icon(
      key: const ValueKey('math-next-problem-button'),
      onPressed: _submitting || _isFinishing ? null : _nextProblem,
      icon: const Icon(Icons.arrow_forward_rounded),
      iconAlignment: IconAlignment.end,
      label: Text(isLastProblem ? '查看成绩' : '下一题'),
    );
  }

  Widget _buildAnswerControls(BuildContext context) {
    if (_judgement != null) {
      // 已作答，显示"下一题"按钮
      return SafeArea(
        top: false,
        minimum: const EdgeInsets.symmetric(
          horizontal: SpacingTokens.md,
          vertical: SpacingTokens.sm,
        ),
        child:
            SizedBox(width: double.infinity, child: _buildNextProblemButton())
                .animatePage(context)
                .fadeIn(duration: 250.ms)
                .slideY(
                  begin: 0.2,
                  end: 0,
                  duration: 250.ms,
                  curve: Curves.easeOutCubic,
                ),
      );
    }

    // 比大小模式：显示 > < = 三个按钮
    final problem = ref.watch(currentProblemProvider);
    if (problem?.mode.isComparison ?? false) {
      return SafeArea(
        top: false,
        minimum: const EdgeInsets.symmetric(
          horizontal: SpacingTokens.md,
          vertical: SpacingTokens.sm,
        ),
        child: _buildCompareButtons(context),
      );
    }

    final process = problem != null && VerticalAttempt.supports(problem);
    return NumberKeypad(
      onNumberTap: (digit) {
        setState(() {
          if (process) {
            if (RegExp(r'^\d$').hasMatch(digit)) {
              _verticalAttempt = _verticalAttempt.withField(
                _verticalField,
                digit,
              );
              _queueDraftSave();
            }
            return;
          }
          if (NumberKeypad.canAppend(_answerController.text, digit)) {
            _answerController.text += digit;
          }
        });
      },
      onBackspace: () {
        setState(() {
          if (process) {
            _verticalAttempt = _verticalAttempt.withField(_verticalField, '');
            _queueDraftSave();
            return;
          }
          if (_answerController.text.isNotEmpty) {
            _answerController.text = _answerController.text.substring(
              0,
              _answerController.text.length - 1,
            );
          }
        });
      },
      onSubmit: _submitAnswer,
      submitEnabled:
          !_submitting &&
          (process
              ? _verticalAttempt.complete(problem)
              : _answerController.text.isNotEmpty),
      showDecimal: problem?.resultForm == ResultForm.decimal,
      showEllipsis: problem?.resultForm == ResultForm.withRemainder,
      showSlash: problem?.resultForm == ResultForm.fraction,
      showNegative: problem?.result.isNegative ?? false,
    );
  }

  /// 作答内容位于可滚动题目区，数字键盘独立位于底部或横屏右侧。
  Widget _buildAnswerInput(BuildContext context) {
    final problem = ref.watch(currentProblemProvider);
    // 余数模式：显示商…余格式提示
    final isRemainder = problem?.resultForm == ResultForm.withRemainder;

    // 数字键盘独立布局，此处仅展示当前输入。
    final theme = Theme.of(context);
    final process = problem != null && VerticalAttempt.supports(problem);

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (process)
          VerticalProcessInput(
            problem: problem,
            attempt: _verticalAttempt,
            selectedField: _verticalField,
            onSelect: (field) => setState(() => _verticalField = field),
          )
        else
          ColoredCard(
            color: theme.colorScheme.primary,
            width: double.infinity,
            padding: const EdgeInsets.symmetric(
              horizontal: SpacingTokens.md,
              vertical: SpacingTokens.lg,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  _answerController.text.isEmpty
                      ? (isRemainder ? '输入答案（格式：商…余）' : '输入答案')
                      : _answerController.text,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: TypographyTokens.fsTitle,
                    fontWeight: FontWeight.bold,
                    color: _answerController.text.isEmpty
                        ? theme.colorScheme.onSurfaceVariant
                        : theme.colorScheme.onSurface,
                  ),
                ),
                if (isRemainder && _answerController.text.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: SpacingTokens.xs),
                    child: Text(
                      '例如：3…2',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        if (problem?.mode == ProblemMode.vertical && !process)
          Padding(
            padding: const EdgeInsets.only(top: SpacingTokens.xs),
            child: Text('请使用数字键盘填写完整结果。', style: theme.textTheme.bodySmall),
          ),
      ],
    );
  }

  /// 比大小模式的三个按钮：> < =
  Widget _buildCompareButtons(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        for (final symbol in const ['<', '=', '>']) ...[
          if (symbol != '<') const SizedBox(width: SpacingTokens.md),
          Expanded(
            child: SizedBox(
              height: 64,
              child: OutlinedButton(
                onPressed: () => _submitCompareAnswer(symbol),
                style: OutlinedButton.styleFrom(
                  side: BorderSide(color: theme.colorScheme.primary, width: 2),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(
                      SpacingTokens.radiusMedium,
                    ),
                  ),
                ),
                child: Text(
                  symbol,
                  style: TextStyle(
                    fontSize: 32,
                    fontWeight: FontWeight.bold,
                    color: theme.colorScheme.primary,
                  ),
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}
