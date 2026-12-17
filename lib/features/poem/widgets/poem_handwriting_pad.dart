// lib/features/poem/widgets/poem_handwriting_pad.dart
//
// 诗词默写手写板：单字田字格手写、笔顺几何核对及可选的单字识别。
//
// 笔顺几何比对用于核验当前字。默写场景不展示参考字形，避免泄露答案；
// 核对不过可重写或「就这样」继续，但该字会使整句不计正确。

import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/domain/writing_geometry.dart';
import 'package:poemath/domain/writing_stroke_data.dart';
import 'package:poemath/features/poem/widgets/poem_stroke_numbers.dart';
import 'package:poemath/features/textbook/writing/writing_canvas.dart';

/// 手写确认结果：笔迹随回调上交，父组件可在句子格里缩放预览。
class PoemHandwrittenChar {
  const PoemHandwrittenChar({
    required this.character,
    required this.strokes,
    required this.passed,
    this.checked = false,
    this.forcedIncorrect = false,
    this.recognizedCharacter,
    this.side = 240,
  });

  /// 格位上的目标字（非孩子实际写的字——默写不回显对错字形）。
  final String character;

  /// 孩子笔迹（板内局部坐标，side 见 [PoemHandwritingPad.side]）。
  final List<List<Offset>> strokes;

  /// 当前字通过所有启用的核对。
  final bool passed;

  /// 核对通过时为 true，自由书写和主动跳过时为 false。
  final bool checked;

  /// 选择「就这样」继续。
  final bool forcedIncorrect;

  /// 核对得到的实际单字，和格位目标字分开保存。
  final String? recognizedCharacter;
  final double side;

  Map<String, dynamic> toJson() => {
    'character': character,
    'passed': passed,
    'checked': checked,
    'forcedIncorrect': forcedIncorrect,
    if (recognizedCharacter != null) 'recognizedCharacter': recognizedCharacter,
    'side': side,
    'strokes': [
      for (final stroke in strokes)
        [
          for (final point in stroke) [point.dx, point.dy],
        ],
    ],
  };

  factory PoemHandwrittenChar.fromJson(Map<String, dynamic> json) {
    final forcedIncorrect = json['forcedIncorrect'] ?? false;
    if (forcedIncorrect is! bool) {
      throw const FormatException('手写字跳过状态无效');
    }
    final recognized = json['recognizedCharacter'] as String?;
    if (recognized != null && recognized.characters.length != 1) {
      throw const FormatException('手写字识别结果无效');
    }
    final side = (json['side'] as num).toDouble();
    if (!side.isFinite || side <= 0) throw const FormatException('手写画布尺寸无效');
    final strokes = (json['strokes'] as List)
        .map(
          (stroke) => (stroke as List).map((value) {
            final point = value as List;
            final x = (point[0] as num).toDouble();
            final y = (point[1] as num).toDouble();
            if (!x.isFinite || !y.isFinite) {
              throw const FormatException('手写笔迹坐标无效');
            }
            return Offset(x, y);
          }).toList(),
        )
        .toList();
    return PoemHandwrittenChar(
      character: json['character'] as String,
      strokes: strokes,
      passed: json['passed'] as bool,
      checked: json['checked'] as bool,
      forcedIncorrect: forcedIncorrect,
      recognizedCharacter: recognized,
      side: side,
    );
  }
}

/// 核对只展示本地定义的提示，不展示接口返回的错误正文。
final class HandwritingRecognitionFailure implements Exception {
  const HandwritingRecognitionFailure(this.message);

  final String message;
}

/// 返回一个识别出的字，用户取消时返回 null。
typedef RecognizeHandwrittenChar = Future<String?> Function(
  PoemHandwrittenChar ink,
);

/// 单字手写默写板。
///
/// 笔顺和识别都不可用时允许自由书写并按「下一个」继续，结果按未核验处理。
/// [onConfirmed] 保证每个字只回调一次；父组件据此推进并换新目标字
/// （用新 key 重建本组件，内部状态随之重置）。
class PoemHandwritingPad extends StatefulWidget {
  const PoemHandwritingPad({
    super.key,
    required this.character,
    required this.strokeData,
    required this.onConfirmed,
    this.side = 240,
    this.initialInk,
    this.onInkChanged,
    this.recognizeCharacter,
    this.onCancelRecognition,
  });

