import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:poemath/features/pet/pet_idle_behavior.dart';

void main() {
  testWidgets('等待间隔随机，重建不推迟，动作未完成不连续派发，也不连选同动作', (tester) async {
    final actions = <String>[];
    final behavior = PetIdleBehavior(onAction: actions.add, random: Random(17));
    addTearDown(behavior.dispose);
    void ready() => behavior.update(
      identity: 'tiger/juvenile/adventure',
      state: 'idle',
      actions: ['greet', 'move', 'sleep'],
    );
    final delays = <int>{};
    for (var action = 0; action < 12; action++) {
      ready();
      var seconds = 0;
      while (actions.length == action && seconds < 17) {
        await tester.pump(const Duration(seconds: 1));
        seconds++;
        // Rebuilds before the deadline update context without a new timer.
        if (actions.length == action) ready();
      }
      expect(seconds, inInclusiveRange(6, 16));
      delays.add(seconds);
      expect(actions.length, action + 1);
      if (action > 0) expect(actions.last, isNot(actions[action - 1]));
      await tester.pump(const Duration(minutes: 2));
      expect(actions.length, action + 1);
    }
    expect(delays.length, greaterThan(1));
  });

  testWidgets('睡眠等待后仅唤醒，休息能起身，伤心先安抚，蛋不误孵化', (tester) async {
    final actions = <String>[];
    final behavior = PetIdleBehavior(onAction: actions.add, random: Random(9));
    addTearDown(behavior.dispose);
    behavior.update(
      identity: 'tiger/juvenile/adventure',
      state: 'sleeping',
      actions: ['wake', 'move', 'sleep', 'greet'],
    );
    await tester.pump(const Duration(seconds: 19));
    expect(actions, isEmpty);
    await tester.pump(const Duration(seconds: 21));
    expect(actions, ['wake']);
    behavior.update(
      identity: 'tiger/juvenile/adventure',
      state: 'resting',
      actions: ['stand'],
    );
    await tester.pump(const Duration(seconds: 18));
    expect(actions.last, 'stand');
    behavior.update(
      identity: 'tiger/juvenile/adventure',
      state: 'sad',
      actions: ['soothe', 'move'],
    );
    await tester.pump(const Duration(seconds: 16));
    expect(actions.last, 'soothe');
    behavior.update(
      identity: 'tiger/egg/base',
      state: 'idle',
      actions: ['eggWiggle', 'hatch'],
    );
    await tester.pump(const Duration(seconds: 16));
    expect(actions, ['wake', 'stand', 'soothe', 'eggWiggle']);
  });

  testWidgets('隐藏和用户操作取消等待，恢复重新计时，换身份不沿用旧动作', (tester) async {
    final actions = <String>[];
    final behavior = PetIdleBehavior(onAction: actions.add, random: Random(5));
    behavior.update(
      identity: 'tiger/juvenile/adventure',
      state: 'idle',
      actions: ['sleep'],
    );
    await tester.pump(const Duration(seconds: 5));
    behavior.pause();
    await tester.pump(const Duration(minutes: 5));
    expect(actions, isEmpty);
    behavior.update(
      identity: 'dragon/juvenile/mythic',
      state: 'idle',
      actions: ['greet'],
    );
    await tester.pump(const Duration(seconds: 5));
    expect(actions, isEmpty);
    await tester.pump(const Duration(seconds: 11));
    expect(actions, ['greet']);
    behavior.update(
      identity: 'tiger/juvenile/adventure',
      state: 'idle',
      actions: [],
    );
    await tester.pump(const Duration(minutes: 1));
    expect(actions, ['greet']);
    behavior.update(
      identity: 'tiger/juvenile/adventure',
      state: 'idle',
      actions: ['move'],
    );
    behavior.dispose();
    await tester.pump(const Duration(minutes: 1));
    expect(actions, ['greet']);
  });
}
