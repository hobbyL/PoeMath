import 'package:flutter/material.dart';
import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/domain/math_adventure_catalog.dart';
import 'package:poemath/features/math/math_practice_page.dart';

/// 每条路由拥有独立答题状态，弹出后不会覆盖背后的普通练习。
class MathAdventurePracticePage extends StatelessWidget {
  const MathAdventurePracticePage({
    super.key,
    required this.node,
    this.resume = false,
    this.fromMap = false,
  });
  final MathAdventureNode node;
  final bool resume;
  final bool fromMap;
  @override
  Widget build(BuildContext context) => MathPracticePage(
    key: ValueKey('${ProfileScope.currentId}:${node.scope}'),
    adventureNode: node,
    resume: resume,
    fromMap: fromMap,
  );
}
