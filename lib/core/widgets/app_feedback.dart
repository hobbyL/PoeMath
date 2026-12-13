import 'dart:async';

import 'package:flutter/material.dart';

import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/widgets/colored_card.dart';

enum AppFeedbackKind { success, info, warning, error }

class AppFeedbackAction {
  const AppFeedbackAction({required this.label, required this.onPressed});

  final String label;
  final VoidCallback onPressed;
}

/// A feedback destination captured from a context before an asynchronous gap.
/// It remains safe to call when the application host has already unmounted.
class AppFeedbackTarget {
  const AppFeedbackTarget._(this._host);

  final _AppFeedbackHostState? _host;

  void show(
    String message, {
    required AppFeedbackKind kind,
    Duration? duration,
    AppFeedbackAction? action,
  }) {
    if (message.trim().isEmpty) return;
    _host?.show(message, kind: kind, duration: duration, action: action);
  }
}

/// Displays brief application feedback through the root [AppFeedbackHost].
///
/// Messages replace the currently visible message. Pages choose the semantic
/// kind and retain ownership of async/lifecycle checks; the host owns layout,
/// accessibility announcement, replacement, and dismissal timing.
class AppFeedback {
  const AppFeedback._();

  static void show(
    BuildContext context,
    String message, {
    required AppFeedbackKind kind,
    Duration? duration,
    AppFeedbackAction? action,
  }) {
    targetOf(context)
        .show(message, kind: kind, duration: duration, action: action);
  }

  /// Captures the root feedback host so async callbacks need not retain a
  /// [BuildContext] across an `await`.
  static AppFeedbackTarget targetOf(BuildContext context) {
    final element = context
        .getElementForInheritedWidgetOfExactType<_AppFeedbackScope>();
    final scope = element?.widget as _AppFeedbackScope?;
    assert(scope != null, 'AppFeedbackHost must wrap the application router.');
    return AppFeedbackTarget._(scope?.host);
  }
}

class AppFeedbackHost extends StatefulWidget {
  const AppFeedbackHost({super.key, required this.child});

  final Widget child;

  @override
  State<AppFeedbackHost> createState() => _AppFeedbackHostState();
}

class _AppFeedbackHostState extends State<AppFeedbackHost> {
  _AppFeedbackMessage? _message;
  Timer? _timer;
  int _nextId = 0;

  void show(
    String text, {
    required AppFeedbackKind kind,
    required Duration? duration,
    required AppFeedbackAction? action,
  }) {
    if (!mounted) return;
    _timer?.cancel();
    final message = _AppFeedbackMessage(
      id: ++_nextId,
      text: text,
      kind: kind,
      action: action,
    );
    setState(() => _message = message);
    _timer = Timer(
      duration ?? _durationFor(kind, hasAction: action != null),
      () => _dismiss(message.id),
    );
  }

  Duration _durationFor(AppFeedbackKind kind, {required bool hasAction}) {
    if (hasAction) return const Duration(seconds: 8);
    return switch (kind) {
      AppFeedbackKind.success => const Duration(seconds: 2),
      AppFeedbackKind.info => const Duration(seconds: 3),
      AppFeedbackKind.warning ||
      AppFeedbackKind.error => const Duration(seconds: 5),
    };
  }

  void _dismiss(int id) {
    if (!mounted || _message?.id != id) return;
    _timer?.cancel();
    setState(() => _message = null);
  }

  void _onAction(_AppFeedbackMessage message) {
    final action = message.action;
    if (action == null || _message?.id != message.id) return;
    _dismiss(message.id);
    action.onPressed();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final message = _message;
    return _AppFeedbackScope(
      host: this,
      child: Stack(
        fit: StackFit.expand,
        children: [
          widget.child,
          if (message != null)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: SafeArea(
                top: true,
                bottom: false,
                child: Padding(
                  padding: const EdgeInsets.only(top: SpacingTokens.sm),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: SpacingTokens.md,
                    ),
                    child: Center(
                      child: IgnorePointer(
                        ignoring: message.action == null,
                        child: _AppFeedbackToast(
                          key: ValueKey<int>(message.id),
                          message: message,
                          onAction: () => _onAction(message),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _AppFeedbackScope extends InheritedWidget {
  const _AppFeedbackScope({required this.host, required super.child});

  final _AppFeedbackHostState host;

  @override
  bool updateShouldNotify(_AppFeedbackScope oldWidget) => false;
}

class _AppFeedbackMessage {
  const _AppFeedbackMessage({
    required this.id,
    required this.text,
    required this.kind,
    required this.action,
  });

  final int id;
  final String text;
  final AppFeedbackKind kind;
  final AppFeedbackAction? action;
}

class _AppFeedbackToast extends StatelessWidget {
  const _AppFeedbackToast({
    super.key,
    required this.message,
    required this.onAction,
  });

  final _AppFeedbackMessage message;
  final VoidCallback onAction;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final accent = switch (message.kind) {
      AppFeedbackKind.success => theme.semantic.success,
      AppFeedbackKind.info => scheme.primary,
      AppFeedbackKind.warning => theme.semantic.caution,
      AppFeedbackKind.error => scheme.error,
    };
    final icon = switch (message.kind) {
      AppFeedbackKind.success => Icons.check_circle_outline,
      AppFeedbackKind.info => Icons.info_outline,
      AppFeedbackKind.warning => Icons.warning_amber_outlined,
      AppFeedbackKind.error => Icons.error_outline,
    };

    return ColoredCard(
      key: const ValueKey<String>('app-feedback-toast'),
      color: scheme.surface,
      backgroundOpacity: 1,
      paperSurface: false,
      border: Border.all(color: accent.withValues(alpha: .55)),
      borderRadius: BorderRadius.circular(SpacingTokens.radiusPill),
      padding: const EdgeInsets.symmetric(
        horizontal: SpacingTokens.md,
        vertical: SpacingTokens.xs,
      ),
      onTap: message.action == null ? null : onAction,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ExcludeSemantics(
            child: Icon(icon, color: accent, size: SpacingTokens.lg),
          ),
          const SizedBox(width: SpacingTokens.sm),
          Flexible(
            child: Semantics(
              liveRegion: true,
              child: Text(
                message.text,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurface,
                ),
              ),
            ),
          ),
          if (message.action case final action?) ...[
            const SizedBox(width: SpacingTokens.md),
            Text(
              action.label,
              style: theme.textTheme.labelLarge?.copyWith(color: accent),
            ),
          ],
        ],
      ),
    );
  }
}
