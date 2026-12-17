import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/features/poem/poem_handwriting_image.dart';
import 'package:poemath/features/poem/widgets/poem_handwriting_pad.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('只将已捕获的字迹编码为单行 PNG', () async {
    final imageBytes = await PoemHandwritingImage.renderSentence([
      const PoemHandwrittenChar(
        character: '床',
        strokes: [
          [Offset(20, 32), Offset(190, 40)],
          [Offset(70, 80), Offset(80, 190)],
        ],
        passed: true,
        checked: true,
        side: 240,
      ),
      const PoemHandwrittenChar(
        character: '前',
        strokes: [
          [Offset(30, 30), Offset(170, 200)],
        ],
        passed: false,
        checked: false,
        side: 240,
      ),
    ]);

    expect(imageBytes.take(8), [137, 80, 78, 71, 13, 10, 26, 10]);
    final codec = await ui.instantiateImageCodec(imageBytes);
    final frame = await codec.getNextFrame();
    expect(frame.image.width, 472);
    expect(frame.image.height, 224);
    frame.image.dispose();
    codec.dispose();
  });

  test('没有书写内容时拒绝生成上传图片', () async {
    await expectLater(
      PoemHandwritingImage.renderSentence(const []),
      throwsArgumentError,
    );
    await expectLater(
      PoemHandwritingImage.renderSentence([
        const PoemHandwrittenChar(
          character: '床',
          strokes: [],
          passed: false,
          checked: false,
        ),
      ]),
      throwsArgumentError,
    );
  });
}
