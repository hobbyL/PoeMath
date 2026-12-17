import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/features/poem/poem_handwriting_image.dart';
import 'package:poemath/features/poem/widgets/poem_handwriting_pad.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('单字图片只含当前笔迹，换目标字不改变像素', () async {
    Future<List<int>> render(String target, {double y = 120}) async {
      final bytes = await PoemHandwritingImage.renderCharacter(
        PoemHandwrittenChar(
          character: target,
          strokes: [
            [Offset(20, y), Offset(220, y)],
          ],
          passed: false,
        ),
      );
      expect(bytes.take(8), [137, 80, 78, 71, 13, 10, 26, 10]);
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      addTearDown(codec.dispose);
      addTearDown(frame.image.dispose);
      expect(frame.image.width, 384);
      expect(frame.image.height, 384);
      final pixels = (await frame.image.toByteData())!;
      expect(pixels.getUint8(0), 255);
      expect(pixels.getUint8(4 * (192 * 384 + 192)), lessThan(100));
      return bytes;
    }

    expect(await render('日'), await render('月'));
    expect(await render('日', y: 24), await render('日'));
  });

  test('没有书写内容时拒绝生成上传图片', () async {
    for (final strokes in <List<List<Offset>>>[
      [],
      [[]],
    ]) {
      await expectLater(
        PoemHandwritingImage.renderCharacter(
          PoemHandwrittenChar(character: '床', strokes: strokes, passed: false),
        ),
        throwsArgumentError,
      );
    }
  });
}
