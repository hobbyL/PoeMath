import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:poemath/core/utils/logger.dart';
import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/data/models/math_session.dart';
import 'package:poemath/data/models/math_scratchpad.dart';
import 'package:poemath/data/repositories/math_adventure_repository.dart';
import 'package:poemath/data/repositories/practice_draft_repository.dart';
import 'package:poemath/domain/math_adventure_catalog.dart';
import 'package:poemath/domain/math_answer_input.dart';
import 'package:poemath/features/math/application/math_practice_draft_codec.dart';
import 'package:poemath/features/math/application/math_practice_generator.dart';
import 'package:poemath/features/math/application/math_practice_mutation.dart';
import 'package:poemath/features/math/application/math_practice_progress_writer.dart';
import 'package:poemath/features/math/application/math_practice_settlement_service.dart';
import 'package:poemath/features/math/application/math_practice_snapshot.dart';
import 'package:poemath/features/math/application/math_practice_state.dart';
import 'package:poemath/features/math/math_practice_request.dart';
import 'package:poemath/features/math/practice_clock.dart';
import 'package:poemath/math_engine/math_engine_api.dart';
import 'package:poemath/math_engine/models/vertical_attempt.dart';

/// 每个页面独立创建；只编排练习，不持有 WidgetRef、导航或反馈控件。
class MathPracticeController extends ChangeNotifier {
  MathPracticeController({
    required this.drafts,
    required this.progressWriter,
    required this.settlementService,
    required this.clock,
    this.adventureNode,
    this.adventure,
  }) : profileId = ProfileScope.currentId,
       _profileRevision = ProfileScope.revision {
    _mutation = MathPracticeMutation(
      drafts: drafts,
      ensureCurrent: _ensureCurrent,
    );
    clock.onPause = () {
      _draftTimer?.cancel();
      _saveInBackground('暂停时保存草稿失败');
    };
    _profileSubscription = ProfileScope.changes.listen((_) {
      _draftTimer?.cancel();
      clock.finish();
      _draftDisabled = true;
      _publish(
        _state.copyWith(
          ready: false,
          generationError: adventureNode == null
              ? '学习档案已切换，请重新进入练习'
              : '学习档案已切换，请返回地图重新进入',
        ),
      );
    });
  }

  final PracticeDraftRepository drafts;
  final MathPracticeProgressWriter progressWriter;
  final MathPracticeSettlementService settlementService;
  final PracticeClock clock;
  final MathAdventureNode? adventureNode;
  final MathAdventureRepository? adventure;
  final String profileId;
  final int _profileRevision;
  late final MathPracticeMutation _mutation;
  late final StreamSubscription<String> _profileSubscription;
  static const _codec = MathPracticeDraftCodec();
  MathPracticeState _state = MathPracticeState();
  MathPracticeState get state => _state;
  bool _disposed = false;
  bool _draftDisabled = false;
  bool _adventureClaimed = false;
  MathPracticeSettlementResult? _settled;
  Timer? _draftTimer;

  String get draftKind =>
      adventureNode == null ? 'math' : MathAdventureNode.draftKind;
  String? get draftScope => adventureNode?.scope;
  bool get draftDisabled => _draftDisabled;

  void _publish(MathPracticeState value) {
    if (_disposed) return;
    _state = value;
    notifyListeners();
  }

  void _ensureIdentity() {
    drafts.assertCurrent();
    if (profileId != ProfileScope.currentId ||
        _profileRevision != ProfileScope.revision) {
      throw StateError('学习档案已切换，请重新进入练习');
    }
    adventure?.assertCurrent();
  }

  void _ensureCurrent() {
    _ensureIdentity();
    if (adventureNode != null) {
      if (!_adventureClaimed) throw StateError('探险练习尚未取得草稿');
      drafts.assertOwner(draftKind, scope: draftScope!);
    }
  }

  Map<String, dynamic>? readDraft() {
    _ensureIdentity();
    adventureNode?.validate();
    return drafts.get(draftKind, scope: draftScope);
  }

  void _claimAdventure() {
    adventure!.assertCurrent();
    drafts.claim(draftKind, scope: draftScope!);
    _adventureClaimed = true;
  }

  Future<void> discardDraft(Map<String, dynamic> draft) async {
    if (adventureNode != null) _claimAdventure();
    _ensureCurrent();
    await drafts.remove(
      draftKind,
      scope: draftScope,
      sessionId: draft['sessionId'] as String?,
    );
  }

