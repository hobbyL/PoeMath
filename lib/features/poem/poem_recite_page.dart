// lib/features/poem/poem_recite_page.dart
//
// 背诵练习页：逐句选字闯关 + 默写模式。
// 动画基于 flutter_animate，撒花复用 ConfettiOverlay。

import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/utils/logger.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/core/widgets/confetti_overlay.dart';
import 'package:poemath/core/widgets/celebration_dialog.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/data/models/achievement.dart';
import 'package:poemath/data/providers/achievement_providers.dart';
import 'package:poemath/domain/learning_reward_calculator.dart';
import 'package:poemath/domain/pet/pet_reward_policy.dart';
import 'package:poemath/domain/poem_practice_details.dart';
import 'package:poemath/domain/writing_stroke_data.dart';
import 'package:poemath/features/poem/poem_practice_history_page.dart';
import 'package:poemath/features/home/providers/home_providers.dart';
import 'package:poemath/features/poem/poem_practice_result.dart';
import 'package:poemath/features/poem/poem_practice_score.dart';
import 'package:poemath/features/poem/providers/poem_providers.dart';
import 'package:poemath/features/poem/widgets/poem_handwriting_pad.dart';
import 'package:poemath/features/poem/widgets/poem_practice_unavailable.dart';
import 'package:poemath/features/poem/widgets/poem_sentence_writing_sheet.dart';
import 'package:poemath/features/textbook/writing/stroke_data_provider.dart';
import 'package:poemath/features/poem/poem_practice_draft.dart';
import 'package:poemath/core/routing/app_routes.dart';

/// 背诵难度级别。
enum ReciteLevel {
  easy('简单', '每句填 1 字', 1),
  medium('中等', '每句填一半', 2),
  hard('困难', '每句全填', 3),
  dictation('默写', '键盘输入全文', 4);

  const ReciteLevel(this.label, this.desc, this.masteryLevel);
  final String label;
  final String desc;
  final int masteryLevel;
}

// ─────────────────────────────────────────────────────────────────
// 中文标点集合（不作为填空目标）
// ─────────────────────────────────────────────────────────────────
const _punctuation = {
  '，',
  '。',
  '！',
  '？',
  '、',
  '；',
  '：',
  '“',
  '”',
  '‘',
  '’',
  '（',
  '）',
  '《',
  '》',
  '【',
  '】',
  '…',
  '—',
  '　',
  ',',
  '.',
  '!',
  '?',
  ':',
  ';',
  '"',
  "'",
  '(',
  ')',
  ' ',
};

bool _isPunctuation(String ch) => _punctuation.contains(ch);

/// 当诗中唯一字不够 6 个候选时的兜底字池。
const _fallbackPool = [
  '山',
  '水',
  '风',
  '月',
  '花',
  '云',
  '雨',
  '春',
  '秋',
  '雪',
  '天',
  '地',
  '日',
  '夜',
  '人',
  '心',
  '梦',
  '鸟',
  '树',
  '石',
];

class PoemRecitePage extends ConsumerStatefulWidget {
  const PoemRecitePage({super.key, required this.poemId});

  final String poemId;

  @override
  ConsumerState<PoemRecitePage> createState() => _PoemRecitePageState();
}

class _PoemRecitePageState extends ConsumerState<PoemRecitePage> {
  late final _learningWrites = ref.read(
    poemPracticeDraftRepositoryFactoryProvider,
  )();
  final _random = Random();
  final _celebrationCtrl = CelebrationController();
  final _dictController = TextEditingController();

  /// 手写默写目标字 → 笔顺数据（postFrame 异步准备，未就绪时降级自由书写）。
  final Map<String, CharacterStrokeData?> _strokeCache = {};
  bool _strokeLoadingFailed = false;

  // ── 诗句数据 ──
  List<String> _lines = [];
  List<String> _pinyinLines = [];
  List<String> _allCharsPool = []; // 全诗去重非标点字符

  // ── 关卡状态 ──
  ReciteLevel _level = ReciteLevel.easy;
  int _currentLineIndex = 0;
  List<int> _blankPositions = [];
  int _currentBlankIdx = 0;
  Map<int, String> _filledChars = {};
  List<String> _candidates = [];
  bool _showHint = false;
  bool _hintUsedThisLine = false;
  int _wrongAttemptsThisLine = 0;

  // ── 动画触发 ──
  bool _shakeActive = false; // 选错抖动
  bool _correctFlash = false; // 选对闪光
  int _lineAnimKey = 0; // 换句时 +1 触发入场动画

  // ── 统计 ──
  int _totalStars = 0;
  int _linesCompleted = 0;
  bool _isComplete = false;
  late String _activityId;
  DateTime? _completedAt;
  String? _petRewardIntentJson;
  bool _progressRecorded = false;
  double? _dictationAccuracy;
  final List<PoemLineResult> _snapshots = [];
  final List<String> _wrongAnswers = [];
  String? _detailsJson;
  String? _settlementError;

  /// R1 结算防重入：`_onAllLinesComplete` 只结算一次；
  /// `_restart`/`_changeLevel` 换新 activityId 后重置。
  bool _settlementStarted = false;

  // ── 默写模式 ──
  bool _showDictDiff = false;
  bool _allowResultPop = false;

  /// 默写输入方式：手写（默认）⇄ 键盘。
  bool _dictHandwrite = true;

  /// 手写默写：当前句字符队列（含标点，标点自动落位）。
  List<String> _dictTargetChars = [];

  /// 手写默写：当前句已确认的笔迹（格位行展示 + 结算组装全文）。
  final List<PoemHandwrittenChar> _dictConfirmed = [];

  /// 手写默写：全诗各句笔迹（句下标 → 该句确认笔迹），结算时按序拼接。
  final Map<int, List<PoemHandwrittenChar>> _dictLineResults = {};

  /// 当前句手写板目标字。
  String get _dictCurrentChar => _dictCharIdx < _dictTargetChars.length
      ? _dictTargetChars[_dictCharIdx]
      : '';
  int get _dictCharIdx => _dictConfirmed.length;

  /// 默写输入是否非空 —— 驱动「提交默写」按钮的启用状态。
  /// 由 `_dictController` 的监听器维护，覆盖键入与 `clear()` 两条路径。
  bool _canSubmitDictation = false;
  PoemPracticeDraft? _draft;
  bool _draftOpening = true;
  int? _settledDuration;
  PoemHandwrittenChar? _pendingInk;

  void _update(VoidCallback action) {
    setState(action);
    _draft?.changed();
  }

