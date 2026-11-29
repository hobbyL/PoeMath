import 'package:flutter/material.dart';
import 'package:poemath/core/theme/design_tokens.dart';

/// 主题、外观与音色选择共用的弹层：居中标题、70% 限高和滚动正文。
class AppSelectionSheet extends StatelessWidget {
  const AppSelectionSheet({
    super.key,
    required this.title,
    required this.child,
  });

  final String title;
  final Widget child;

  static Future<T?> show<T>({
    required BuildContext context,
    required String title,
    required WidgetBuilder builder,
  }) => showModalBottomSheet<T>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: false,
    builder: (sheetContext) =>
        AppSelectionSheet(title: title, child: builder(sheetContext)),
  );

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: BoxConstraints(
      maxHeight: MediaQuery.sizeOf(context).height * .7,
    ),
    child: SafeArea(
      top: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(height: SpacingTokens.md),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: SpacingTokens.md),
            child: Text(
              title,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.titleMedium
                  ?.copyWith(fontWeight: FontWeight.w600),
            ),
          ),
          const SizedBox(height: SpacingTokens.sm),
          Flexible(child: SingleChildScrollView(child: child)),
          const SizedBox(height: SpacingTokens.md),
        ],
      ),
    ),
  );
}