  MathPracticeGeneration start(MathPracticeRequest request) {
    if (_disposed || _state.busy) throw StateError('练习仍在保存，请稍后重试');
    _ensureIdentity();
    if (adventureNode case final node?) {
      if (request.adventureProfileId != profileId ||
          request.adventureNode?.scope != node.scope) {
        throw StateError('练习请求与探险节点不一致');
      }
      adventure!.assertCanStart(node, request.difficulty);
      _claimAdventure();
    }
    _ensureCurrent();
    _draftTimer?.cancel();
    final generated = generateMathPractice(request);
    final now = DateTime.now();
    _settled = null;
    _draftDisabled = generated.error != null;
    _publish(
      MathPracticeState(
        request: generated.request,
        sessionId: now.microsecondsSinceEpoch.toString(),
        startedAt: now,
        problems: generated.problems,
        ready: generated.error == null,
        generationError: generated.error,
      ),
    );
    if (_state.ready) {
      clock.start();
      _queueDraftSave();
    }
    return generated;
  }

  Future<MathPracticeSettlementResult?> restore(
    Map<String, dynamic> draft,
  ) async {
    if (_disposed || _state.busy) return null;
    final restored = _codec.decode(
      draft,
      adventureNode: adventureNode,
      profileId: profileId,
    );
    if (adventureNode != null) _claimAdventure();
    _ensureCurrent();
    clock.start(elapsedMilliseconds: restored.elapsedMilliseconds);
    if (restored.state.completedAt != null) clock.finish();
    _publish(restored.state.copyWith(busy: true));
    try {
      if (_state.records.isNotEmpty) {
        await progressWriter.persist(_snapshot(), mutation: _mutation);
      }
      if (_disposed) return null;
      if (_state.completedAt != null) return await _settle();
      return null;
    } finally {
      _publish(_state.copyWith(busy: false));
    }
  }

  void initializationFailed(String message) {
    if (!_state.ready) _publish(_state.copyWith(generationError: message));
  }

  bool get _canEdit =>
      !_disposed &&
      _state.ready &&
      _state.judgement == null &&
      _settled == null;

  void setInput(String input) {
    if (!_canEdit || input == _state.input) return;
    _publish(_state.copyWith(input: input));
    _queueDraftSave();
  }

  void appendInput(String key) {
    if (!_canEdit) return;
    if (VerticalAttempt.supports(_state.currentProblem!)) {
      setVerticalDigit(key);
    } else if (MathAnswerInput.canAppend(_state.input, key)) {
      setInput(_state.input + key);
    }
  }

  void backspace() {
    if (!_canEdit) return;
    if (VerticalAttempt.supports(_state.currentProblem!)) {
      setVerticalDigit('');
    } else if (_state.input.isNotEmpty) {
      setInput(_state.input.substring(0, _state.input.length - 1));
    }
  }

  void setVerticalDigit(String digit) {
    if (!_canEdit || (digit.isNotEmpty && !RegExp(r'^\d$').hasMatch(digit))) {
      return;
    }
    _publish(
      _state.copyWith(
        verticalAttempt: _state.verticalAttempt.withField(
          _state.verticalField,
          digit,
        ),
      ),
    );
    _queueDraftSave();
  }

  void selectVerticalField(String field) {
    if (!_canEdit) return;
    _publish(_state.copyWith(verticalField: field));
    _queueDraftSave();
  }

  void updateScratchpad(MathScratchpadDocument document) {
    if (_disposed ||
        !_state.ready ||
        _state.completedAt != null ||
        _draftDisabled ||
        _state.currentProblem == null) {
      return;
    }
    final scratchpads = Map<int, MathScratchpadDocument>.of(_state.scratchpads);
    // Keep an empty in-memory document so clearing the last stroke does not
    // reset the canvas and discard its undo history.
    scratchpads[_state.index] = document;
    _publish(_state.copyWith(scratchpads: scratchpads));
    _queueDraftSave();
  }

  Future<AnswerJudgement?> submit({String? comparison}) async {
    if (!_canEdit || _state.busy) return null;
    _ensureCurrent();
    final problem = _state.currentProblem!;
    final process = VerticalAttempt.supports(problem)
        ? _state.verticalAttempt
        : null;
    if (process != null && !process.complete(problem)) return null;
    final answer =
        comparison ?? process?.answer(problem) ?? _state.input.trim();
    if (answer.isEmpty) return null;
    final judgement =
        process?.judge(problem) ?? MathEngine.judge(problem, answer);
    final streak = judgement.isCorrect ? _state.consecutiveCorrect + 1 : 0;
    _publish(
      _state.copyWith(
        busy: true,
        judgement: judgement,
        consecutiveCorrect: streak,
        bestConsecutive: streak > _state.bestConsecutive
            ? streak
            : _state.bestConsecutive,
        records: [
          ..._state.records,
          ProblemRecord(
            problemText: problem.problemText,
            answerText: problem.answerText,
            userAnswer: answer,
            isCorrect: judgement.isCorrect,
            skillId: problem.skillId,
            problem: problem.toJson(),
            attempt: process?.toJson(),
          ),
        ],
      ),
    );
    try {
      await _checkpoint();
      return _disposed ? null : judgement;
    } finally {
      _publish(_state.copyWith(busy: false));
    }
  }

