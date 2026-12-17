import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:image_picker/image_picker.dart';
import 'package:poemath/core/services/paddle_ocr_client.dart';
import 'package:poemath/core/services/paddle_ocr_model.dart';
import 'package:poemath/core/services/parent_access_service.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/core/widgets/parent_access_boundary.dart';
import 'package:poemath/data/repositories/settings/paddle_ocr_settings.dart';

Future<ImageSource?> selectOcrTestSource(BuildContext context) =>
    AppSelectionSheet.show<ImageSource>(
      context: context,
      title: 'OCR 识别测试',
      builder: (sheetContext) => AppTileGroup(
        children: [
          for (final source in [ImageSource.camera, ImageSource.gallery])
            if (ImagePicker().supportsImageSource(source))
              AppTile(
                icon: source == ImageSource.camera
                    ? Icons.photo_camera_outlined
                    : Icons.photo_library_outlined,
                iconColor: Theme.of(sheetContext).colorScheme.primary,
                title: source == ImageSource.camera ? '拍照' : '从相册选择',
                subtitle: '',
                allowTapWithTrailing: true,
                trailing: const SizedBox.shrink(),
                onTap: () => Navigator.pop(sheetContext, source),
              ),
        ],
      ),
    );

/// 每次测试只上传已预览的图片，不读取或修改听写授权。
class PaddleOcrTestDialog extends StatefulWidget {
  const PaddleOcrTestDialog({
    super.key,
    required this.imageBytes,
    required this.settings,
    required this.recognize,
    required this.authorize,
  });

  final Uint8List imageBytes;
  final PaddleOcrSettingsSnapshot settings;
  final PaddleOcrSentenceRecognizer recognize;
  final VoidCallback authorize;

  @override
  State<PaddleOcrTestDialog> createState() => _PaddleOcrTestDialogState();
}

class _PaddleOcrTestDialogState extends State<PaddleOcrTestDialog> {
  late final _preview = MemoryImage(widget.imageBytes);
  PaddleOcrCancelToken? _request;
  String? _result;
  String? _error;
  bool _showSource = false;

  @override
  void dispose() {
    _request?.cancel();
    unawaited(_preview.evict());
    super.dispose();
  }

  Future<void> _recognize() async {
    if (_request != null || _result != null) return;
    final request = PaddleOcrCancelToken();
    setState(() {
      _request = request;
      _error = null;
    });
    try {
      widget.authorize();
      assertParentAccess(context);
      final text = await widget.recognize(
        imageBytes: widget.imageBytes,
        token: widget.settings.token!,
        model: widget.settings.model,
        cancelToken: request,
      );
      if (!mounted || request.isCancelled) return;
      widget.authorize();
      assertParentAccess(context);
      _result = text;
    } on ParentAccessDenied {
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context);
      }
    } on PaddleOcrException catch (error) {
      _error = error.message;
    } on Object {
      _error = '识别失败，请检查网络和 OCR 配置后重试';
    } finally {
      if (mounted && !request.isCancelled) setState(() => _request = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final busy = _request != null;
    final hasMarkdown =
        _result != null && widget.settings.model != PaddleOcrModel.ppOcrV5;
    return PopScope<void>(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) _request?.cancel();
      },
      child: AlertDialog(
        scrollable: true,
        title: Text(_result == null ? 'OCR 识别测试' : '识别结果'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: SpacingTokens.sm,
          children: [
            Image(
              image: _preview,
              height: MediaQuery.sizeOf(context).height * .24,
              fit: BoxFit.contain,
              semanticLabel: '待识别图片',
            ),
            if (_result case final text?)
              if (hasMarkdown && !_showSource)
                _OcrMarkdown(text)
              else
                SelectableText(text)
            else if (busy) ...[
              const LinearProgressIndicator(),
              const Text('正在识别…'),
            ] else ...[
              Text(
                '将这张图片上传至百度 AI Studio，使用 ${widget.settings.model.id} 识别。仅测试本次图片，不改变听写设置。',
                style: theme.textTheme.bodyMedium,
              ),
              if (_error case final message?)
                Text(message, style: TextStyle(color: theme.colorScheme.error)),
            ],
          ],
        ),
        actions: [
          if (hasMarkdown)
            TextButton(
              onPressed: () => setState(() => _showSource = !_showSource),
              child: Text(_showSource ? '查看排版' : '查看原文'),
            ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(
              busy
                  ? '取消识别'
                  : _result == null
                  ? '取消'
                  : '关闭',
            ),
          ),
          if (!busy && _result == null)
            FilledButton(
              onPressed: _recognize,
              child: Text(_error == null ? '上传并识别' : '重试'),
            ),
        ],
      ),
    );
  }
}

/// 版面解析模型返回 Markdown。原图已单独预览，结果中的图片地址不再加载。
class _OcrMarkdown extends StatelessWidget {
  const _OcrMarkdown(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    Widget formula(String tex, TextStyle style) => Math.tex(
      tex,
      textStyle: style,
      onErrorFallback: (_) => Text(tex, style: style),
    );

    return SizedBox(
      width: MediaQuery.sizeOf(context).width,
      child: SelectionArea(
        child: GptMarkdown(
          text,
          isStreaming: false,
          style: Theme.of(context).textTheme.bodyLarge,
          useDollarSignsForLatex: true,
          autolink: false,
          imageBuilder: (_, _, _, _) => const SizedBox.shrink(),
          styleSheet: const GptMarkdownStyleSheet(
            latex: LatexStyle(scrollBlockHorizontally: true),
          ),
          inlineLatexBuilder: (d) => WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: MediaQuery.withNoTextScaling(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: formula(d.tex, d.style),
              ),
            ),
          ),
          blockLatexBuilder: (d) => formula(d.tex, d.style),
        ),
      ),
    );
  }
}
