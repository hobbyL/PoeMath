import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/core/services/math_worksheet_image_cropper.dart';
import 'package:poemath/core/theme/app_theme.dart';
import 'package:poemath/features/math/widgets/math_worksheet_crop_page.dart';

Future<Uint8List> _sampleImage() async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  canvas.drawRect(
    const ui.Rect.fromLTWH(0, 0, 400, 200),
    ui.Paint()..color = const ui.Color(0xFFF0F0F0),
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(400, 200);
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    if (data == null) throw StateError('PNG encoding failed');
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  } finally {
    image.dispose();
    picture.dispose();
  }
}

Future<void> _waitForCropCanvas(WidgetTester tester) async {
  for (
    var attempt = 0;
    attempt < 40 &&
        find.byKey(const ValueKey('worksheet-crop-canvas')).evaluate().isEmpty;
    attempt++
  ) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  expect(find.byKey(const ValueKey('worksheet-crop-canvas')), findsOneWidget);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('选择图片后自动进入编辑并可拖动控制点', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 800);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    late Directory directory;
    late File file;
    await tester.runAsync(() async {
      directory = await Directory.systemTemp.createTemp('worksheet_crop_');
      file = File('${directory.path}/photo.png');
      await file.writeAsBytes(await _sampleImage());
    });
    addTearDown(() async {
      if (await directory.exists()) await directory.delete(recursive: true);
    });

    MathWorksheetCropDecision? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: FilledButton(
              onPressed: () async {
                result = await Navigator.of(tester.element(find.text('打开裁剪')))
                    .push<MathWorksheetCropDecision>(
                      MaterialPageRoute(
                        builder: (_) => MathWorksheetCropPage(file: file),
                      ),
                    );
              },
              child: const Text('打开裁剪'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开裁剪'));
    await tester.pump();
    await _waitForCropCanvas(tester);
    await tester.pumpAndSettle();
    final selection = find.byKey(const ValueKey('worksheet-crop-selection'));
    final topLeft = find.byKey(const ValueKey('worksheet-crop-handle-topLeft'));
    expect(selection.hitTestable(), findsOneWidget);
    expect(topLeft.hitTestable(), findsOneWidget);
    expect(find.text('已进入裁剪编辑，拖动四角调整保留范围。'), findsNothing);
    expect(find.text('重选区域'), findsNothing);
    expect(find.byTooltip('裁剪比例：自由'), findsOneWidget);
    expect(find.byTooltip('翻转'), findsOneWidget);
    expect(find.byTooltip('撤销'), findsOneWidget);
    expect(find.byTooltip('重做'), findsOneWidget);
    expect(find.byTooltip('顺时针旋转90度'), findsOneWidget);
    expect(find.byTooltip('保存'), findsOneWidget);
    expect(
      (tester.getCenter(find.byTooltip('保存')).dy -
              tester.getCenter(find.byTooltip('顺时针旋转90度')).dy)
          .abs(),
      lessThan(1),
    );
    await tester.tap(find.byTooltip('顺时针旋转90度'));
    await tester.pumpAndSettle();
    final rotatedTopLeft = find.byKey(
      const ValueKey('worksheet-crop-handle-topLeft'),
    );
    await tester.dragFrom(
      tester.getRect(rotatedTopLeft).center,
      const Offset(60, 40),
    );
    await tester.pump();
    await tester.tap(find.byTooltip('保存'));
    await tester.pumpAndSettle();

    expect(result, isNotNull);
    expect(result!.cancelled, isFalse);
    expect(result!.imageTransforms, [
      MathWorksheetImageTransform.rotateClockwise,
    ]);
    final crop = result!.cropRect!;
    expect(crop.isValid, isTrue);
    expect(crop.left, greaterThan(0));
    expect(crop.top, greaterThan(0));
    expect(crop.right, equals(1));
    expect(crop.bottom, equals(1));
    expect(crop.right - crop.left, lessThan(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('比例、水平翻转和撤销重做可组合后保存', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 800);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    late Directory directory;
    late File file;
    await tester.runAsync(() async {
      directory = await Directory.systemTemp.createTemp(
        'worksheet_crop_tools_',
      );
      file = File('${directory.path}/photo.png');
      await file.writeAsBytes(await _sampleImage());
    });
    addTearDown(() async {
      if (await directory.exists()) await directory.delete(recursive: true);
    });

    MathWorksheetCropDecision? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: FilledButton(
              onPressed: () async {
                result = await Navigator.of(tester.element(find.text('打开裁剪')))
                    .push<MathWorksheetCropDecision>(
                      MaterialPageRoute(
                        builder: (_) => MathWorksheetCropPage(file: file),
                      ),
                    );
              },
              child: const Text('打开裁剪'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开裁剪'));
    await tester.pump();
    await _waitForCropCanvas(tester);
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('裁剪比例：自由'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('1:1'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('裁剪比例：1:1'), findsOneWidget);

    final topLeftHandle = find.byKey(
      const ValueKey('worksheet-crop-handle-topLeft'),
    );
    final originalHandlePosition = tester.getRect(topLeftHandle).center;
    await tester.dragFrom(originalHandlePosition, const Offset(30, 30));
    await tester.pumpAndSettle();
    final movedHandlePosition = tester.getRect(topLeftHandle).center;
    expect(
      (movedHandlePosition - originalHandlePosition).distance,
      greaterThan(10),
    );
    await tester.tap(find.byTooltip('撤销'));
    await tester.pumpAndSettle();
    expect(
      (tester.getRect(topLeftHandle).center - originalHandlePosition).distance,
      lessThan(2),
    );
    await tester.tap(find.byTooltip('重做'));
    await tester.pumpAndSettle();
    expect(
      (tester.getRect(topLeftHandle).center - movedHandlePosition).distance,
      lessThan(2),
    );

    await tester.tap(find.byTooltip('翻转'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('水平翻转'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('撤销'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('重做'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('顺时针旋转90度'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('保存'));
    await tester.pumpAndSettle();

    expect(result, isNotNull);
    expect(result!.imageTransforms, [
      MathWorksheetImageTransform.flipHorizontally,
      MathWorksheetImageTransform.rotateClockwise,
    ]);
    final crop = result!.cropRect!;
    final outputAspectRatio =
        (crop.right - crop.left) * 200 / ((crop.bottom - crop.top) * 400);
    expect(outputAspectRatio, closeTo(1, 1e-9));
    expect(tester.takeException(), isNull);
  });

  testWidgets('四主题明暗、窄屏大字号和横屏均可显示裁剪操作', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);

    late Directory directory;
    late File file;
    await tester.runAsync(() async {
      directory = await Directory.systemTemp.createTemp(
        'worksheet_crop_theme_',
      );
      file = File('${directory.path}/photo.png');
      await file.writeAsBytes(await _sampleImage());
    });
    addTearDown(() async {
      if (await directory.exists()) await directory.delete(recursive: true);
    });

    for (final subject in AppSubject.values) {
      for (final brightness in Brightness.values) {
        for (final size in [const Size(320, 640), const Size(640, 360)]) {
          tester.view.physicalSize = size;
          await tester.pumpWidget(
            MaterialApp(
              theme: AppTheme.resolve(subject: subject, brightness: brightness),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context)
                    .copyWith(textScaler: const TextScaler.linear(2)),
                child: child!,
              ),
              home: MathWorksheetCropPage(file: file),
            ),
          );
          await _waitForCropCanvas(tester);
          expect(find.byTooltip('裁剪比例：自由'), findsOneWidget);
          expect(find.byTooltip('翻转'), findsOneWidget);
          expect(find.byTooltip('撤销'), findsOneWidget);
          expect(find.byTooltip('重做'), findsOneWidget);
          expect(find.byTooltip('顺时针旋转90度').hitTestable(), findsOneWidget);
          expect(find.byTooltip('保存').hitTestable(), findsOneWidget);
          expect(find.text('使用整张图片'), findsNothing);
          expect(find.text('使用裁剪区域'), findsNothing);
          expect(find.text('已进入裁剪编辑，拖动四角调整保留范围。'), findsNothing);
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        }
      }
    }
  });
}
