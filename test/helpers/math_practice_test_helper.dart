import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/features/math/application/math_practice_state.dart';
import 'package:poemath/features/math/widgets/math_practice_view.dart';

/// 读取真实页面正在展示的状态，避免测试依赖已移除的全局答题缓存。
MathPracticeState mathPracticeStateOf(WidgetTester tester) =>
    tester.widget<MathPracticeView>(find.byType(MathPracticeView).last).state;