  Map<String, dynamic> _captureDraft() => {
    'activityId': _activityId,
    'level': _level.name,
    'line': _currentLineIndex,
    'blanks': _blankPositions,
    'blank': _currentBlankIdx,
    'filled': {
      for (final entry in _filledChars.entries) '${entry.key}': entry.value,
    },
    'candidates': _candidates,
    'showHint': _showHint,
    'hintUsed': _hintUsedThisLine,
    'wrongAttempts': _wrongAttemptsThisLine,
    'wrongAnswers': _wrongAnswers,
    'stars': _totalStars,
    'completedLines': _linesCompleted,
    'input': _dictController.text,
    'handwrite': _dictHandwrite,
    'dictTargets': _dictTargetChars,
    'dictConfirmed': _dictConfirmed.map((c) => c.toJson()).toList(),
    'dictLines': {
      for (final entry in _dictLineResults.entries)
        '${entry.key}': entry.value.map((c) => c.toJson()).toList(),
    },
    'pendingInk': _pendingInk?.toJson(),
    'accuracy': _dictationAccuracy,
    'showDiff': _showDictDiff,
    'snapshots': _snapshots.map((s) => s.toJson()).toList(),
    'completedAt': _completedAt?.toIso8601String(),
    'petRewardIntentJson': _petRewardIntentJson,
    'duration': _settledDuration,
    'details': _detailsJson,
  };

  void _restoreDraft(Map<String, dynamic> data) {
    final level = ReciteLevel.values.byName(data['level'] as String);
    final line = data['line'] as int;
    final blanks = (data['blanks'] as List).cast<int>();
    final blank = data['blank'] as int;
    final filled = (data['filled'] as Map<String, dynamic>).map(
      (key, value) => MapEntry(int.parse(key), value as String),
    );
    final candidates = (data['candidates'] as List).cast<String>();
    final wrong = (data['wrongAnswers'] as List).cast<String>();
    final snapshots = (data['snapshots'] as List)
        .map((s) => PoemLineResult.fromJson(s as Map<String, dynamic>))
        .toList();
    final targets = (data['dictTargets'] as List).cast<String>();
    final confirmed = (data['dictConfirmed'] as List)
        .map((s) => PoemHandwrittenChar.fromJson(s as Map<String, dynamic>))
        .toList();
    final dictLines = (data['dictLines'] as Map<String, dynamic>).map(
      (key, value) => MapEntry(
        int.parse(key),
        (value as List)
            .map((s) => PoemHandwrittenChar.fromJson(s as Map<String, dynamic>))
            .toList(),
      ),
    );
    final pending = data['pendingInk'] == null
        ? null
        : PoemHandwrittenChar.fromJson(
            data['pendingInk'] as Map<String, dynamic>,
          );
    final completedAt = data['completedAt'] == null
        ? null
        : DateTime.parse(data['completedAt'] as String);
    final duration = data['duration'] as int?;
    final details = data['details'] as String?;
    final id = data['activityId'] as String;
    final showHint = data['showHint'] as bool;
    final hintUsed = data['hintUsed'] as bool;
    final attempts = data['wrongAttempts'] as int;
    final stars = data['stars'] as int;
    final count = data['completedLines'] as int;
    final input = data['input'] as String;
    final handwrite = data['handwrite'] as bool;
    final accuracy = (data['accuracy'] as num?)?.toDouble();
    final showDiff = data['showDiff'] as bool;
    if (line < 0 ||
        line >= _lines.length ||
        blank < 0 ||
        (blanks.isEmpty ? blank != 0 : blank >= blanks.length) ||
        blanks.any((i) => i < 0 || i >= _lines[line].characters.length) ||
        filled.keys.any((i) => !blanks.contains(i)) ||
        count < 0 ||
        count > _lines.length ||
        confirmed.length > targets.length ||
        dictLines.length > _lines.length ||
        snapshots.any((s) => s.lineIndex >= _lines.length) ||
        attempts < 0 ||
        stars < 0 ||
        (accuracy != null && (accuracy < 0 || accuracy > 1))) {
      throw const FormatException('背诵草稿进度不完整');
    }
    _level = level;
    _currentLineIndex = line;
    _blankPositions = blanks;
    _currentBlankIdx = blank;
    _filledChars = filled;
    _candidates = candidates;
    _wrongAnswers
      ..clear()
      ..addAll(wrong);
    _snapshots
      ..clear()
      ..addAll(snapshots);
    _dictTargetChars = targets;
    _dictConfirmed
      ..clear()
      ..addAll(confirmed);
    _dictLineResults
      ..clear()
      ..addAll(dictLines);
    _pendingInk = pending;
    _completedAt = completedAt;
    _petRewardIntentJson =
        data['petRewardIntentJson'] as String? ??
        (completedAt == null ? null : '');
    _settledDuration = duration;
    _detailsJson = details;
    _activityId = id;
    _showHint = showHint;
    _hintUsedThisLine = hintUsed;
    _wrongAttemptsThisLine = attempts;
    _totalStars = stars;
    _linesCompleted = count;
    _dictHandwrite = handwrite;
    _dictationAccuracy = accuracy;
    _showDictDiff = showDiff;
    _dictController.text = input;
  }

  Future<void> _openPractice() async {
    if (!mounted) return;
    _initPoem();
    final poem = ref.read(poemByIdProvider(widget.poemId));
    if (poem == null || _lines.isEmpty) return;
    final draft = _draft = PoemPracticeDraft(
      identity: PoemDraftIdentity(
        kind: 'poemRecite',
        poem: poem,
        variant: 'levels',
        label: '背诵练习',
        route: AppRoutes.poemReciteOf(Uri.encodeComponent(widget.poemId)),
      ),
      capture: _captureDraft,
      repository: _learningWrites,
    );
    final opened = await draft.open(context, _restoreDraft);
    if (!mounted) return;
    if (!opened) {
      Navigator.of(context).pop();
      return;
    }
    _update(() => _draftOpening = false);
    if (!draft.restored) return;
    if (_completedAt != null) {
      unawaited(_onAllLinesComplete());
      return;
    }
    if (_level == ReciteLevel.dictation) {
      if (_dictHandwrite) {
        await _prepareHandwriteDictation(reset: false);
        if (!mounted) return;
        if (_dictTargetChars.isEmpty ||
            _dictConfirmed.length == _dictTargetChars.length) {
          _setupHandwriteLine(_dictLineResults.length);
        }
      }
    } else if (_snapshots.any((s) => s.lineIndex == _currentLineIndex)) {
      _setupLine(_currentLineIndex + 1);
    } else if (_blankPositions.isNotEmpty &&
        _filledChars.containsKey(_blankPositions[_currentBlankIdx])) {
      if (_currentBlankIdx + 1 == _blankPositions.length) {
        _onLineComplete();
      } else {
        _update(() {
          _currentBlankIdx++;
          _showHint = false;
          _candidates = _generateCandidates(
            _lines[_currentLineIndex].characters.elementAt(
              _blankPositions[_currentBlankIdx],
            ),
          );
        });
      }
    }
  }

