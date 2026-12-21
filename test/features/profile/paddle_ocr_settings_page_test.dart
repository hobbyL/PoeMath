import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_math_fork/flutter_math.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gpt_markdown/gpt_markdown.dart';
import 'package:image_picker/image_picker.dart';
import 'package:poemath/core/services/paddle_ocr_client.dart';
import 'package:poemath/core/services/paddle_ocr_model.dart';
import 'package:poemath/core/services/secure_credential_store.dart';
import 'package:poemath/core/theme/app_theme.dart';
import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/widgets/app_widgets.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/data/repositories/settings/paddle_ocr_settings.dart';
import 'package:poemath/features/profile/paddle_ocr_settings_page.dart';
import 'package:poemath/features/profile/providers/paddle_ocr_test_image_provider.dart';

import '../../helpers/hive_test_helper.dart';
import '../../helpers/parent_access_test_helper.dart';
import '../../helpers/picture_story_fixture.dart';

final class _MemoryCredentialStore extends SecureCredentialStore {
  String? token;

  @override
  Future<String?> readPaddleOcrToken() async => token;

  @override
  Future<void> savePaddleOcrToken(String value) async => token = value;

  @override
  Future<void> deletePaddleOcrToken() async => token = null;
}

Future<void> _pumpPage(
  WidgetTester tester,
  _MemoryCredentialStore credentialStore, {
  ThemeData? theme,
  double textScale = 1,
  PaddleOcrTestImagePicker? picker,
  PaddleOcrSentenceRecognizer? recognize,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        secureCredentialStoreProvider.overrideWithValue(credentialStore),
        if (picker != null)
          paddleOcrTestImagePickerProvider.overrideWithValue(picker),
        if (recognize != null)
          paddleOcrSentenceRecognizerProvider.overrideWithValue(recognize),
      ],
      child: MaterialApp(
        theme: theme,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: const PaddleOcrSettingsPage(),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _openModels(WidgetTester tester) async {
  final selector = find.text('识别模型');
  await tester.ensureVisible(selector);
  await tester.pumpAndSettle();
  await tester.tap(selector);
  await tester.pumpAndSettle();
  expect(find.byType(AppSelectionSheet), findsOneWidget);
}

Future<void> _pickTestImage(WidgetTester tester, String source) async {
  await tester.ensureVisible(find.text('测试'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('测试'));
  await tester.pumpAndSettle();
  expect(find.byType(AppSelectionSheet), findsOneWidget);
  expect(find.text('拍照'), findsOneWidget);
  expect(find.text('从相册选择'), findsOneWidget);
  await tester.ensureVisible(find.text(source));
  await tester.pumpAndSettle();
  await tester.tap(find.text(source));
  await tester.pumpAndSettle();
}

Finder _option(String id) => find.descendant(
  of: find.byType(AppSelectionSheet),
  matching: find.widgetWithText(AppTile, id),
);

Future<void> _chooseModel(WidgetTester tester, String id) async {
  final option = _option(id);
  await tester.ensureVisible(option);
  await tester.pumpAndSettle();
  await tester.tap(option);
  await tester.pumpAndSettle();
  expect(find.byType(AppSelectionSheet), findsNothing);
  expect(find.text(id), findsOneWidget);
}

Future<void> _saveSettings(WidgetTester tester) async {
  // 让 Token 和模型的连续写入在真实 IO 环境中完成。
  await tester.runAsync(() => tester.tap(find.text('安全保存')));
  await drainHiveWritesForTesting(tester);
  await tester.pumpAndSettle();
}

void main() {
  setUp(() async {
    await setUpHiveForTesting();
    await unlockParentForTesting();
  });

  tearDown(() async {
    lockParentForTesting();
    await tearDownHiveForTesting();
  });

  testWidgets('未配置时显示统一空态，新增配置后才显示 Token 表单', (tester) async {
    await _pumpPage(tester, _MemoryCredentialStore());

    expect(find.byType(AppEmptyState), findsOneWidget);
    expect(find.text('还没有 OCR 配置'), findsOneWidget);
    expect(find.text('测试'), findsNothing);
    expect(find.byType(TextField), findsNothing);
    expect(find.textContaining('本设置仅影响诗词听写默写模式'), findsNothing);

    await tester.tap(find.text('新增配置'));
    await tester.pumpAndSettle();

    expect(find.byType(AppEmptyState), findsNothing);
    expect(find.byType(TextField), findsOneWidget);
    expect(find.text('测试'), findsNothing);
    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller!.text, isEmpty);
    expect(field.obscureText, isTrue);
    expect(find.text('PaddleOCR-VL-1.8'), findsOneWidget);
  });

  testWidgets('新增配置从 7 个内置模型中单选，保存后卡片显示所选模型', (tester) async {
    final store = _MemoryCredentialStore();
    await _pumpPage(tester, store);
    await tester.tap(find.text('新增配置'));
    await tester.pumpAndSettle();
    await _openModels(tester);
    final tiles = tester.widgetList<AppTile>(
      find.descendant(
        of: find.byType(AppSelectionSheet),
        matching: find.byType(AppTile),
      ),
    );
    expect(
      tiles.map((tile) => tile.title),
      unorderedEquals([
        'PaddleOCR-VL-1.8',
        'PaddleOCR-VL-1.6',
        'PaddleOCR-VL-1.5',
        'PaddleOCR-VL',
        'PP-OCRv5',
        'PP-StructureV3',
        'PP-StructureV4',
      ]),
    );
    expect(
      tiles.singleWhere((tile) => tile.selected).title,
      'PaddleOCR-VL-1.8',
    );
    await _chooseModel(tester, 'PP-OCRv5');
    await tester.enterText(find.byType(TextField), 'test-token');
    await tester.pumpAndSettle();
    await _saveSettings(tester);
    expect(find.text('PP-OCRv5'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
    await tester.tap(find.text('编辑'));
    await tester.pumpAndSettle();
    await _openModels(tester);
    expect(tester.widget<AppTile>(_option('PP-OCRv5')).selected, isTrue);
    await _chooseModel(tester, 'PaddleOCR-VL-1.6');
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.text('PP-OCRv5'), findsOneWidget);
    expect(find.text('PaddleOCR-VL-1.6'), findsNothing);
    expect(store.token, 'test-token');
  });

  testWidgets('已配置卡片不显示密钥行或查看入口', (tester) async {
    final credentialStore = _MemoryCredentialStore()..token = 'saved-token';
    await _pumpPage(tester, credentialStore);

    expect(find.byType(AppEmptyState), findsNothing);
    expect(find.text('上传本句手写图片进行识别'), findsNothing);
    expect(find.text('启用 PaddleOCR 识别'), findsOneWidget);
    expect(find.textContaining('默写会上传当前字笔迹；练习卷只在你主动开始时上传整页图片'), findsOneWidget);
    expect(find.text('PaddleOCR-VL-1.8'), findsOneWidget);
    expect(find.text('默认关闭，需家长同意后启用'), findsNothing);
    expect(find.text('AI Studio Token'), findsNothing);
    expect(find.textContaining('Token 已安全保存在本机'), findsNothing);
    expect(find.text('更换 Token'), findsNothing);
    expect(find.byType(Divider), findsOneWidget);
    expect(find.byKey(const ValueKey('ocr-test-action')), findsOneWidget);
    expect(
      find.widgetWithIcon(TextButton, Icons.edit_outlined),
      findsOneWidget,
    );
    expect(
      find.widgetWithIcon(TextButton, Icons.delete_outline),
      findsOneWidget,
    );
    expect(find.text('••••••••••••'), findsNothing);
    expect(find.text('saved-token'), findsNothing);
    expect(find.byIcon(Icons.visibility_outlined), findsNothing);
    expect(find.byIcon(Icons.visibility_off_outlined), findsNothing);
    expect(find.byType(TextField), findsNothing);
  });

  testWidgets('仅编辑时可查看已保存密钥，取消丢弃草稿，再次编辑默认遮挡', (tester) async {
    final credentialStore = _MemoryCredentialStore()..token = 'saved-token';
    await _pumpPage(tester, credentialStore);
    TextField field() => tester.widget<TextField>(find.byType(TextField));

    await tester.tap(find.text('编辑'));
    await tester.pumpAndSettle();
    expect(field().controller!.text, 'saved-token');
    expect(field().obscureText, isTrue);
    expect(find.text('删除'), findsNothing);
    expect(find.text('测试'), findsNothing);
    expect(find.text('安全保存'), findsOneWidget);

    await tester.tap(find.byTooltip('显示 Token'));
    await tester.pumpAndSettle();
    expect(field().obscureText, isFalse);
    expect(field().controller!.text, 'saved-token');
    expect(find.byTooltip('隐藏 Token'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'draft-token');
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    expect(find.byTooltip('显示 Token'), findsNothing);
    expect(find.byTooltip('隐藏 Token'), findsNothing);
    expect(credentialStore.token, 'saved-token');

    await tester.tap(find.text('编辑'));
    await tester.pumpAndSettle();
    expect(field().obscureText, isTrue);
    expect(field().controller!.text, 'saved-token');
  });

  testWidgets('编辑保存后隐藏密钥，再次编辑可查看新密钥', (tester) async {
    final credentialStore = _MemoryCredentialStore()..token = 'saved-token';
    await _pumpPage(tester, credentialStore);
    await tester.tap(find.text('编辑'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('显示 Token'));
    await tester.enterText(find.byType(TextField), 'new-token');
    await tester.pumpAndSettle();
    await _saveSettings(tester);
    expect(credentialStore.token, 'new-token');
    expect(find.byType(TextField), findsNothing);
    expect(find.text('new-token'), findsNothing);
    expect(find.byTooltip('显示 Token'), findsNothing);
    expect(find.byTooltip('隐藏 Token'), findsNothing);

    await tester.tap(find.text('编辑'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField)).obscureText,
      isTrue,
    );
    await tester.tap(find.byTooltip('显示 Token'));
    await tester.pumpAndSettle();
    expect(find.text('new-token'), findsOneWidget);
    await tester.tap(find.byTooltip('隐藏 Token'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField)).obscureText,
      isTrue,
    );
  });

  testWidgets('首次启用确认整页识别用途，关闭后重新开启不重复确认，删除仍需确认', (tester) async {
    final credentialStore = _MemoryCredentialStore()..token = 'saved-token';
    await _pumpPage(tester, credentialStore);

    final settings = PaddleOcrSettings(credentialStore);
    for (final (index, enabled) in [true, false, true].indexed) {
      await tester.runAsync(() => tester.tap(find.byType(Switch)));
      await tester.pumpAndSettle();
      if (index == 0) {
        expect(find.text('确认启用 PaddleOCR？'), findsOneWidget);
        expect(find.textContaining('把选中的整页图片发送至百度 AI Studio'), findsOneWidget);
        await tester.runAsync(() => tester.tap(find.text('确认启用')));
        await tester.pumpAndSettle();
      } else {
        expect(find.byType(AlertDialog), findsNothing);
      }
      await drainHiveWritesForTesting(tester);
      await tester.pumpAndSettle();
      expect(tester.widget<Switch>(find.byType(Switch)).value, enabled);
      expect(settings.enabledPreference, enabled);
    }

    await tester.runAsync(() => tester.tap(find.text('删除')));
    await tester.pumpAndSettle();
    expect(find.text('删除 PaddleOCR Token？'), findsOneWidget);
    expect(credentialStore.token, 'saved-token');
    await tester.runAsync(
      () => tester.tap(find.widgetWithText(FilledButton, '删除')),
    );
    await tester.pumpAndSettle();
    await drainHiveWritesForTesting(tester);
    await tester.pumpAndSettle();
    expect(credentialStore.token, isNull);
    expect(settings.enabledPreference, isFalse);
    expect(find.byType(AppEmptyState), findsOneWidget);
  });

  testWidgets('相册单次测试预览后才上传，用已保存的模型，保留识别原文和关闭状态', (tester) async {
    final store = _MemoryCredentialStore();
    final settings = PaddleOcrSettings(store);
    final image = await tester.runAsync(() async {
      await settings.saveToken('saved-token', model: PaddleOcrModel.ppOcrV5);
      return pictureStoryPng();
    });
    final sources = <ImageSource>[];
    final requests = <(Uint8List, String, PaddleOcrModel)>[];
    const text = '春眠不觉晓，\n处处闻啼鸟。';
    await _pumpPage(
      tester,
      store,
      picker: (source) async {
        sources.add(source);
        return image;
      },
      recognize:
          ({
            required imageBytes,
            required token,
            required model,
            required cancelToken,
          }) async {
            requests.add((imageBytes, token, model));
            return text;
          },
    );
    await _pickTestImage(tester, '从相册选择');
    expect(sources, [ImageSource.gallery]);
    expect(find.textContaining('上传至百度 AI Studio'), findsOneWidget);
    expect(find.textContaining('使用 PP-OCRv5'), findsOneWidget);
    expect(find.textContaining('saved-token'), findsNothing);
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(Image),
      ),
      findsOneWidget,
    );
    expect(requests, isEmpty);
    await tester.tap(find.text('上传并识别'));
    await tester.pumpAndSettle();
    expect(requests, [(image, 'saved-token', PaddleOcrModel.ppOcrV5)]);
    expect(find.text('识别结果'), findsOneWidget);
    expect(find.byType(GptMarkdown), findsNothing);
    expect(find.text('查看原文'), findsNothing);
    expect(
      tester.widget<SelectableText>(find.byType(SelectableText)).data,
      text,
    );
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
    expect(settings.enabledPreference, isFalse);
  });

  testWidgets('测试结果排版行内和独立公式，查看原文不重复上传或加载嵌入图片', (tester) async {
    final image = await tester.runAsync(pictureStoryPng);
    const text =
        '第一行\n第二行\n\n'
        r' $$ 7\times9\bigcirc40\div5 $$ '
        '\n\n'
        r'分数 $\frac{1}{2}$'
        '\n\n'
        r'![题图](https://example.invalid/photo.jpg)';
    var uploads = 0;
    await _pumpPage(
      tester,
      _MemoryCredentialStore()..token = 'saved-token',
      picker: (_) async => image,
      recognize:
          ({
            required imageBytes,
            required token,
            required model,
            required cancelToken,
          }) async {
            uploads++;
            return text;
          },
    );
    await _pickTestImage(tester, '拍照');
    await tester.tap(find.text('上传并识别'));
    await tester.pumpAndSettle();
    expect(find.byType(Math), findsNWidgets(2));
    for (final formula in tester.widgetList<Math>(find.byType(Math))) {
      expect(formula.parseError, isNull);
    }
    expect(find.textContaining(r'\bigcirc', findRichText: true), findsNothing);
    expect(find.textContaining('第一行\n第二行', findRichText: true), findsWidgets);
    expect(
      find.descendant(
        of: find.byType(GptMarkdown),
        matching: find.byType(Image),
      ),
      findsNothing,
    );
    await tester.tap(find.text('查看原文'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<SelectableText>(find.byType(SelectableText)).data,
      text,
    );
    await tester.tap(find.text('查看排版'));
    await tester.pumpAndSettle();
    expect(find.byType(Math), findsNWidgets(2));
    expect(uploads, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('取消拍照、拒绝相册权限和取消预览都不上传，仍可再次测试', (tester) async {
    final image = await tester.runAsync(pictureStoryPng);
    final sources = <ImageSource>[];
    var uploads = 0;
    await _pumpPage(
      tester,
      _MemoryCredentialStore()..token = 'saved-token',
      picker: (source) async {
        sources.add(source);
        if (sources.length == 1) return null;
        if (sources.length == 2) {
          throw PlatformException(
            code: 'photo_access_denied',
            message: 'private-path',
          );
        }
        return image;
      },
      recognize:
          ({
            required imageBytes,
            required token,
            required model,
            required cancelToken,
          }) async {
            uploads++;
            return '未确认';
          },
    );
    await _pickTestImage(tester, '拍照');
    expect(find.byType(AlertDialog), findsNothing);
    await _pickTestImage(tester, '从相册选择');
    expect(find.textContaining('相机或相册权限'), findsOneWidget);
    expect(find.textContaining('private-path'), findsNothing);
    await _pickTestImage(tester, '拍照');
    expect(sources, [
      ImageSource.camera,
      ImageSource.gallery,
      ImageSource.camera,
    ]);
    expect(find.textContaining('使用 PaddleOCR-VL-1.8'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(uploads, 0);
  });

  testWidgets('拍照测试可重试，等待中阻止重复提交，取消后忽略迟到的结果', (tester) async {
    final image = await tester.runAsync(pictureStoryPng);
    final pending = Completer<String>();
    final requests = <PaddleOcrCancelToken>[];
    await _pumpPage(
      tester,
      _MemoryCredentialStore()..token = 'saved-token',
      picker: (_) async => image,
      recognize:
          ({
            required imageBytes,
            required token,
            required model,
            required cancelToken,
          }) async {
            requests.add(cancelToken);
            if (requests.length == 1) {
              throw const PaddleOcrException('PaddleOCR 识别超时');
            }
            return pending.future;
          },
    );
    await _pickTestImage(tester, '拍照');
    await tester.tap(find.text('上传并识别'));
    await tester.pumpAndSettle();
    expect(find.text('PaddleOCR 识别超时'), findsOneWidget);
    await tester.tap(find.text('重试'));
    await tester.tap(find.text('重试'));
    await tester.pump();
    expect(find.text('正在识别…'), findsOneWidget);
    expect(requests.length, 2);
    expect(requests.last.isCancelled, isFalse);
    await tester.tap(find.text('取消识别'));
    await tester.pumpAndSettle();
    expect(requests.last.isCancelled, isTrue);
    pending.complete('迟到的结果');
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('迟到的结果'), findsNothing);
    expect(find.text('测试').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('家长授权失效后选图结果不能继续预览和上传', (tester) async {
    final selected = Completer<Uint8List?>();
    final image = await tester.runAsync(pictureStoryPng);
    await _pumpPage(
      tester,
      _MemoryCredentialStore()..token = 'saved-token',
      picker: (_) => selected.future,
    );
    await _pickTestImage(tester, '拍照');
    lockParentForTesting();
    selected.complete(image);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('请先由家长解锁'), findsOneWidget);
  });

  for (final subject in AppSubject.values) {
    for (final brightness in Brightness.values) {
      testWidgets('OCR 测试、编辑和删除在两倍字号下等宽同行 $subject / $brightness', (
        tester,
      ) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(320, 800);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final image = await tester.runAsync(pictureStoryPng);
        await _pumpPage(
          tester,
          _MemoryCredentialStore()..token = 'saved-token',
          theme: AppTheme.resolve(subject: subject, brightness: brightness),
          textScale: 2,
          picker: (_) async => image,
          recognize:
              ({
                required imageBytes,
                required token,
                required model,
                required cancelToken,
              }) async =>
                  r'$$ 7\times9\bigcirc40\div5 + 1000000000 $$'
                  '\n\n${'春眠不觉晓，处处闻啼鸟。\n' * 20}',
        );
        for (final size in [const Size(320, 800), const Size(800, 320)]) {
          tester.view.physicalSize = size;
          await tester.pumpAndSettle();
          final testAction = find.widgetWithText(TextButton, '测试');
          final edit = find.widgetWithText(TextButton, '编辑');
          final delete = find.widgetWithText(TextButton, '删除');
          await tester.ensureVisible(edit);
          await tester.pumpAndSettle();
          final left = tester.getRect(edit);
          final right = tester.getRect(delete);
          final first = tester.getRect(testAction);
          expect(first.center.dy, closeTo(left.center.dy, 1));
          expect(first.width, closeTo(left.width, 1));
          expect(first.right, lessThan(left.left));
          expect(
            first.height,
            greaterThanOrEqualTo(SpacingTokens.minTapTarget),
          );
          expect(testAction.hitTestable(), findsOneWidget);
          expect(left.center.dy, closeTo(right.center.dy, 1));
          expect(left.width, closeTo(right.width, 1));
          expect(left.right, lessThan(right.left));
          expect(left.height, greaterThanOrEqualTo(SpacingTokens.minTapTarget));
          expect(edit.hitTestable(), findsOneWidget);
          expect(delete.hitTestable(), findsOneWidget);
          await _pickTestImage(tester, '从相册选择');
          expect(find.text('上传并识别').hitTestable(), findsOneWidget);
          await tester.tap(find.text('上传并识别'));
          await tester.pumpAndSettle();
          expect(find.byType(Math), findsOneWidget);
          expect(find.text('查看原文').hitTestable(), findsOneWidget);
          await tester.tap(find.text('关闭'));
          await tester.pumpAndSettle();
          await tester.tap(edit);
          await tester.pumpAndSettle();
          await _openModels(tester);
          await _chooseModel(tester, 'PP-StructureV3');
          await tester.ensureVisible(find.text('取消'));
          await tester.pumpAndSettle();
          await tester.tap(find.text('取消'));
          await tester.pumpAndSettle();
          expect(find.text('PaddleOCR-VL-1.8'), findsOneWidget);
          expect(tester.takeException(), isNull);
        }
      });
    }
  }
}
