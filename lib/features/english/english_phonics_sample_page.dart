import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/utils/logger.dart';
import 'package:poemath/core/services/tts/narration_audio_cache.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/features/english/english_audio.dart';
import 'package:poemath/features/english/english_providers.dart';

final _sampleAudioId = NarrationAudioCache.key([
  'builtin-english-phonics-sample',
  'short-a-v1',
]);
const _sampleWord = 'map';
const _spellingLetters = ['p', 'm', 'a'];
const _actionIconSize = SpacingTokens.lg;
const _actionEndInset = (SpacingTokens.minTapTarget - _actionIconSize) / 2;

/// 应用内原创拼读样章。正式课程发布前仍需完成教研与发音审核。
class EnglishPhonicsSamplePage extends ConsumerStatefulWidget {
  const EnglishPhonicsSamplePage({super.key});

  @override
  ConsumerState<EnglishPhonicsSamplePage> createState() =>
      _EnglishPhonicsSamplePageState();
}

class _EnglishPhonicsSamplePageState
    extends ConsumerState<EnglishPhonicsSamplePage> {
  String? _soundChoice;
  String? _readingChoice;
  final _spelling = <String>[];
  bool _speaking = false;

  bool get _soundCorrect => _soundChoice == 'cat';
  bool get _spellingCorrect => _spelling.join() == _sampleWord;
  bool get _readingCorrect => _readingChoice == 'cat';

  Future<void> _play(String text, EnglishAudio audio) async {
    if (_speaking) return;
    final voice = ref.read(englishVoiceProvider);
    if (voice == null) {
      AppFeedback.show(
        context,
        '请先在音频设置中配置英语朗读音色。',
        kind: AppFeedbackKind.warning,
      );
      return;
    }
    setState(() => _speaking = true);
    try {
      final played = await audio.speak(text, voice);
      if (!mounted || played) return;
      AppFeedback.show(
        context,
        audio.message.isEmpty ? '英语示范暂时无法播放，请重试。' : audio.message,
        kind: AppFeedbackKind.error,
      );
    } on Object catch (error, stackTrace) {
      AppLogger.e(
        '拼读样章英语示范播放失败',
        tag: 'EnglishSample',
        error: error,
        stackTrace: stackTrace,
      );
      if (mounted) {
        AppFeedback.show(
          context,
          '英语示范暂时无法播放，请重试。',
          kind: AppFeedbackKind.error,
        );
      }
    } finally {
      if (mounted) setState(() => _speaking = false);
    }
  }

  void _appendLetter(String letter) {
    if (_spelling.contains(letter) || _spellingCorrect) return;
    setState(() => _spelling.add(letter));
  }

  void _resetSpelling() => setState(_spelling.clear);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final audio = ref.watch(
      englishAudioProvider(englishAudioKey(_sampleAudioId)),
    );
    return AppScaffold(
      backgroundScene: PineInkScene.study,
      appBar: AppBar(title: const Text('第 1 课 · 短元音 a')),
      body: SafeArea(
        top: false,
        child: ListView(
          key: const ValueKey('english-phonics-sample-list'),
          padding: const EdgeInsets.all(SpacingTokens.md),
          children: [
            ResponsiveCardGrid(
              children: [
                _sectionCard(
                  context,
                  key: const ValueKey('phonics-section-intro'),
                  title: '先认识这个音',
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          Text(
                            'Aa',
                            style: theme.textTheme.displaySmall?.copyWith(
                              color: theme.colorScheme.primary,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(width: SpacingTokens.md),
                          Expanded(
                            child: Text(
                              '短元音 /æ/\n在 cat、map、sat 里，字母 a 表示这个音。',
                              style: theme.textTheme.bodyLarge,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: SpacingTokens.sm),
                      Wrap(
                        spacing: SpacingTokens.sm,
                        runSpacing: SpacingTokens.sm,
                        children: [
                          for (final word in const ['cat', 'map', 'sat'])
                            ActionChip(
                              label: Text(word),
                              avatar: const Icon(Icons.volume_up_outlined),
                              onPressed: () => _play(word, audio),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
                _sectionCard(
                  context,
                  key: const ValueKey('phonics-section-sound'),
                  title: '1 · 字音辨一辨',
                  trailing: _soundChoice == null
                      ? null
                      : _answerFeedback(
                          context,
                          correct: _soundCorrect,
                          correctText: 'cat 中的 a 发短元音 /æ/。',
                          retryText: '再听一听 a 的声音，然后选择。',
                          inline: true,
                          resultKey: const ValueKey('phonics-sound-result'),
                        ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '哪个词里的字母 a 发短元音 /æ/？',
                        style: theme.textTheme.bodyLarge,
                      ),
                      const SizedBox(height: SpacingTokens.sm),
                      _choices(
                        keyPrefix: 'sound',
                        values: const ['cat', 'sit', 'sun'],
                        selected: _soundChoice,
                        onSelected: (value) =>
                            setState(() => _soundChoice = value),
                      ),
                    ],
                  ),
                ),
                _sectionCard(
                  context,
                  key: const ValueKey('phonics-section-blend'),
                  title: '2 · 合音读出来',
                  trailing: _trailingIconButton(
                    key: const ValueKey('phonics-blend-play'),
                    tooltip: '播放 map',
                    onPressed: () => _play(_sampleWord, audio),
                    icon: Icons.volume_up_outlined,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('把三个音连起来：', style: theme.textTheme.bodyLarge),
                      const SizedBox(height: SpacingTokens.sm),
                      const _SoundSequence(),
                      Text(
                        '慢慢合起来：/m/ · /æ/ · /p/ → map（地图）',
                        style: theme.textTheme.bodyMedium,
                      ),
                    ],
                  ),
                ),
                _sectionCard(
                  context,
                  key: const ValueKey('phonics-section-spelling'),
                  title: '3 · 拆音拼写',
                  bodyContainsAction: true,
                  trailing: _spelling.isEmpty
                      ? null
                      : _answerFeedback(
                          context,
                          correct: _spellingCorrect,
                          correctText: '拼对了：m + a + p → map。',
                          retryText: _spelling.length == _sampleWord.length
                              ? '顺序还不对，点清空后再拼一次。'
                              : '检查声音顺序：/m/ 在前，/p/ 在后。',
                          inline: true,
                          resultKey: const ValueKey('phonics-spelling-result'),
                        ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _insetContent(
                        Text(
                          '听到 /m/ · /æ/ · /p/，按顺序拼出 map。',
                          style: theme.textTheme.bodyLarge,
                        ),
                      ),
                      const SizedBox(height: SpacingTokens.sm),
                      Row(
                        children: [
                          Expanded(
                            child: Semantics(
                              label: _spelling.isEmpty
                                  ? '还没有选择字母'
                                  : '已选择 ${_spelling.join(' ')}',
                              child: Text(
                                _spelling.isEmpty
                                    ? '＿ ＿ ＿'
                                    : _spelling.join('  '),
                                key: const ValueKey('phonics-spelling-answer'),
                                style: theme.textTheme.headlineMedium,
                              ),
                            ),
                          ),
                          _trailingIconButton(
                            key: const ValueKey('phonics-spelling-clear'),
                            tooltip: '清空重来',
                            onPressed: _spelling.isEmpty
                                ? null
                                : _resetSpelling,
                            icon: Icons.backspace_outlined,
                          ),
                        ],
                      ),
                      _insetContent(
                        Wrap(
                          spacing: SpacingTokens.sm,
                          children: [
                            for (final letter in _spellingLetters)
                              FilledButton.tonal(
                                key: ValueKey('phonics-letter-$letter'),
                                onPressed: _spelling.contains(letter)
                                    ? null
                                    : () => _appendLetter(letter),
                                child: Text(
                                  letter,
                                  style: theme.textTheme.titleLarge,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                _sectionCard(
                  context,
                  key: const ValueKey('phonics-section-reading'),
                  title: '4 · 放进短句里',
                  bodyContainsAction: true,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              'The cat sat on a mat.',
                              style: theme.textTheme.titleLarge,
                            ),
                          ),
                          _trailingIconButton(
                            key: const ValueKey('phonics-reading-play'),
                            tooltip: '朗读短句',
                            onPressed: () =>
                                _play('The cat sat on a mat.', audio),
                            icon: Icons.volume_up_outlined,
                          ),
                        ],
                      ),
                      _insetContent(
                        Text('猫坐在垫子上。', style: theme.textTheme.bodyMedium),
                      ),
                      const SizedBox(height: SpacingTokens.md),
                      _insetContent(
                        Text(
                          'Which animal sat on a mat?',
                          style: theme.textTheme.bodyLarge,
                        ),
                      ),
                      const SizedBox(height: SpacingTokens.sm),
                      _insetContent(
                        _choices(
                          keyPrefix: 'reading',
                          values: const ['cat', 'map', 'bag'],
                          selected: _readingChoice,
                          onSelected: (value) =>
                              setState(() => _readingChoice = value),
                        ),
                      ),
                      if (_readingChoice != null)
                        _answerFeedback(
                          context,
                          correct: _readingCorrect,
                          correctText: '对，短句里说的是 The cat。',
                          retryText: '再读一遍短句，找出动物。',
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _sectionCard(
    BuildContext context, {
    Key? key,
    required String title,
    Widget? trailing,
    bool bodyContainsAction = false,
    required Widget child,
  }) {
    final theme = Theme.of(context);
    return ColoredCard(
      key: key,
      color: theme.colorScheme.primary,
      // Give the centered action its full hit area while keeping the glyph
      // aligned with the content edge. No translated or off-center ink.
      padding: const EdgeInsets.only(
        left: SpacingTokens.md,
        top: SpacingTokens.md,
        right: SpacingTokens.md - _actionEndInset,
        bottom: SpacingTokens.md,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (trailing == null)
            _insetContent(Text(title, style: theme.textTheme.titleMedium))
          else
            LayoutBuilder(
              builder: (context, constraints) => Row(
                children: [
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: constraints.maxWidth * 0.6,
                    ),
                    child: IntrinsicWidth(
                      child: Text(title, style: theme.textTheme.titleMedium),
                    ),
                  ),
                  const SizedBox(width: SpacingTokens.sm),
                  Expanded(child: trailing),
                ],
              ),
            ),
          const SizedBox(height: SpacingTokens.sm),
          if (bodyContainsAction) child else _insetContent(child),
        ],
      ),
    );
  }

  Widget _insetContent(Widget child) => Padding(
    padding: const EdgeInsets.only(right: _actionEndInset),
    child: child,
  );

  Widget _trailingIconButton({
    Key? key,
    required String tooltip,
    required VoidCallback? onPressed,
    required IconData icon,
  }) => Align(
    alignment: Alignment.centerRight,
    child: IconButton(
      key: key,
      tooltip: tooltip,
      onPressed: onPressed,
      padding: EdgeInsets.zero,
      iconSize: _actionIconSize,
      constraints: const BoxConstraints.tightFor(
        width: SpacingTokens.minTapTarget,
        height: SpacingTokens.minTapTarget,
      ),
      style: IconButton.styleFrom(
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.standard,
        alignment: Alignment.center,
      ),
      icon: Icon(icon),
    ),
  );

  Widget _choices({
    required String keyPrefix,
    required List<String> values,
    required String? selected,
    required ValueChanged<String> onSelected,
  }) => Wrap(
    spacing: SpacingTokens.sm,
    runSpacing: SpacingTokens.sm,
    children: [
      for (final value in values)
        ChoiceChip(
          key: ValueKey('phonics-choice-$keyPrefix-$value'),
          label: Text(value),
          selected: value == selected,
          onSelected: (_) => onSelected(value),
        ),
    ],
  );

  Widget _answerFeedback(
    BuildContext context, {
    required bool correct,
    required String correctText,
    required String retryText,
    bool inline = false,
    Key? resultKey,
  }) {
    final theme = Theme.of(context);
    final text = correct ? correctText : retryText;
    final feedback = Row(
      mainAxisSize: MainAxisSize.max,
      crossAxisAlignment: inline
          ? CrossAxisAlignment.center
          : CrossAxisAlignment.start,
      children: [
        if (inline)
          Expanded(
            child: Text(
              text,
              key: resultKey,
              textAlign: TextAlign.end,
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant.withValues(
                  alpha: 0.72,
                ),
              ),
            ),
          )
        else
          Expanded(
            child: Row(
              children: [
                Icon(
                  correct
                      ? Icons.check_circle_outline
                      : Icons.lightbulb_outline,
                  color: correct
                      ? theme.colorScheme.primary
                      : theme.colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: SpacingTokens.xs),
                Expanded(child: Text(text, style: theme.textTheme.bodyMedium)),
              ],
            ),
          ),
        if (inline) ...[
          const SizedBox(width: SpacingTokens.xs),
          Icon(
            correct ? Icons.check_circle_outline : Icons.lightbulb_outline,
            color: correct
                ? theme.colorScheme.primary
                : theme.colorScheme.onSurfaceVariant,
          ),
        ],
      ],
    );
    if (inline) return _insetContent(feedback);
    return Padding(
      padding: const EdgeInsets.only(
        top: SpacingTokens.sm,
        right: _actionEndInset,
      ),
      child: feedback,
    );
  }
}

class _SoundSequence extends StatelessWidget {
  const _SoundSequence();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Wrap(
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: SpacingTokens.xs,
      runSpacing: SpacingTokens.xs,
      children: [
        for (final (index, sound) in const ['/m/', '/æ/', '/p/'].indexed) ...[
          if (index > 0)
            Icon(
              Icons.add,
              size: SpacingTokens.md,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          Chip(label: Text(sound)),
        ],
      ],
    );
  }
}
