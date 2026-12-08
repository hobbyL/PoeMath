// flutter test integration_test/check_in_calendar_test.dart -d emulator-5554
//   --dart-define=POEMATH_INTEGRATION_TEST=true --no-uninstall
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:poemath/core/utils/logger.dart';

import '../test/features/home/check_in_calendar_test.dart' as calendar;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    expect(
      (await PackageInfo.fromPlatform()).packageName,
      'com.poemath.app.integration',
    );
  });
  calendar.defineCheckInCalendarTests(
    capture: (tester, name) async {
      await tester.pump(const Duration(milliseconds: 300));
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const ValueKey('check-in-calendar-capture')),
      );
      final image = await boundary.toImage();
      try {
        final data = (await image.toByteData(format: ui.ImageByteFormat.png))!;
        final file = File(
          '${Directory.systemTemp.path}/check-in-calendar-$name.png',
        );
        await file.writeAsBytes(
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
        );
        AppLogger.d('日历验收截图：${file.path}', tag: 'CheckInCalendarTest');
      } finally {
        image.dispose();
      }
    },
  );
}