  final String character;
  final CharacterStrokeData? strokeData;
  final ValueChanged<PoemHandwrittenChar> onConfirmed;
  final double side;
  final PoemHandwrittenChar? initialInk;
  final ValueChanged<PoemHandwrittenChar>? onInkChanged;
  final RecognizeHandwrittenChar? recognizeCharacter;
  final VoidCallback? onCancelRecognition;

  @override
  State<PoemHandwritingPad> createState() => _PoemHandwritingPadState();
}

class _PoemHandwritingPadState extends State<PoemHandwritingPad> {
  List<List<Offset>> _strokes = [];
  WritingCheckResult? _result;
  String? _recognized;
  bool _checking = false;
  String? _recognitionIssue;
  bool _answered = false; // 防重入：每字只回调一次

  @override
  void initState() {
    super.initState();
    final ink = widget.initialInk;
    if (ink != null && ink.character == widget.character) {
      _strokes = [
        for (final stroke in ink.strokes)
          [for (final point in stroke) point * (widget.side / ink.side)],
      ];
    }
  }

  @override
  void didUpdateWidget(covariant PoemHandwritingPad oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.side != widget.side) {
      _strokes = [
        for (final stroke in _strokes)
          [for (final point in stroke) point * (widget.side / oldWidget.side)],
      ];
    }
  }

  void _changeInk(List<List<Offset>> strokes) {
    if (_checking || _answered) return;
    setState(() {
      _strokes = strokes;
      _result = null;
      _recognized = null;
      _recognitionIssue = null;
    });
    widget.onInkChanged?.call(_emit(passed: false, checked: false));
  }

  /// medians（1024 字体画布坐标）缩放到格内像素坐标后比对，口径同写一写。
  WritingCheckResult _checkStrokes(CharacterStrokeData data) {
    final scale = widget.side / 1024;
    return checkWriting(
      userStrokes: [
        for (final stroke in _strokes)
          if (stroke.length > 1)
            [
              for (final point in stroke)
                math.Point<double>(point.dx, point.dy),
            ],
      ],
      referenceMedians: [
        for (final median in data.medians)
          [
            for (final point in median)
              math.Point<double>(point.x * scale, point.y * scale),
          ],
      ],
    );
  }

  Future<void> _runCheck() async {
    if (_checking || _answered || _strokes.isEmpty) return;
    final data = widget.strokeData;
    final recognize = widget.recognizeCharacter;
    if (data == null && recognize == null) {
      _nextFreeform();
      return;
    }
    final result = data == null ? null : _checkStrokes(data);
    String? recognized;
    String? issue;
    if (recognize != null) {
      setState(() => _checking = true);
      try {
        recognized = await recognize(_emit(passed: false));
        if (recognized == null) issue = '已取消识别，可以重试。';
      } on HandwritingRecognitionFailure catch (error) {
        issue = error.message;
      } on Object {
        issue = '识别暂时不可用，请稍后重试。';
      }
      if (!mounted) return;
    }
    setState(() {
      _checking = false;
      _result = result;
      _recognized = recognized;
      _recognitionIssue = issue;
    });
    if (result?.allPassed == false ||
        issue != null ||
        (recognized != null && recognized != widget.character)) {
      return;
    }
    _answered = true;
    widget.onConfirmed(_emit(passed: true));
  }

  /// 核对不过：放弃当前字，带错推进。
  void _giveUp() {
    if (_answered || _checking) return;
    _answered = true;
    widget.onConfirmed(
      _emit(passed: false, checked: false, forcedIncorrect: true),
    );
  }

  /// 无笔顺数据：允许自由书写继续，但不把目标格占位字符记作正确。
  void _nextFreeform() {
    if (_answered || _strokes.isEmpty) return;
    _answered = true;
    widget.onConfirmed(_emit(passed: false, checked: false));
  }

  PoemHandwrittenChar _emit({
    required bool passed,
    bool? checked,
    bool forcedIncorrect = false,
  }) => PoemHandwrittenChar(
    // 格位目标字随笔迹上交（格位预览与判定用），板上全程不显示。
    character: widget.character,
    strokes: List.of(_strokes.map((s) => List<Offset>.of(s))),
    passed: passed,
    checked: checked ?? passed,
    forcedIncorrect: forcedIncorrect,
    recognizedCharacter: _recognized,
    side: widget.side,
  );

  void _undoStroke() {
    if (_strokes.isEmpty) return;
    _changeInk(_strokes.sublist(0, _strokes.length - 1));
  }

  Map<int, int> get _strokeNumbers {
    final badStrokes = _result?.badStrokes;
    if (badStrokes == null || badStrokes.isEmpty) return const {};
    // 核对会忽略单点轻触，绘制下标必须映射回完整笔迹，避免标错下一笔。
    final checkedIndices = [
      for (var i = 0; i < _strokes.length; i++)
        if (_strokes[i].length > 1) i,
    ];
    return {for (final index in badStrokes) checkedIndices[index]: index + 1};
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final data = widget.strokeData;
    final strokeIssue = _result?.allPassed == false;
    final problem =
        _recognitionIssue ??
        (_recognized != null && _recognized != widget.character
            ? '识别为「$_recognized」，和这一格的字不一致。'
            : null);
    final strokeNumbers = _strokeNumbers;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Stack(
          children: [
            WritingCanvas(
              strokes: _strokes,
              enabled: !_checking && !_answered,
              onStrokesChanged: _changeInk,
              highlightStrokes: strokeNumbers.keys.toSet(),
              side: widget.side,
            ),
            if (strokeNumbers.isNotEmpty)
              Positioned.fill(
                child: PoemStrokeNumbers(
                  strokes: _strokes,
                  numbers: strokeNumbers,
                ),
              ),
          ],
        ),
        const SizedBox(height: SpacingTokens.sm),
        if (_checking)
          Wrap(
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: SpacingTokens.sm,
            children: [
              const SizedBox.square(
                dimension: SpacingTokens.md,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const Text('正在识别这个字…'),
              if (widget.onCancelRecognition != null)
                TextButton(
                  onPressed: widget.onCancelRecognition,
                  child: const Text('取消'),
                ),
            ],
          )
        else if (problem == null && !strokeIssue)
          Wrap(
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: SpacingTokens.sm,
            children: [
              TextButton(
                onPressed: _strokes.isEmpty ? null : _undoStroke,
                child: const Text('撤销一笔'),
              ),
              TextButton(
                onPressed: _strokes.isEmpty ? null : () => _changeInk([]),
                child: const Text('清空'),
              ),
              FilledButton(
                onPressed: _strokes.isEmpty ? null : _runCheck,
                child: Text(
                  data == null && widget.recognizeCharacter == null
                      ? '下一个'
                      : '核对',
                ),
              ),
            ],
          )
        else ...[
          if (problem != null || _recognized != null)
            Text(
              problem ?? '识别的字与原文一致，请检查笔画。',
              style: theme.textTheme.bodyMedium?.copyWith(
                color: problem == null
                    ? theme.colorScheme.onSurface
                    : theme.colorScheme.error,
              ),
            ),
          if (strokeIssue)
            Text(
              _faultMessage(_result!),
              textAlign: TextAlign.start,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
          const SizedBox(height: SpacingTokens.sm),
          Wrap(
            spacing: SpacingTokens.sm,
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (_recognitionIssue != null)
                TextButton(onPressed: _runCheck, child: const Text('重试')),
              OutlinedButton(
                onPressed: () => _changeInk([]),
                child: const Text('重写'),
              ),
              FilledButton(onPressed: _giveUp, child: const Text('就这样')),
            ],
          ),
        ],
      ],
    );
  }

  String _faultMessage(WritingCheckResult result) {
    // 默写场景不回显目标字（避免泄露答案），只给笔画层面的教练提示。
    if (result.fault == StrokeFault.strokesCount) {
      return '这个字有 ${result.expectedStrokes} 笔，'
          '写了 ${result.actualStrokes} 笔，再试一次。';
    }
    return [
      for (final entry in result.strokeFaults.entries)
        '第 ${entry.key + 1} 笔：${_faultDescription(entry.value)}',
    ].join('\n');
  }

  String _faultDescription(StrokeFault fault) => switch (fault) {
    StrokeFault.direction => '方向不太对，请检查行笔方向。',
    StrokeFault.startPoint => '起笔位置不太对，请调整下笔的位置。',
    StrokeFault.endPoint => '收笔位置不太对，请调整停笔的位置。',
    StrokeFault.shape => '形状不太对，请检查笔画的弯折和走向。',
    StrokeFault.length => '长度不太合适，请调整笔画的长短。',
    StrokeFault.strokesCount => '请再数一数笔画。',
  };
}