  @override
  void initState() {
    super.initState();
    _activityId = _newActivityId();
    _dictController.addListener(_onDictInputChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) => _openPractice());
  }

  @override
  void dispose() {
    _draft?.dispose();
    _celebrationCtrl.dispose();
    _dictController.removeListener(_onDictInputChanged);
    _dictController.dispose();
    super.dispose();
  }

  void _onDictInputChanged() {
    _draft?.changed();
    final canSubmit = _dictController.text.trim().isNotEmpty;
    if (canSubmit != _canSubmitDictation) {
      _update(() => _canSubmitDictation = canSubmit);
    }
  }

  // ─────────────────────────────────────────────────────────────
  // 默写模式：手写逐句
  // ─────────────────────────────────────────────────────────────

  /// 进入手写默写时预取笔顺资产到本地缓存（整诗目标字，缓存命中复用）。
  Future<void> _prepareHandwriteDictation({bool reset = true}) async {
    final activityId = _activityId;
    final chars = _lines.join().characters.toList();
    WritingStrokeAsset? asset;
    try {
      asset = await ref.read(writingStrokeDataProvider.future);
    } on Object {
      // 资产加载失败：全部降级为自由书写（不崩溃，AC6 口径）。
      _strokeLoadingFailed = true;
    }
    if (!mounted || activityId != _activityId) return;
    for (final ch in chars) {
      if (_isPunctuation(ch) || _strokeCache.containsKey(ch)) continue;
      _strokeCache[ch] = asset?[ch];
    }
    if (!reset) {
      _update(() {});
      return;
    }
    _update(() {
      _dictConfirmed.clear();
      _dictLineResults.clear();
    });
    _setupHandwriteLine(0);
  }

  /// 手写默写换句：装载当前句字符队列（标点由格位行自动落位）。
  void _setupHandwriteLine(int index) {
    if (index >= _lines.length) {
      // 整诗写完：组装全文走既有逐字比对结算。
      unawaited(_submitHandwriteDictation());
      return;
    }
    _update(() {
      _pendingInk = null;
      _dictTargetChars = _lines[index].characters.toList();
      _dictConfirmed.clear();
    });
  }

  /// 手写板确认一个字：入当前句笔迹；写满整句保存后换下一句。
  void _onHandwriteCharConfirmed(PoemHandwrittenChar result) {
    if (_completedAt != null || _settlementStarted) return;
    _pendingInk = null;
    final lineIdx = _currentHandwriteLine;
    _update(() => _dictConfirmed.add(result));
    if (_dictConfirmed.length >= _dictTargetChars.length) {
      _dictLineResults[lineIdx] = List.of(_dictConfirmed);
      // 下一帧换句（让「写满」的最后一格先渲染）。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _completedAt != null || _settlementStarted) return;
        _setupHandwriteLine(lineIdx + 1);
      });
    }
  }

  /// 手写默写当前进行的句下标（已保存句数 + 当前句）。
  int get _currentHandwriteLine => _dictLineResults.length;

  // ─────────────────────────────────────────────────────────────
  // 初始化
  // ─────────────────────────────────────────────────────────────

  void _initPoem() {
    if (!mounted) return;
    final poem = ref.read(poemByIdProvider(widget.poemId));
    if (poem == null) return;

    final lines = poemPracticeLines(poem.content);
    if (lines.isEmpty) return;
    final pinyinLines = poem.pinyin.isNotEmpty
        ? poem.pinyin.split('\n')
        : List.filled(lines.length, '');

    // 收集全诗非标点字符（用于生成干扰项）
    final pool = <String>{};
    for (final line in lines) {
      for (final ch in line.characters) {
        if (!_isPunctuation(ch)) pool.add(ch);
      }
    }

    _update(() {
      _lines = lines;
      _pinyinLines = pinyinLines;
      _allCharsPool = pool.toList();
      _setupLine(0);
    });
  }

  void _setupLine(int index) {
    if (index >= _lines.length) {
      _onAllLinesComplete();
      return;
    }

    final chars = _lines[index].characters.toList();
    final blanks = _generateBlanks(chars);

    _update(() {
      _currentLineIndex = index;
      _blankPositions = blanks;
      _currentBlankIdx = 0;
      _filledChars = {};
      _showHint = false;
      _hintUsedThisLine = false;
      _wrongAttemptsThisLine = 0;
      _wrongAnswers.clear();
      _shakeActive = false;
      _correctFlash = false;
      _lineAnimKey++;

      if (blanks.isNotEmpty) {
        _candidates = _generateCandidates(chars[blanks[0]]);
      }
    });
  }

  // ─────────────────────────────────────────────────────────────
  // 填空生成
  // ─────────────────────────────────────────────────────────────

  List<int> _generateBlanks(List<String> chars) {
    final nonPunct = <int>[];
    for (var i = 0; i < chars.length; i++) {
      if (!_isPunctuation(chars[i])) nonPunct.add(i);
    }
    if (nonPunct.isEmpty) return [];

    switch (_level) {
      case ReciteLevel.easy:
        nonPunct.shuffle(_random);
        return [nonPunct.first];
      case ReciteLevel.medium:
        nonPunct.shuffle(_random);
        final count = (nonPunct.length / 2).ceil();
        return nonPunct.take(count).toList()..sort();
      case ReciteLevel.hard:
        return nonPunct;
      case ReciteLevel.dictation:
        return [];
    }
  }

  List<String> _generateCandidates(String correct) {
    final candidates = <String>{correct};
    final pool = List.of(_allCharsPool)..shuffle(_random);

    for (final ch in pool) {
      if (candidates.length >= 6) break;
      if (ch != correct) candidates.add(ch);
    }

    // 兜底
    final fallback = List.of(_fallbackPool)..shuffle(_random);
    for (final ch in fallback) {
      if (candidates.length >= 6) break;
      if (!candidates.contains(ch)) candidates.add(ch);
    }

    final result = candidates.toList()..shuffle(_random);
    return result;
  }

  // ─────────────────────────────────────────────────────────────
  // 交互事件
  // ─────────────────────────────────────────────────────────────

  void _onCandidateTap(String char) {
    if (_completedAt != null) return;
    if (_blankPositions.isEmpty || _currentBlankIdx >= _blankPositions.length) {
      return;
    }

    final blankPos = _blankPositions[_currentBlankIdx];
    // R4 冷却期守卫：正确作答后 350ms 延迟推进期间，当前空已填对，
    // 重复点击（含错字）直接忽略——不重复填字、不误计错误。
    if (_filledChars.containsKey(blankPos)) return;
    final correctChar = _lines[_currentLineIndex].characters.toList()[blankPos];

    if (char == correctChar) {
      HapticFeedback.lightImpact();
      _update(() {
        _filledChars[blankPos] = char;
        _correctFlash = true;
      });

      // 短暂延迟后检查是否还有下一个空
      final activityId = _activityId;
      Future.delayed(350.ms, () {
        if (!mounted || activityId != _activityId) return;
        _update(() => _correctFlash = false);

        if (_currentBlankIdx + 1 < _blankPositions.length) {
          // 下一个空
          _update(() {
            _currentBlankIdx++;
            _showHint = false;
            final nextBlankPos = _blankPositions[_currentBlankIdx];
            final nextCorrect = _lines[_currentLineIndex].characters
                .toList()[nextBlankPos];
            _candidates = _generateCandidates(nextCorrect);
          });
        } else {
          // 本句全部填完
          _onLineComplete();
        }
      });
    } else {
      // 选错
      HapticFeedback.mediumImpact();
      _update(() {
        _wrongAttemptsThisLine++;
        _wrongAnswers.add(char);
        _shakeActive = true;
      });
      Future.delayed(400.ms, () {
        if (mounted) _update(() => _shakeActive = false);
      });
    }
  }

  void _onLineComplete() {
    // 计算本句星级
    int stars;
    if (_wrongAttemptsThisLine == 0 && !_hintUsedThisLine) {
      stars = 3;
    } else if (_wrongAttemptsThisLine <= 1 && !_hintUsedThisLine) {
      stars = 2;
    } else {
      stars = 1;
    }

    _snapshots.add(
      PoemLineResult(
        lineIndex: _currentLineIndex,
        lineText: _lines[_currentLineIndex],
        expected: _blankPositions
            .map((i) => _lines[_currentLineIndex].characters.elementAt(i))
            .join(),
        answer: _blankPositions.map((i) => _filledChars[i] ?? '').join(),
        passed: _wrongAttemptsThisLine == 0 && !_hintUsedThisLine,
        wholeLine: _level == ReciteLevel.hard,
        hintUsed: _hintUsedThisLine,
        wrongAttempts: _wrongAttemptsThisLine,
        wrongAnswers: List.of(_wrongAnswers),
      ),
    );
    _update(() {
      _totalStars += stars;
      _linesCompleted++;
    });

    // 短暂高亮后进入下一句
    final activityId = _activityId;
    Future.delayed(800.ms, () {
      if (!mounted || activityId != _activityId) return;
      _setupLine(_currentLineIndex + 1);
    });
  }

  void _toggleHint() {
    _update(() {
      _showHint = !_showHint;
      if (_showHint) _hintUsedThisLine = true;
    });
  }

  Future<void> _onAllLinesComplete() async {
    // R1：逐句完成与默写提交共用本入口，防重入须统一在此生效
    // （连点提交时第二次调用直接返回，repo 层不双记、不触发
    // LearningActivityRepository 的同 ID 异 payload StateError）。
    if (_settlementStarted) return;
    _settlementStarted = true;
    _settlementError = null;

    final completedAt = _completedAt ??= DateTime.now();
    _draft?.clock.finish();
    final duration = _settledDuration ??= _draft!.clock.elapsedSeconds;
    final maxQualityPoints = _maxQualityPoints;
    final qualityPoints = _totalStars.clamp(0, maxQualityPoints);
    final rewardStars = _calculateRewardStars();
    final activityId = _activityId;
    final poemId = widget.poemId;
    final masteryLevel = _level.masteryLevel;
    final detailsJson = _detailsJson ??= PoemPracticeDetails(
      mode: _level == ReciteLevel.dictation ? 'reciteDictation' : 'recite',
      score: _dictationAccuracy,
      rawAnswer: _level == ReciteLevel.dictation ? _dictController.text : null,
      lines: List.of(_snapshots),
    ).encode();

    // R2「先捕获后结算」：首个 await 前同步捕获全部 repo 依赖，
    // 之后 await 链只触 repo —— 结算途中退出页面，数据结算仍完整执行。
    final progressRepo = ref.read(poemProgressRepoProvider);
    final statsRepo = ref.read(userStatsRepoProvider);
    final activityRepo = ref.read(learningActivityRepositoryProvider);
    final checkInRepo = ref.read(checkInRepoProvider);
    _petRewardIntentJson ??= activityRepo.capturePetReward(
      id: activityId,
      activityType: LearningActivityType.poemRecitation,
      completedAt: completedAt,
      petRewardEvidence: PetRewardEvidence(
        activityCompletedAndSaved: true,
        hasRealParticipation: _snapshots.any(
          (snapshot) => snapshot.answer.trim().isNotEmpty,
        ),
      ),
    );

    try {
      await _draft!.saveOrThrow();
      await _learningWrites.guard(() async {
        if (!_progressRecorded) {
          if (_level != ReciteLevel.dictation ||
              (_dictationAccuracy ?? 0) >= 0.8) {
            _draft!.assertCurrent();
            await progressRepo.recordRecitation(
              poemId,
              level: masteryLevel,
              activityId: activityId,
              completedAt: completedAt,
            );
          } else {
            _draft!.assertCurrent();
            await progressRepo.recordStudy(
              poemId,
              activityId: activityId,
              completedAt: completedAt,
            );
          }
          _progressRecorded = true;
        }
        _draft!.assertCurrent();
        await statsRepo.updatePoemStats(learned: progressRepo.learnedCount);
        _draft!.assertCurrent();
        await activityRepo.record(
          id: activityId,
          activityType: LearningActivityType.poemRecitation,
          totalItems: maxQualityPoints,
          successfulItems: qualityPoints,
          poemId: poemId,
          starsEarned: rewardStars,
          durationSeconds: duration,
          completedAt: completedAt,
          detailsJson: detailsJson,
          petRewardIntentJson: _petRewardIntentJson,
        );

        // 记录星星到全局统计
        if (rewardStars > 0) {
          _draft!.assertCurrent();
          await statsRepo.addStars(rewardStars, activityId: activityId);
        }

        _draft!.assertCurrent();

        await checkInRepo.updateForDate(
          completedAt,
          activityId: activityId,
          addPoems: 1,
          addStars: rewardStars,
          addDuration: duration,
        );
      });
      await _draft!.complete(activityId);
    } on Object catch (error, stackTrace) {
      // Hive IO 失败抛的是 `HiveError extends Error`，`on Exception` 捕不到。
      AppLogger.e(
        '背诵完成结算失败',
        tag: 'PoemRecite',
        error: error,
        stackTrace: stackTrace,
      );
      // 复位防重入标记：本次未结算成功，不应阻止后续重试
      //（否则用户再次提交会被 `_settlementStarted` 静默拦住）。
      _settlementStarted = false;
      _settlementError = '学习记录保存失败，请重试';
      if (mounted) _update(() {});
      return;
    }

    // —— 数据结算完毕；以下 UI 部分要求页面仍挂载 ——
    if (!mounted) return;

    ref.invalidate(poemProgressProvider(poemId));
    ref.invalidate(learnedCountProvider);
    ref.invalidate(userStatsProvider);
    ref.invalidate(todayPoemCountProvider);
    ref.invalidate(todayCheckInProvider);
    // R5：学习状态筛选下 filteredPoemsProvider 读了进度，
    // 完成后失效，返回列表时状态及时刷新。
    ref.invalidate(filteredPoemsProvider);

    // 成就自动检查（内部 await 后同样必须守卫 mounted 再触 ref）
    final newlyUnlocked = await _checkAchievementsSafely();
    if (!mounted) return;
    ref.invalidate(unlockedAchievementsCountProvider);

    // 成就解锁庆祝（撒花 + 弹窗，在背诵完成撒花之前展示）
    if (newlyUnlocked.isNotEmpty) {
      _celebrationCtrl.play();
      final names = newlyUnlocked.map((a) => a.title).join('、');
      // await 到弹窗关闭为止（showCelebration 的 Future 在关闭时完成），
      // 不再用硬编码延时猜时长。
      await showCelebration(
        context,
        type: CelebrationType.achievement,
        subtitle: names,
      );
      if (!mounted) return;
    }

    unawaited(ref.read(soundServiceProvider).playCompletion());
    _celebrationCtrl.play();
    _update(() => _isComplete = true);
  }

  Future<List<Achievement>> _checkAchievementsSafely() async {
    try {
      return await ref
          .read(achievementServiceProvider)
          .check(mutation: _learningWrites);
    } on Object catch (error, stack) {
      AppLogger.e('成就检查失败', tag: 'PoemRecite', error: error, stackTrace: stack);
      return const [];
    }
  }

  int get _maxQualityPoints =>
      _level == ReciteLevel.dictation ? 3 : _lines.length * 3;

  int _calculateRewardStars() {
    return LearningRewardCalculator.calculateStars(
      activityType: LearningActivityType.poemRecitation,
      totalItems: _maxQualityPoints,
      successfulItems: _totalStars.clamp(0, _maxQualityPoints),
    );
  }

  String _newActivityId() {
    return 'poem_recitation:${widget.poemId}:'
        '${DateTime.now().microsecondsSinceEpoch}';
  }

  void _restart() {
    _update(() {
      _totalStars = 0;
      _linesCompleted = 0;
      _isComplete = false;
      _showDictDiff = false;
      _dictController.clear();
      _settledDuration = null;
      _draft?.restart();
      _activityId = _newActivityId();
      _completedAt = null;
      _petRewardIntentJson = null;
      _progressRecorded = false;
      _dictationAccuracy = null;
      _snapshots.clear();
      _detailsJson = null;
      _settlementError = null;
      _settlementStarted = false; // 新一轮换新 activityId，允许再次结算
      _resetHandwriteDictation();
      _setupLine(0);
    });
    if (_level == ReciteLevel.dictation && _dictHandwrite) {
      unawaited(_prepareHandwriteDictation());
    }
  }

  void _changeLevel(ReciteLevel level) {
    if (level == _level || _settlementStarted || _completedAt != null) return;
    _update(() {
      _level = level;
      _totalStars = 0;
      _linesCompleted = 0;
      _isComplete = false;
      _showDictDiff = false;
      _dictController.clear();
      _settledDuration = null;
      _draft?.restart();
      _activityId = _newActivityId();
      _completedAt = null;
      _petRewardIntentJson = null;
      _progressRecorded = false;
      _dictationAccuracy = null;
      _snapshots.clear();
      _detailsJson = null;
      _settlementError = null;
      _settlementStarted = false; // 新一轮换新 activityId，允许再次结算
      _resetHandwriteDictation();
      _setupLine(0);
    });
    // 进默写模式：准备手写逐字队列（异步，不阻塞首帧）。
    if (level == ReciteLevel.dictation && _dictHandwrite) {
      unawaited(_prepareHandwriteDictation());
    }
  }

  /// 重置手写默写进度（换级/重开共用）。
  void _resetHandwriteDictation() {
    _pendingInk = null;
    _dictTargetChars = [];
    _dictConfirmed.clear();
    _dictLineResults.clear();
  }

  // ─────────────────────────────────────────────────────────────
  // 默写模式：逐字比对
  // ─────────────────────────────────────────────────────────────

  Future<void> _submitDictation() async {
    _update(() => _showDictDiff = true);

    // 简单计分：正确字数 / 总字数
    final original = _lines.join('\n');
    final input = _dictController.text;
    final origChars = original.characters
        .where((ch) => !_isPunctuation(ch) && ch.trim().isNotEmpty)
        .toList();
    final inputChars = input.characters
        .where((ch) => !_isPunctuation(ch) && ch.trim().isNotEmpty)
        .toList();
    if (_snapshots.isEmpty) {
      var offset = 0;
      for (var i = 0; i < _lines.length; i++) {
        final expected = normalizePoemAnswer(_lines[i]);
        final end = (offset + expected.characters.length).clamp(
          0,
          inputChars.length,
        );
        final answer = offset >= inputChars.length
            ? ''
            : inputChars.sublist(offset, end).join();
        _snapshots.add(
          PoemLineResult(
            lineIndex: i,
            lineText: _lines[i],
            expected: expected,
            answer: answer,
            passed: answer == expected,
          ),
        );
        offset += expected.characters.length;
      }
    }
    int correct = 0;
    for (var i = 0; i < origChars.length && i < inputChars.length; i++) {
      if (origChars[i] == inputChars[i]) correct++;
    }
    final accuracy = _dictationAccuracy ??= origChars.isEmpty
        ? 0.0
        : correct / origChars.length;

    // 计算星级
    if (accuracy >= 0.95) {
      _totalStars = 3;
    } else if (accuracy >= 0.8) {
      _totalStars = 2;
    } else {
      _totalStars = 0;
    }

    await _onAllLinesComplete();
  }

  void _exitWithResult() {
    if (_allowResultPop) return;
    // R3：同步 pop（调用点均为按钮 onPressed / PopScope.onPopInvoked 的
    // 非 build 期安全时机），即刻拆除路由，消除 postFrameCallback 帧间隙内
    // canPop 已翻 true 导致第二击 pop(null) 丢失结果的竞态。
    _allowResultPop = true;
    if (_level == ReciteLevel.dictation) {
      final score = _dictationAccuracy ?? 0;
      ref.read(lastPracticeScoreProvider.notifier).state = score;
      Navigator.of(context).pop(
        score >= 0.8
            ? PoemPracticeResult.quizPassed
            : PoemPracticeResult.quizFailed,
      );
    } else {
      Navigator.of(context).pop(PoemPracticeResult.recitationCompleted);
    }
  }

  // ─────────────────────────────────────────────────────────────
  // Build
  // ─────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final poem = ref.watch(poemByIdProvider(widget.poemId));
    final theme = Theme.of(context);

    if (poem == null || poemPracticeLines(poem.content).isEmpty) {
      return PoemPracticeUnavailable(title: '背诵练习', missing: poem == null);
    }
    if (_draftOpening || _lines.isEmpty) {
      return AppScaffold(
        backgroundScene: PineInkScene.branch,
        appBar: AppBar(title: const Text('背诵练习')),
        body: const Center(child: CircularProgressIndicator()),
      );
    }

    return PopScope<PoemPracticeResult>(
      canPop: _allowResultPop,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        if (_isComplete) {
          _exitWithResult();
        } else {
          unawaited(_draft?.exit(context));
        }
      },
      child: AppScaffold(
        backgroundScene: PineInkScene.branch,
        appBar: AppBar(
          title: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: [
              Flexible(
                child: Text(
                  poem.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: SpacingTokens.sm),
              Text(
                '〔${poem.dynasty}〕${poem.author}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
          // 分段按钮放导航栏正下方（AppBar.bottom），练习中始终可见可切。
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(56),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(
                SpacingTokens.md,
                0,
                SpacingTokens.md,
                SpacingTokens.sm,
              ),
              child: _buildLevelSelector(context),
            ),
          ),
        ),
        body: PoemDraftSaveStatus(
          draft: _draft,
          child: Stack(
            children: [
              SafeArea(
                child: _isComplete
                    ? _buildResultCard(context)
                    : _level == ReciteLevel.dictation
                    ? _buildDictation(context)
                    : _buildCharSelect(context),
              ),
              ConfettiOverlay(controller: _celebrationCtrl),
              if (_settlementError != null)
                Align(
                  alignment: Alignment.bottomCenter,
                  child: ColoredCard(
                    color: Theme.of(context).colorScheme.error,
                    child: Row(
                      children: [
                        Expanded(child: Text(_settlementError!)),
                        TextButton(
                          onPressed: _settlementStarted
                              ? null
                              : _onAllLinesComplete,
                          child: const Text('重试保存'),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  // ─────────────────────────────────────────────────────────────
  // 选字模式主体
  // ─────────────────────────────────────────────────────────────

  Widget _buildCharSelect(BuildContext context) {
    final theme = Theme.of(context);
    final lineChars = _lines[_currentLineIndex].characters.toList();
    final allFilled =
        _blankPositions.isNotEmpty &&
        _filledChars.length == _blankPositions.length;

    return Padding(
      padding: const EdgeInsets.all(SpacingTokens.md),
      child: Column(
        children: [
          // ── 进度条 ──
          _buildProgressBar(context),
          const SizedBox(height: SpacingTokens.lg),

          // ── 上一句（灰色回顾） ──
          if (_currentLineIndex > 0)
            AutoFitLine(
              child: Text(
                _lines[_currentLineIndex - 1],
                maxLines: 1,
                style: theme.textTheme.bodyLarge?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                  letterSpacing: 2,
                  fontFamilyFallback: TypographyTokens.serifFallback,
                ),
                textAlign: TextAlign.center,
              ),
            ).animatePage(context).fadeIn(duration: 300.ms),

          const Spacer(),

          // ── 当前句（含拼音提示） ──
          _buildCurrentLine(context, lineChars, allFilled),

          const Spacer(),

          // ── 候选字区 ──
          if (!allFilled) ...[
            _buildCandidateGrid(context),
            const SizedBox(height: SpacingTokens.md),

            // ── 提示按钮 ──
            TextButton.icon(
              onPressed: _toggleHint,
              icon: Icon(
                _showHint ? Icons.lightbulb : Icons.lightbulb_outline,
                size: 18,
              ),
              label: Text(_showHint ? '已显示提示' : '显示拼音提示'),
            ),
          ],

          if (allFilled)
            Text(
                  '✓ 正确！',
                  style: theme.textTheme.titleMedium?.copyWith(
                    color: theme.colorScheme.primary,
                    fontWeight: FontWeight.bold,
                  ),
                )
                .animate()
                .fadeIn(duration: 300.ms)
                .scale(
                  begin: const Offset(0.5, 0.5),
                  end: const Offset(1, 1),
                  duration: 300.ms,
                  curve: Curves.easeOutBack,
                ),

          const SizedBox(height: SpacingTokens.md),
        ],
      ),
    );
  }

  Widget _buildProgressBar(BuildContext context) {
    final theme = Theme.of(context);
    final progress = _lines.isEmpty ? 0.0 : _linesCompleted / _lines.length;
    return Row(
      children: [
        Text(
          '${_currentLineIndex + 1}/${_lines.length}',
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(width: SpacingTokens.sm),
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(SpacingTokens.radiusPill),
            child: AnimatedContainer(
              duration: 600.ms,
              curve: Curves.easeOutBack,
              child: LinearProgressIndicator(
                value: progress,
                minHeight: 8,
                backgroundColor: theme.colorScheme.surfaceContainerHighest,
                valueColor: AlwaysStoppedAnimation(theme.colorScheme.primary),
              ),
            ),
          ),
        ),
        const SizedBox(width: SpacingTokens.sm),
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.star_rounded,
              size: 16,
              color: theme.semantic.secondaryForeground,
            ),
            const SizedBox(width: 2),
            Text(
              '$_totalStars',
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.semantic.secondaryForeground,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
      ],
    );
  }

  /// 难度模式切换：分段按钮（替代原 Slider 滑杆）。
  Widget _buildLevelSelector(BuildContext context) {
    final theme = Theme.of(context);

    return SegmentedButton<ReciteLevel>(
      segments: [
        for (final level in ReciteLevel.values)
          ButtonSegment(value: level, label: Text(level.label)),
      ],
      selected: {_level},
      onSelectionChanged:
          (_isComplete || _settlementStarted || _completedAt != null)
          ? null
          : (selection) => _changeLevel(selection.first),
      showSelectedIcon: false,
      style: ButtonStyle(
        visualDensity: VisualDensity.compact,
        textStyle: WidgetStatePropertyAll(theme.textTheme.labelMedium),
      ),
    );
  }

  Widget _buildCurrentLine(
    BuildContext context,
    List<String> lineChars,
    bool allFilled,
  ) {
    final theme = Theme.of(context);

    // 预加载拼音数据用于定位
    List<String> pinyinParts = [];
    if (_showHint && _currentLineIndex < _pinyinLines.length) {
      pinyinParts = _pinyinLines[_currentLineIndex].split(' ');
    }

    Widget lineWidget = Wrap(
      alignment: WrapAlignment.center,
      children: lineChars.asMap().entries.map((entry) {
        final i = entry.key;
        final char = entry.value;
        final isBlank = _blankPositions.contains(i);
        final isFilled = _filledChars.containsKey(i);
        final isActiveBlank =
            isBlank &&
            !isFilled &&
            _blankPositions.indexOf(i) == _currentBlankIdx;

        if (isBlank && !isFilled) {
          // 空白槽位
          Widget slot = _BlankSlot(
            isActive: isActiveBlank,
            shake: isActiveBlank && _shakeActive,
          );

          // 在活跃空白槽位上方显示拼音提示
          if (isActiveBlank && _showHint) {
            final pinyin = i < pinyinParts.length ? pinyinParts[i] : '';
            if (pinyin.isNotEmpty && !_isPunctuation(pinyin)) {
              slot = Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                        pinyin,
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: theme.colorScheme.tertiary,
                          fontWeight: FontWeight.w600,
                        ),
                      )
                      .animatePage(context)
                      .fadeIn(duration: 300.ms)
                      .slideY(begin: 0.3, end: 0, duration: 300.ms),
                  slot,
                ],
              );
            }
          }

          return slot;
        }

        final displayChar = isFilled ? _filledChars[i]! : char;
        final color = isFilled
            ? theme.colorScheme.primary
            : allFilled
            ? theme.colorScheme.primary
            : theme.colorScheme.onSurface;

        Widget charWidget = Text(
          displayChar,
          style: theme.textTheme.headlineSmall?.copyWith(
            color: color,
            fontWeight: isFilled ? FontWeight.bold : FontWeight.normal,
            letterSpacing: 2,
            height: 2,
            fontFamilyFallback: TypographyTokens.serifFallback,
          ),
        );

        // 刚填入的字：缩放入场
        if (isFilled && _correctFlash) {
          charWidget = charWidget.animate().scale(
            begin: const Offset(1.3, 1.3),
            end: const Offset(1, 1),
            duration: 300.ms,
            curve: Curves.easeOutBack,
          );
        }

        return charWidget;
      }).toList(),
    );

    // 整句完成时加光泽
    if (allFilled) {
      lineWidget = lineWidget.animate().shimmer(
        duration: 800.ms,
        color: theme.colorScheme.primary.withValues(alpha: 0.3),
      );
    }

    // 换句入场动画；AutoFitLine 保证窄屏下整行（含填字槽）单行缩小
    return KeyedSubtree(
      key: ValueKey(_lineAnimKey),
      child: AutoFitLine(
        child: lineWidget
            .animatePage(context)
            .fadeIn(duration: 400.ms)
            .slideX(
              begin: 0.15,
              end: 0,
              duration: 400.ms,
              curve: Curves.easeOut,
            ),
      ),
    );
  }

  Widget _buildCandidateGrid(BuildContext context) {
    final theme = Theme.of(context);
    return Wrap(
      spacing: SpacingTokens.sm,
      runSpacing: SpacingTokens.sm,
      alignment: WrapAlignment.center,
      children: _candidates.asMap().entries.map((entry) {
        final i = entry.key;
        final char = entry.value;

        return Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: () => _onCandidateTap(char),
                borderRadius: BorderRadius.circular(SpacingTokens.radiusMedium),
                child: AnimatedContainer(
                  duration: 200.ms,
                  width: 52,
                  height: 52,
                  decoration: BoxDecoration(
                    color: theme.colorScheme.primaryContainer.withValues(
                      alpha: 0.5,
                    ),
                    borderRadius: BorderRadius.circular(
                      SpacingTokens.radiusMedium,
                    ),
                    border: Border.all(
                      color: theme.colorScheme.primary.withValues(alpha: 0.2),
                    ),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    char,
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            )
            .animate()
            .scale(
              begin: const Offset(0, 0),
              end: const Offset(1, 1),
              delay: (60 * i).ms,
              duration: 300.ms,
              curve: Curves.easeOutBack,
            )
            .fadeIn(delay: (60 * i).ms, duration: 200.ms);
      }).toList(),
    );
  }

  // ─────────────────────────────────────────────────────────────
  // 默写模式
  // ─────────────────────────────────────────────────────────────

  Widget _buildDictation(BuildContext context) {
    final theme = Theme.of(context);

    return Padding(
      // 顶部间距收紧：标题紧贴 AppBar 分段按钮底缘。
      padding: const EdgeInsets.fromLTRB(
        SpacingTokens.lg,
        SpacingTokens.xs,
        SpacingTokens.lg,
        SpacingTokens.lg,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 标题 + 手写 ⇄ 键盘切换：整体 X 轴居中。
          Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                '请默写全文',
                style: theme.textTheme.titleMedium?.copyWith(
                  color: theme.colorScheme.primary,
                ),
              ),
              IconButton(
                tooltip: _dictHandwrite ? '切换键盘输入' : '切换手写',
                icon: Icon(
                  _dictHandwrite
                      ? Icons.keyboard_outlined
                      : Icons.draw_outlined,
                  size: 20,
                ),
                color: theme.colorScheme.onSurfaceVariant,
                onPressed: _showDictDiff
                    ? null
                    : () => _update(() {
                        _dictHandwrite = !_dictHandwrite;
                        _resetHandwriteDictation();
                        if (_dictHandwrite) {
                          unawaited(_prepareHandwriteDictation());
                        }
                      }),
              ),
            ],
          ),
          const SizedBox(height: SpacingTokens.xs),
          Expanded(
            child: _showDictDiff
                ? _buildDiffResult(context)
                : _dictHandwrite
                ? _buildHandwriteDictation(context)
                : TextField(
                    controller: _dictController,
                    maxLines: null,
                    expands: true,
                    textAlignVertical: TextAlignVertical.top,
                    decoration: InputDecoration(
                      hintText: '在此默写…',
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(
                          SpacingTokens.radiusMedium,
                        ),
                      ),
                    ),
                    style: theme.textTheme.bodyLarge?.copyWith(
                      height: 2,
                      letterSpacing: 1,
                    ),
                  ),
          ),
          const SizedBox(height: SpacingTokens.md),
          if (!_showDictDiff && !_dictHandwrite)
            FilledButton.icon(
              onPressed: _canSubmitDictation ? _submitDictation : null,
              icon: const Icon(Icons.check_circle_outline),
              label: const Text('提交默写'),
            ),
        ],
      ),
    );
  }

  // ─────────────────────────────────────────────────────────────
  // 默写模式：手写逐字
  // ─────────────────────────────────────────────────────────────

  /// 手写逐句默写主体：整句格位行 + 当前字书写板。
  Widget _buildHandwriteDictation(BuildContext context) {
    final currentChar = _dictCurrentChar;
    if (_dictTargetChars.isEmpty || currentChar.isEmpty) {
      // 队列未装载（进入/换句间隙）。
      return const Center(child: CircularProgressIndicator());
    }

    return Column(
      children: [
        // 句进度 + 已完成句的笔迹回看（折叠为小字，节省纵向空间）。
        Text(
          '第 ${_currentHandwriteLine + 1}/${_lines.length} 句',
          style: Theme.of(context).textTheme.labelSmall
              ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
        ),
        const SizedBox(height: SpacingTokens.xs),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: SpacingTokens.sm),
            child: PoemSentenceWritingSheet(
              key: ValueKey('recite-sheet-$_activityId-$_currentHandwriteLine'),
              pendingInk: _pendingInk,
              onInkChanged: (ink) {
                _pendingInk = ink;
                _draft?.changed();
              },
              targetChars: _dictTargetChars,
              confirmedChars: _dictConfirmed,
              currentStrokeData: _strokeLoadingFailed
                  ? null
                  : _strokeCache[currentChar],
              onCharConfirmed: _onHandwriteCharConfirmed,
              maxBoardSide: min(
                MediaQuery.sizeOf(context).width - SpacingTokens.lg * 2,
                260.0,
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// 手写整诗完成：按句序组装全文（标点已在位），走既有逐字比对结算。
  Future<void> _submitHandwriteDictation() async {
    _update(() => _showDictDiff = true);
    _dictController.text = [
      for (var i = 0; i < _lines.length; i++)
        ...?_dictLineResults[i]?.map((c) => c.character),
    ].join();
    await _submitDictation();
  }

  Widget _buildDiffResult(BuildContext context) {
    final theme = Theme.of(context);
    final original = _lines.join('\n');
    final input = _dictController.text;
    final origChars = original.characters
        .where((ch) => !_isPunctuation(ch) && ch.trim().isNotEmpty)
        .toList();
    final inputChars = input.characters
        .where((ch) => !_isPunctuation(ch) && ch.trim().isNotEmpty)
        .toList();
    final maxLen = max(origChars.length, inputChars.length);

    return SingleChildScrollView(
      child: Wrap(
        children: List.generate(maxLen, (i) {
          final origCh = i < origChars.length ? origChars[i] : '';
          final inputCh = i < inputChars.length ? inputChars[i] : '';

          if (origCh == '\n' || inputCh == '\n') {
            return SizedBox(
              width: double.infinity,
              height: theme.textTheme.titleMedium?.fontSize ?? 20,
            );
          }

          final isCorrect = origCh == inputCh;
          final isMissing = inputCh.isEmpty;

          Color color;
          String display;
          if (isCorrect) {
            color = theme.colorScheme.primary;
            display = origCh;
          } else if (isMissing) {
            color = theme.colorScheme.onSurfaceVariant;
            display = origCh;
          } else {
            color = theme.colorScheme.error;
            display = inputCh;
          }

          return Text(
            display,
            style: theme.textTheme.titleMedium?.copyWith(
              color: color,
              fontWeight: isCorrect ? FontWeight.normal : FontWeight.bold,
              decoration: isCorrect ? null : TextDecoration.underline,
              decorationColor: color,
              height: 2,
              letterSpacing: 1,
            ),
          );
        }),
      ),
    );
  }

  // ─────────────────────────────────────────────────────────────
  // 结果卡片
  // ─────────────────────────────────────────────────────────────

  Widget _buildResultCard(BuildContext context) {
    final theme = Theme.of(context);
    final elapsed = _settledDuration ?? _draft!.clock.elapsedSeconds;
    final maxStars = _level == ReciteLevel.dictation ? 3 : _lines.length * 3;
    final displayStars = _calculateRewardStars();

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(SpacingTokens.lg),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            // 星星
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: List.generate(3, (i) {
                final filled = i < displayStars;
                return Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: SpacingTokens.xs,
                  ),
                  child:
                      Icon(
                        filled
                            ? Icons.star_rounded
                            : Icons.star_outline_rounded,
                        size: 48,
                        color: filled
                            ? theme.semantic.secondaryForeground
                            : theme.colorScheme.onSurface.withValues(
                                alpha: 0.2,
                              ),
                      ).animate().scale(
                        begin: const Offset(0, 0),
                        end: const Offset(1, 1),
                        delay: (200 * i).ms,
                        duration: 400.ms,
                        curve: Curves.elasticOut,
                      ),
                );
              }),
            ),
            const SizedBox(height: SpacingTokens.lg),

            Text(
              _level == ReciteLevel.dictation && (_dictationAccuracy ?? 0) < 0.8
                  ? '已记录练习，达到 80% 后通过'
                  : _resultTitle(displayStars),
              style: theme.textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.bold,
                color: theme.colorScheme.primary,
              ),
            ).animatePage(context).fadeIn(delay: 600.ms, duration: 400.ms),

            const SizedBox(height: SpacingTokens.lg),

            // 统计数据
            Row(
                  mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                  children: [
                    _StatItem(
                      label: '得分',
                      value: '$_totalStars/$maxStars',
                      icon: Icons.star_rounded,
                      color: theme.semantic.secondaryForeground,
                    ),
                    _StatItem(
                      label: '用时',
                      value: '${elapsed}s',
                      icon: Icons.timer_outlined,
                      color: theme.colorScheme.tertiary,
                    ),
                    _StatItem(
                      label: '句数',
                      value: '${_lines.length}',
                      icon: Icons.format_list_numbered,
                      color: theme.colorScheme.primary,
                    ),
                  ],
                )
                .animatePage(context)
                .fadeIn(delay: 800.ms, duration: 400.ms)
                .slideY(begin: 0.2, end: 0, delay: 800.ms, duration: 400.ms),

            const SizedBox(height: SpacingTokens.xl),

            TextButton.icon(
              onPressed: () => Navigator.of(context).push<void>(
                MaterialPageRoute(
                  builder: (_) =>
                      PoemPracticeHistoryPage(poemId: widget.poemId),
                ),
              ),
              icon: const Icon(Icons.history),
              label: const Text('回看作答与错句'),
            ),
            // 操作按钮
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _exitWithResult,
                    icon: const Icon(Icons.arrow_back),
                    label: const Text('返回'),
                  ),
                ),
                const SizedBox(width: SpacingTokens.md),
                Expanded(
                  child: FilledButton.icon(
                    onPressed: _restart,
                    icon: const Icon(Icons.replay),
                    label: const Text('再来一次'),
                  ),
                ),
              ],
            ).animatePage(context).fadeIn(delay: 1000.ms, duration: 400.ms),
          ],
        ),
      ),
    );
  }

  String _resultTitle(int stars) {
    if (stars >= 3) return '太棒了！完美背诵！';
    if (stars >= 2) return '不错！继续加油！';
    return '再练练，会更好！';
  }
}