  Future<MathPracticeSettlementResult?> next() async {
    if (_disposed || _state.busy || _state.judgement == null) {
      return null;
    }
    // 后置成就或弹窗失败时允许重试展示，不重写已完成的结算。
    if (_settled != null) {
      _ensureIdentity();
      return _settled;
    }
    _publish(_state.copyWith(busy: true));
    try {
      await _checkpoint();
      if (_disposed) return null;
      _ensureCurrent();
      if (_state.isLastProblem) return await _settle();
      _publish(
        _state.copyWith(
          index: _state.index + 1,
          input: '',
          verticalAttempt: const VerticalAttempt(),
          verticalField: 'ones',
          clearJudgement: true,
        ),
      );
      await saveDraft();
      return null;
    } finally {
      _publish(_state.copyWith(busy: false));
    }
  }

  MathPracticeSnapshot _snapshot() => MathPracticeSnapshot(
    sessionId: _state.sessionId!,
    profileId: profileId,
    request: _state.request!,
    startedAt: _state.startedAt!,
    capturedAt: DateTime.now(),
    completedAt: _state.completedAt,
    durationSeconds: clock.elapsedSeconds,
    bestStreak: _state.bestConsecutive,
    problems: _state.problems,
    records: _state.records,
    scratchpads: _state.scratchpads,
  );

  Future<void> _checkpoint() async {
    _draftTimer?.cancel();
    final snapshot = _snapshot();
    final draft = _codec.encode(_state, clock.elapsedMilliseconds);
    // 草稿与逐题写入一起登记，恢复不能插入这两个阶段之间。
    await _mutation.run(() async {
      if (!_draftDisabled) {
        await _saveEncodedDraft(draft);
      }
      await progressWriter.persist(snapshot, mutation: _mutation);
    });
  }

  Future<MathPracticeSettlementResult> _settle() async {
    _ensureCurrent();
    if (adventureNode != null &&
        (_state.records.length != _state.request!.count ||
            _state.problems.length != _state.request!.count)) {
      throw StateError('完成整组练习后才能走向下一站');
    }
    _draftTimer?.cancel();
    clock.finish();
    _publish(
      _state.copyWith(completedAt: _state.completedAt ?? DateTime.now()),
    );
    final snapshot = _snapshot();
    _publish(
      _state.copyWith(
        petRewardIntentJson:
            _state.petRewardIntentJson ??
            settlementService.capturePetReward(snapshot),
      ),
    );
    final result = await settlementService.settle(
      snapshot,
      mutation: _mutation,
      petRewardIntentJson: _state.petRewardIntentJson!,
      saveDraft: saveDraft,
      removeDraft: _removeSettledDraft,
      adventureNode: adventureNode,
      adventure: adventure,
    );
    adventure?.assertCurrent();
    _settled = result;
    return result;
  }

  Future<void> saveDraft() async {
    if (!_state.ready || _draftDisabled || _state.problems.isEmpty) return;
    _ensureCurrent();
    await _saveEncodedDraft(_codec.encode(_state, clock.elapsedMilliseconds));
  }

  Future<void> _saveEncodedDraft(Map<String, dynamic> draft) async {
    try {
      await drafts.save(draftKind, draft, scope: draftScope);
      if (_state.draftSaveError != null) {
        _publish(_state.copyWith(clearDraftSaveError: true));
      }
    } on Object {
      _publish(_state.copyWith(draftSaveError: '续练草稿保存失败'));
      rethrow;
    }
  }

  Future<void> saveBeforeLeaving() async {
    _draftTimer?.cancel();
    try {
      _ensureCurrent();
    } on StateError {
      _draftDisabled = true;
    }
    await saveDraft();
  }

  Future<void> _removeSettledDraft() async {
    _draftDisabled = true;
    try {
      await drafts.remove(
        draftKind,
        scope: draftScope,
        sessionId: _state.sessionId,
      );
    } catch (_) {
      _draftDisabled = false;
      rethrow;
    }
  }

  void _queueDraftSave() {
    if (_draftDisabled || _disposed) return;
    _draftTimer?.cancel();
    _draftTimer = Timer(
      const Duration(milliseconds: 200),
      () => _saveInBackground('续练草稿保存失败'),
    );
  }

  void _saveInBackground(String message) {
    unawaited(
      saveDraft().catchError((Object error, StackTrace stack) {
        _publish(_state.copyWith(draftSaveError: '续练草稿保存失败'));
        AppLogger.e(
          message,
          tag: 'MathPractice',
          error: error,
          stackTrace: stack,
        );
      }),
    );
  }

  @override
  void dispose() {
    _draftTimer?.cancel();
    unawaited(_profileSubscription.cancel());
    clock.dispose();
    _saveInBackground('退出时保存草稿失败');
    // 不撤销已进入恢复屏障的写入，只停止状态发布和后续用户操作。
    _disposed = true;
    super.dispose();
  }
}
