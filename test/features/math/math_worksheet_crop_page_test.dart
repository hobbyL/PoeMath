import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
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

  testWidgets('拖动选区后确认，返回可保存的裁剪范围', (tester) async {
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
    final canvas = find.byKey(const ValueKey('worksheet-crop-canvas'));
    final bounds = tester.getRect(canvas);
    final center = bounds.center;
    await tester.dragFrom(center - const Offset(70, 30), const Offset(140, 60));
    await tester.pump();
    expect(find.text('重选区域'), findsOneWidget);

    final selection = find.byKey(const ValueKey('worksheet-crop-selection'));
    final bottomRight = find.byKey(
      const ValueKey('worksheet-crop-handle-bottomRight'),
    );
    expect(selection.hitTestable(), findsOneWidget);
    expect(bottomRight.hitTestable(), findsOneWidget);
    await tester.dragFrom(
      tester.getRect(selection).center,
      const Offset(20, 10),
    );
    await tester.pump();
    await tester.dragFrom(
      tester.getRect(bottomRight).center,
      const Offset(20, 20),
    );
    await tester.pump();
    await tester.tap(find.text('使用裁剪区域'));
    await tester.pumpAndSettle();

    expect(result, isNotNull);
    expect(result!.cancelled, isFalse);
    final crop = result!.cropRect!;
    expect(crop.isValid, isTrue);
    expect(crop.left, greaterThan(0.36));
    expect(crop.right, greaterThan(0.75));
    expect(crop.bottom, greaterThan(0.75));
    expect(crop.right - crop.left, lessThan(1));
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
          expect(find.text('使用整张图片').hitTestable(), findsOneWidget);
          expect(find.text('使用裁剪区域').hitTestable(), findsOneWidget);
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        }
      }
    }
  });
}