// ═════════════════════════════════════════════════════════════════
// 子组件
// ═════════════════════════════════════════════════════════════════

/// 空白槽位 Widget。
class _BlankSlot extends StatelessWidget {
  const _BlankSlot({required this.isActive, this.shake = false});

  final bool isActive;
  final bool shake;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    Widget slot = Container(
      width: 28,
      height: 36,
      margin: const EdgeInsets.symmetric(horizontal: 1, vertical: 4),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(
            color: isActive
                ? theme.colorScheme.primary
                : theme.colorScheme.onSurface.withValues(alpha: 0.3),
            width: isActive ? 3 : 2,
          ),
        ),
      ),
    );

    if (isActive) {
      slot = slot
          .animate(onPlay: (c) => c.repeat(reverse: true))
          .scaleXY(begin: 0.95, end: 1.05, duration: 800.ms);
    }

    if (shake) {
      slot = slot.animate().shakeX(duration: 400.ms, hz: 5, amount: 6);
    }

    return slot;
  }
}

/// 结果页统计项。
class _StatItem extends StatelessWidget {
  const _StatItem({
    required this.label,
    required this.value,
    required this.icon,
    required this.color,
  });

  final String label;
  final String value;
  final IconData icon;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      children: [
        Icon(icon, color: color, size: 28),
        const SizedBox(height: SpacingTokens.xs),
        Text(
          value,
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.bold,
          ),
        ),
        Text(
          label,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}
