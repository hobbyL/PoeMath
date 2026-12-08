import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_animate/flutter_animate.dart';

import 'package:poemath/core/theme/design_tokens.dart';
import 'package:poemath/core/widgets/colored_card.dart';
import 'package:poemath/core/widgets/hero_starlight_painter.dart';
import 'package:poemath/core/widgets/page_animation_scope.dart';
import 'package:poemath/core/widgets/playful_hero_painter.dart';
import 'package:poemath/core/widgets/theme_character_art.dart';

enum AnimatedHeroStyle { aurora, starlight }

/// 页面顶部的主题色背景；深色主题使用深底，避免整片浅色刺眼。
@immutable
class AnimatedHeroColors {
  factory AnimatedHeroColors(
    ThemeData theme, {
    AnimatedHeroStyle style = AnimatedHeroStyle.aurora,
  }) {
    final dark = theme.brightness == Brightness.dark;
    final starlight = style == AnimatedHeroStyle.starlight;
    final scheme = theme.colorScheme;
    if (theme.appearance.ink) {
      return AnimatedHeroColors._(
        foreground: scheme.onSurface,
        base: theme.scaffoldBackgroundColor,
        depth: scheme.surfaceContainerHigh,
        glow: scheme.surface,
      );
    }
    if (theme.appearance.space) {
      return AnimatedHeroColors._(
        foreground: scheme.onSurface,
        base: dark ? ColorTokens.spaceNight : ColorTokens.spacePage,
        depth: dark ? ColorTokens.spaceNightRaised : ColorTokens.spaceRaised,
        glow: dark
            ? ColorTokens.spaceSecondaryLight
            : scheme.secondaryContainer,
      );
    }
    if (theme.appearance.playful) {
      return AnimatedHeroColors._(
        foreground: scheme.onSurface,
        base: dark
            ? scheme.surface
            : Color.alphaBlend(
                scheme.primary.withValues(alpha: .06),
                scheme.surface,
              ),
        depth: dark ? theme.scaffoldBackgroundColor : scheme.primaryContainer,
        glow: scheme.tertiaryContainer,
      );
    }
    final accent = starlight
        ? Color.lerp(scheme.primary, scheme.tertiary, .18)!
        : scheme.primary;
    final shade = dark && !starlight ? scheme.surface : scheme.shadow;
    return AnimatedHeroColors._(
      foreground: dark ? scheme.onSurface : scheme.onPrimary,
      base: Color.lerp(
        accent,
        shade,
        starlight ? (dark ? .78 : .66) : (dark ? .9 : .14),
      )!,
      depth: Color.lerp(
        accent,
        shade,
        starlight ? (dark ? .92 : .86) : (dark ? .96 : .38),
      )!,
      glow: starlight
          ? Color.lerp(scheme.tertiaryContainer, scheme.tertiary, .35)!
          : scheme.tertiary,
    );
  }

  const AnimatedHeroColors._({
    required this.foreground,
    required this.base,
    required this.depth,
    required this.glow,
  });

  final Color foreground;
  final Color base;
  final Color depth;
  final Color glow;
}

/// 背景随滚动视差、下拉放大，前景保持原字号和命中区大小。
/// 可选择水波流光或星光轨道；与提醒按钮共用时钟，不可见或后台时停止。
class AnimatedHeroHeader extends StatefulWidget {
  const AnimatedHeroHeader({
    super.key,
    required this.scrollController,
    required this.child,
    this.animate = true,
    this.style = AnimatedHeroStyle.aurora,
    this.backgroundKey = const ValueKey('animated-hero-background'),
    this.contentPadding = const EdgeInsets.all(SpacingTokens.lg),
  });

  final ScrollController scrollController;
  final Widget child;
  final bool animate;
  final AnimatedHeroStyle style;
  final Key backgroundKey;
  final EdgeInsetsGeometry contentPadding;

  @override
  State<AnimatedHeroHeader> createState() => _AnimatedHeroHeaderState();
}

class _AnimatedHeroHeaderState extends State<AnimatedHeroHeader>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final _motion = AnimationController(
    vsync: this,
    duration: _motionDuration,
  );
  Duration get _motionDuration => widget.style == AnimatedHeroStyle.starlight
      ? const Duration(seconds: 16)
      : const Duration(seconds: 6);
  AppLifecycleState? _lifecycle;
  double _headerHeight = 0;
  bool _allowed = false;
  bool _currentRoute = true;
  bool _active = false;

  @override
  void initState() {
    super.initState();
    _lifecycle = WidgetsBinding.instance.lifecycleState;
    WidgetsBinding.instance.addObserver(this);
    widget.scrollController.addListener(_refreshMotion);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final media = MediaQuery.of(context);
    _allowed = !media.disableAnimations && TickerMode.valuesOf(context).enabled;
    _currentRoute = ModalRoute.of(context)?.isCurrent ?? true;
    _refreshMotion();
  }

  @override
  void didUpdateWidget(AnimatedHeroHeader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.scrollController != widget.scrollController) {
      oldWidget.scrollController.removeListener(_refreshMotion);
      widget.scrollController.addListener(_refreshMotion);
    }
    if (oldWidget.style != widget.style) {
      _motion.duration = _motionDuration;
      if (_active) _motion.repeat();
    }
    _refreshMotion();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _lifecycle = state;
    _refreshMotion();
  }

  void _refreshMotion() {
    final scroll = widget.scrollController;
    final active =
        widget.animate &&
        _allowed &&
        _currentRoute &&
        (_lifecycle == null || _lifecycle == AppLifecycleState.resumed) &&
        scroll.hasClients &&
        scroll.offset < _headerHeight;
    if (_active == active) return;
    setState(() => _active = active);
    if (active) {
      _motion.repeat();
    } else {
      _motion.stop();
    }
  }

  void _updateHeight(double height) {
    if (_headerHeight == height) return;
    _headerHeight = height;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _refreshMotion();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.scrollController.removeListener(_refreshMotion);
    _motion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final theme = Theme.of(context);
    final colors = AnimatedHeroColors(theme, style: widget.style);
    // 背景已绘制到屏幕顶边，系统栏只保留图标，不能叠加底色或对比度遮罩。
    final overlayStyle =
        (colors.foreground.computeLuminance() > .5
                ? SystemUiOverlayStyle.light
                : SystemUiOverlayStyle.dark)
            .copyWith(
              statusBarColor: Colors.transparent,
              systemStatusBarContrastEnforced: false,
            );
    // 辅助导航并不表示用户要求减少动态效果，两种系统偏好不能混用。
    final reduceMotion = media.disableAnimations;
    // 顶部是独立的动态区域，按产品约定直接展示动效；
    // 局部覆盖仅作用于本卡片，不受页面转场/入场开关影响。
    return PageAnimationScope(
      enabled: _allowed,
      child: _HeroMotion(
        animation: _motion,
        active: _active,
        child: Builder(
          builder: (context) => Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned.fill(
                child: ExcludeSemantics(
                  child: IgnorePointer(
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        _updateHeight(constraints.maxHeight);
                        return AnimatedBuilder(
                          animation: widget.scrollController,
                          builder: (context, _) {
                            final scrollController = widget.scrollController;
                            final offset =
                                scrollController.hasClients && !reduceMotion
                                ? scrollController.offset
                                : 0.0;
                            final stretch = math.max(0.0, -offset);
                            final height = constraints.maxHeight;
                            // 首页插画锚定右侧操作区，给按钮及呼吸动效留出空间。
                            final actionInset =
                                widget.style == AnimatedHeroStyle.aurora
                                ? SpacingTokens.lg +
                                      SpacingTokens.xxl * 2 +
                                      SpacingTokens.md +
                                      SpacingTokens.xxl *
                                          math.max(
                                            0,
                                            media.textScaler.scale(16) / 16 - 1,
                                          )
                                : 0.0;
                            // 底边锚定：下拉造成的整体下移由纵向放大抵消；
                            // 横向保持插画位置，避免它进入前景文字区域。
                            return Transform.translate(
                              offset: Offset(
                                0,
                                offset.clamp(0.0, height) * .65,
                              ),
                              child: Transform.scale(
                                scaleX: 1,
                                scaleY: 1 + stretch / height,
                                alignment: Alignment.bottomCenter,
                                child: AnnotatedRegion<SystemUiOverlayStyle>(
                                  value: overlayStyle,
                                  child: RepaintBoundary(
                                    key: widget.backgroundKey,
                                    child: ColoredCard(
                                      gradient: LinearGradient(
                                        begin: Alignment.topLeft,
                                        end: Alignment.bottomRight,
                                        colors: [colors.base, colors.depth],
                                      ),
                                      borderRadius: BorderRadius.zero,
                                      padding: EdgeInsets.zero,
                                      child: Stack(
                                        fit: StackFit.expand,
                                        children: [
                                          CustomPaint(
                                                painter:
                                                    theme.appearance.playful
                                                    ? PlayfulHeroPainter(
                                                        space: theme
                                                            .appearance
                                                            .space,
                                                        base: colors.base,
                                                        depth: colors.depth,
                                                        foreground:
                                                            colors.foreground,
                                                        motion: _motion,
                                                      )
                                                    : !theme.appearance.ink &&
                                                          widget.style ==
                                                              AnimatedHeroStyle
                                                                  .starlight
                                                    ? HeroStarlightPainter(
                                                        base: colors.base,
                                                        depth: colors.depth,
                                                        foreground:
                                                            colors.foreground,
                                                        glow: colors.glow,
                                                        motion: _motion,
                                                        pull:
                                                            stretch /
                                                            (height + stretch),
                                                      )
                                                    : _HeroAuroraPainter(
                                                        base: colors.base,
                                                        depth: colors.depth,
                                                        foreground:
                                                            colors.foreground,
                                                        glow: colors.glow,
                                                        motion: _motion,
                                                        pull:
                                                            stretch /
                                                            (height + stretch),
                                                        ink: theme
                                                            .appearance
                                                            .ink,
                                                      ),
                                              )
                                              .animatePage(context)
                                              .fadeIn(
                                                duration: const Duration(
                                                  milliseconds: 300,
                                                ),
                                              ),
                                          if (theme.appearance.playful)
                                            Positioned(
                                              top: 0,
                                              bottom: 0,
                                              left: media.padding.left,
                                              right:
                                                  media.padding.right +
                                                  (actionInset == 0
                                                      ? SpacingTokens.md
                                                      : actionInset),
                                              child: Align(
                                                alignment:
                                                    Alignment.centerRight,
                                                child: Opacity(
                                                  opacity:
                                                      theme.appearance.storybook
                                                      ? (theme.brightness ==
                                                                Brightness.dark
                                                            ? .56
                                                            : .92)
                                                      : (theme.brightness ==
                                                                Brightness.dark
                                                            ? .55
                                                            : .9),
                                                  child: ThemeCharacterArt(
                                                    key: const ValueKey(
                                                      'hero-theme-illustration',
                                                    ),
                                                    size: math.min(
                                                      height,
                                                      SpacingTokens.xxl * 3,
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            )
                                          else if (theme.appearance.pine)
                                            _PineLandscape(
                                              image: theme.appearance.heroImage,
                                              ink: colors.foreground,
                                              paper: colors.base,
                                              actionInset: actionInset,
                                              dark:
                                                  theme.brightness ==
                                                  Brightness.dark,
                                            )
                                          else
                                            _OchreLandscape(
                                              image: theme.appearance.heroImage,
                                              paper: colors.base,
                                              dark:
                                                  theme.brightness ==
                                                  Brightness.dark,
                                            ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            );
                          },
                        );
                      },
                    ),
                  ),
                ),
              ),
              AnimatedBuilder(
                animation: widget.scrollController,
                builder: (context, child) {
                  final scroll = widget.scrollController;
                  // 背景每增高一段，安全内容区的中心下移半段。
                  // 抵消一半滚动位移，让前景随拉伸居中；上滑正常滚动。
                  final correction = scroll.hasClients && !reduceMotion
                      ? math.min(0.0, scroll.offset) / 2
                      : 0.0;
                  return Transform.translate(
                    offset: Offset(0, correction),
                    child: child,
                  );
                },
                child: SafeArea(
                  bottom: false,
                  child: Padding(
                    padding: widget.contentPadding,
                    child: RepaintBoundary(child: widget.child)
                        .animatePage(context)
                        .fadeIn(duration: const Duration(milliseconds: 300))
                        .slideY(
                          begin: .12,
                          end: 0,
                          duration: const Duration(milliseconds: 300),
                          curve: Curves.easeOutCubic,
                        ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 仅启停时通知前景，逐帧绘制交给背景和按钮各自的重绘边界。
class _HeroMotion extends InheritedWidget {
  const _HeroMotion({
    required this.animation,
    required this.active,
    required super.child,
  });

  final Animation<double> animation;
  final bool active;

  @override
  bool updateShouldNotify(_HeroMotion oldWidget) =>
      oldWidget.animation != animation || oldWidget.active != active;
}

/// 椭圆光轨以真实头像为中心，随前景移动，与背景共用启停时钟。
class HeroAvatarHalo extends StatelessWidget {
  const HeroAvatarHalo({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final motion = context.dependOnInheritedWidgetOfExactType<_HeroMotion>()!;
    final padding = EdgeInsets.symmetric(
      horizontal: MediaQuery.orientationOf(context) == Orientation.landscape
          ? 0
          : SpacingTokens.lg,
      vertical: SpacingTokens.xs,
    );
    if (Theme.of(context).appearance.storybook ||
        Theme.of(context).appearance.ink) {
      return Padding(padding: padding, child: child);
    }
    final colors = AnimatedHeroColors(
      Theme.of(context),
      style: AnimatedHeroStyle.starlight,
    );
    return Stack(
      clipBehavior: Clip.none,
      alignment: Alignment.center,
      children: [
        Positioned.fill(
          child: ExcludeSemantics(
            child: IgnorePointer(
              child: OverflowBox(
                minWidth: MediaQuery.sizeOf(context).width,
                maxWidth: MediaQuery.sizeOf(context).width,
                minHeight: SpacingTokens.xxl * 5,
                maxHeight: SpacingTokens.xxl * 5,
                child: RepaintBoundary(
                  key: const ValueKey('hero-avatar-orbits'),
                  child: CustomPaint(
                    painter: HeroAvatarHaloPainter(
                      base: colors.base,
                      foreground: colors.foreground,
                      glow: colors.glow,
                      motion: motion.animation,
                    ),
                    child: const SizedBox.expand(),
                  ),
                ),
              ),
            ),
          ),
        ),
        Padding(padding: padding, child: child),
      ],
    );
  }
}

/// 徽章配色与有上限的装饰强度；业务门槛由使用方解析。
@immutable
class HeroTagStyle {
  const HeroTagStyle({
    required this.accent,
    required this.secondaryAccent,
    this.emphasis = 0,
    this.trailCount = 1,
    this.sparkleCount = 0,
  }) : assert(emphasis >= 0 && emphasis <= 1),
       assert(trailCount >= 1 && trailCount <= 2),
       assert(sparkleCount >= 0 && sparkleCount <= 4);

  final Color accent;
  final Color secondaryAccent;
  final double emphasis;
  final int trailCount;
  final int sparkleCount;
}

/// 星空区域的信息徽章；流光只重绘边缘，与顶部背景共用动画时钟。
class HeroStatusTag extends StatelessWidget {
  const HeroStatusTag({
    super.key,
    required this.label,
    required this.icon,
    required this.style,
    this.phaseOffset = 0,
  });

  final String label;
  final IconData icon;
  final HeroTagStyle style;
  final double phaseOffset;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = AnimatedHeroColors(
      theme,
      style: AnimatedHeroStyle.starlight,
    );
    final motion = context.dependOnInheritedWidgetOfExactType<_HeroMotion>()!;
    if (theme.appearance.ink) {
      final stars = icon == Icons.star_rounded;
      final accent = Color.lerp(
        stars ? theme.colorScheme.secondary : theme.colorScheme.primary,
        stars ? theme.colorScheme.primary : theme.colorScheme.secondary,
        style.emphasis,
      )!;
      return RepaintBoundary(
        child: ColoredCard(
          color: accent,
          backgroundOpacity: .06,
          boxShadow: const [],
          borderRadius: BorderRadius.circular(SpacingTokens.radiusCompact),
          padding: const EdgeInsets.symmetric(
            horizontal: SpacingTokens.sm + SpacingTokens.xs,
            vertical: SpacingTokens.sm,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ExcludeSemantics(
                child: Icon(icon, size: SpacingTokens.md, color: accent),
              ),
              const SizedBox(width: SpacingTokens.xs),
              Flexible(
                child: Text(
                  label,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.labelMedium?.copyWith(color: accent),
                ),
              ),
            ],
          ),
        ),
      );
    }
    final decoration = theme.appearance.playful
        ? HeroTagStyle(
            accent: Color.lerp(
              theme.appearance.space
                  ? ColorTokens.spacePrimaryLight
                  : theme.colorScheme.primary,
              theme.appearance.space
                  ? ColorTokens.spaceTertiaryLight
                  : theme.colorScheme.tertiary,
              style.emphasis,
            )!,
            secondaryAccent: theme.appearance.space
                ? ColorTokens.spaceSecondaryLight
                : theme.colorScheme.secondary,
            emphasis: style.emphasis,
            trailCount: style.trailCount,
            sparkleCount: style.sparkleCount,
          )
        : style;
    return RepaintBoundary(
      child: CustomPaint(
        foregroundPainter: theme.appearance.storybook
            ? null
            : _HeroTagEdgePainter(
                style: decoration,
                foreground: colors.foreground,
                motion: motion.animation,
                phaseOffset: phaseOffset,
              ),
        child: ColoredCard(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [
              Color.lerp(colors.depth, decoration.accent, .24)!,
              Color.lerp(colors.depth, decoration.secondaryAccent, .08)!,
            ],
          ),
          borderRadius: BorderRadius.circular(SpacingTokens.radiusPill),
          padding: const EdgeInsets.symmetric(
            horizontal: SpacingTokens.sm + SpacingTokens.xs,
            vertical: SpacingTokens.sm,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ExcludeSemantics(
                child: Icon(
                  icon,
                  size: SpacingTokens.md,
                  color: decoration.accent,
                ),
              ),
              const SizedBox(width: SpacingTokens.xs),
              Flexible(
                child: Text(
                  label,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: colors.foreground,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 光线和星芒沿胶囊边缘移动，不扫过文字，也不改变标签几何尺寸。
class _HeroTagEdgePainter extends CustomPainter {
  _HeroTagEdgePainter({
    required this.style,
    required this.foreground,
    required this.motion,
    required this.phaseOffset,
  }) : super(repaint: motion);

  final HeroTagStyle style;
  final Color foreground;
  final Animation<double> motion;
  final double phaseOffset;
  Size? _size;
  ui.PathMetric? _edge;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = (Offset.zero & size).deflate(1);
    final rim = RRect.fromRectAndRadius(rect, Radius.circular(rect.height / 2));
    if (_size != size) {
      _size = size;
      _edge = (Path()..addRRect(rim)).computeMetrics().first;
    }
    final edge = _edge!;
    final phase = (motion.value * 4 + phaseOffset) % 1;
    final accent = style.accent;
    final secondaryAccent = style.secondaryAccent;
    canvas.drawRRect(
      rim,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1 + style.emphasis * .4
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            accent.withValues(alpha: .6 + style.emphasis * .2),
            secondaryAccent.withValues(alpha: .2),
            accent.withValues(alpha: .4 + style.emphasis * .2),
          ],
        ).createShader(rect),
    );

    if (style.emphasis >= .8) {
      canvas.drawRRect(
        rim.deflate(SpacingTokens.xs / 2),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = .6
          ..color = secondaryAccent.withValues(alpha: .28),
      );
    }

    // 最高两束短光尾；高阶的第二束更柔和，亮光始终留在胶囊边缘。
    final tailLength = .14 + .07 * style.emphasis;
    for (var trail = 0; trail < style.trailCount; trail++) {
      final offset = phase + trail / style.trailCount;
      final opacity = trail == 0 ? 1.0 : .65;
      for (var step = 0; step < 12; step++) {
        final start = ((offset + step * tailLength / 12) % 1) * edge.length;
        final end = math.min(
          edge.length,
          start + edge.length * tailLength / 10,
        );
        final segment = edge.extractPath(start, end);
        final strength = (step + 1) / 12;
        final light = Color.lerp(secondaryAccent, foreground, strength * .8)!;
        canvas.drawPath(
          segment,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 3 + 2 * style.emphasis
            ..color = accent.withValues(
              alpha: strength * (.2 + .18 * style.emphasis) * opacity,
            )
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2),
        );
        canvas.drawPath(
          segment,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.2 + .4 * style.emphasis
            ..strokeCap = StrokeCap.round
            ..color = light.withValues(alpha: strength * .95 * opacity),
        );
      }
      final head = edge.getTangentForOffset(
        ((offset + tailLength) % 1) * edge.length,
      )!;
      final pulse = .75 + .25 * math.sin(offset * math.pi * 2).abs();
      _paintSparkle(
        canvas,
        head.position,
        SpacingTokens.xs * pulse * (.8 + .2 * style.emphasis),
        foreground.withValues(alpha: .85 * opacity),
      );
    }

    // 里程碑星芒固定在边缘错峰闪烁，不随着累计值无限增加。
    const positions = [.08, .36, .6, .86];
    for (var i = 0; i < style.sparkleCount; i++) {
      final point = edge.getTangentForOffset(positions[i] * edge.length)!;
      final pulse = (1 + math.sin((phase + i * .27) * math.pi * 2)) / 2;
      final reach = SpacingTokens.xs * (.5 + .35 * pulse);
      canvas.drawCircle(
        point.position,
        reach,
        Paint()
          ..color = accent.withValues(alpha: .18 + pulse * .2)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 2),
      );
      _paintSparkle(
        canvas,
        point.position,
        reach,
        Color.lerp(accent, foreground, .65)!.withValues(alpha: .5 + pulse * .4),
      );
    }
  }

  void _paintSparkle(Canvas canvas, Offset point, double reach, Color color) {
    final sparkle = Path()
      ..moveTo(point.dx, point.dy - reach)
      ..quadraticBezierTo(point.dx, point.dy, point.dx + reach, point.dy)
      ..quadraticBezierTo(point.dx, point.dy, point.dx, point.dy + reach)
      ..quadraticBezierTo(point.dx, point.dy, point.dx - reach, point.dy)
      ..quadraticBezierTo(point.dx, point.dy, point.dx, point.dy - reach)
      ..close();
    canvas.drawPath(sparkle, Paint()..color = color);
  }

  @override
  bool shouldRepaint(_HeroTagEdgePainter oldDelegate) =>
      oldDelegate.style != style ||
      oldDelegate.foreground != foreground ||
      oldDelegate.motion != motion ||
      oldDelegate.phaseOffset != phaseOffset;
}

/// 每六秒轻呼吸一次，间隔四秒；与背景一起启停。
class HeroActionReminder extends StatelessWidget {
  const HeroActionReminder({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final color = AnimatedHeroColors(Theme.of(context)).foreground;
    final motion = context.dependOnInheritedWidgetOfExactType<_HeroMotion>()!;
    return RepaintBoundary(
      child: AnimatedBuilder(
        animation: motion.animation,
        child: child,
        builder: (context, child) {
          final progress = motion.animation.value;
          final pulse = motion.active && progress < 1 / 3
              ? (1 - math.cos(progress * math.pi * 6)) / 2
              : 0.0;
          return Transform.scale(
            scale: 1 + pulse * .06,
            child: ColoredCard(
              color: color,
              backgroundOpacity: 0,
              padding: EdgeInsets.zero,
              borderRadius: BorderRadius.circular(SpacingTokens.radiusPill),
              boxShadow: pulse == 0
                  ? null
                  : [
                      BoxShadow(
                        color: color.withValues(alpha: .34 * pulse),
                        blurRadius: SpacingTokens.md * pulse,
                        spreadRadius: SpacingTokens.xs * pulse,
                      ),
                    ],
              child: child!,
            ),
          );
        },
      ),
    );
  }
}

/// 连续变形的色雾与水波亮纹；网格渐变自然柔化边缘，无需离屏模糊。
class _HeroAuroraPainter extends CustomPainter {
  _HeroAuroraPainter({
    required this.base,
    required this.depth,
    required this.foreground,
    required this.glow,
    required this.pull,
    required this.motion,
    this.ink = false,
  }) : super(repaint: motion);

  final Color base;
  final Color depth;
  final Color foreground;
  final Color glow;
  final double pull;
  final Animation<double> motion;
  final bool ink;
  static const _minimumContrast = 6.5;

  // 背景很矮，固定网格足以平滑插值；复用缓冲区，避免逐帧创建点列表。
  static const _columns = 40;
  static const _rows = 20;
  static const _vertexCount = (_columns + 1) * (_rows + 1);
  static final _indices = Uint16List.fromList([
    for (var row = 0; row < _rows; row++)
      for (var column = 0; column < _columns; column++) ...[
        row * (_columns + 1) + column,
        (row + 1) * (_columns + 1) + column,
        row * (_columns + 1) + column + 1,
        row * (_columns + 1) + column + 1,
        (row + 1) * (_columns + 1) + column,
        (row + 1) * (_columns + 1) + column + 1,
      ],
  ]);
  final _positions = Float32List(_vertexCount * 2);
  final _colors = Int32List(_vertexCount);
  Size? _meshSize;

  late final _mist = _readable(Color.lerp(base, glow, ink ? .35 : .65)!);
  late final _crest = _readable(
    ink ? Color.lerp(base, depth, .35)! : Color.lerp(base, foreground, .3)!,
  );

  // 在调色时留足余量，色雾与亮纹交融也不会把文字下方叠成浅色。
  Color _readable(Color candidate) {
    final front = foreground.computeLuminance();
    double contrast(Color color) {
      final back = color.computeLuminance();
      return (math.max(front, back) + .05) / (math.min(front, back) + .05);
    }

    if (contrast(candidate) >= _minimumContrast) return candidate;
    var low = 0.0;
    var high = 1.0;
    for (var step = 0; step < 12; step++) {
      final mix = (low + high) / 2;
      if (contrast(Color.lerp(depth, candidate, mix)!) >= _minimumContrast) {
        low = mix;
      } else {
        high = mix;
      }
    }
    return Color.lerp(depth, candidate, low)!;
  }

  double _wave(double x, double phase) =>
      .64 +
      math.sin(x * math.pi * 1.6 - phase) * .18 +
      math.sin(x * math.pi * 3.4 + phase) * .09 -
      pull * .1;

  double _softPeak(double distance) {
    final falloff = 1 + distance * distance;
    return 1 / (falloff * falloff);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final phase = motion.value * math.pi * 2;
    if (_meshSize != size) {
      _meshSize = size;
      for (var row = 0; row <= _rows; row++) {
        for (var column = 0; column <= _columns; column++) {
          final vertex = row * (_columns + 1) + column;
          _positions[vertex * 2] = column / _columns * w;
          _positions[vertex * 2 + 1] = row / _rows * h;
        }
      }
    }

    for (var column = 0; column <= _columns; column++) {
      final x = column / _columns;
      final wave = _wave(x, phase);
      final undertow = .45 + math.cos(x * math.pi * 1.4 + phase) * .3;
      final sweep = .48 + .52 * math.pow(math.cos(x * math.pi - phase), 2);
      final focus = .58 + .42 * Curves.easeInOut.transform(x);
      for (var row = 0; row <= _rows; row++) {
        final y = row / _rows;
        final field = _softPeak((y - undertow) / .42) * focus;
        final foam = _softPeak((y - wave) / .16) * focus * sweep;
        final ground = Color.lerp(base, depth, .3 + x * .4 + y * .2)!;
        final mist = Color.lerp(ground, _mist, field * .8)!;
        _colors[row * (_columns + 1) + column] = Color.lerp(
          mist,
          _crest,
          foam * .9,
        )!.toARGB32();
      }
    }
    final mesh = ui.Vertices.raw(
      ui.VertexMode.triangles,
      _positions,
      colors: _colors,
      indices: _indices,
    );
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.drawVertices(mesh, BlendMode.dst, Paint());
    mesh.dispose();

    // 亮纹铺满整个背景，左侧也保留清晰的线条，右端柔和淡出。
    for (var line = 0; line < (ink ? 0 : 3); line++) {
      final path = Path();
      for (var sample = 0; sample <= 64; sample++) {
        final x = sample / 64;
        final y = _wave(x, phase + line * .2) + line * .05;
        if (sample == 0) {
          path.moveTo(x * w, y * h);
        } else {
          path.lineTo(x * w, y * h);
        }
      }
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = .8
          ..shader = LinearGradient(
            colors: [
              _crest.withValues(alpha: .45 - line * .1),
              _crest.withValues(alpha: .65 - line * .15),
              _crest.withValues(alpha: .6 - line * .15),
              _crest.withValues(alpha: .18 - line * .05),
            ],
            stops: const [0, .28, .7, 1],
          ).createShader(Offset.zero & size),
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_HeroAuroraPainter oldDelegate) =>
      oldDelegate.base != base ||
      oldDelegate.depth != depth ||
      oldDelegate.foreground != foreground ||
      oldDelegate.glow != glow ||
      oldDelegate.pull != pull ||
      oldDelegate.ink != ink ||
      oldDelegate.motion != motion;
}

/// 浅绛淡彩保留矿物色，书画在纸边自然淡出，不染成单色横幅。
class _OchreLandscape extends StatelessWidget {
  const _OchreLandscape({
    required this.image,
    required this.paper,
    required this.dark,
  });

  final String image;
  final Color paper;
  final bool dark;

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: Stack(
      fit: StackFit.expand,
      children: [
        ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (bounds) => const LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Colors.white, Colors.white, Colors.transparent],
            stops: [0, .68, 1],
          ).createShader(bounds),
          child: Image.asset(
            image,
            fit: BoxFit.cover,
            alignment: Alignment.centerRight,
            cacheWidth: 1280,
            opacity: AlwaysStoppedAnimation(dark ? .13 : .38),
            excludeFromSemantics: true,
          ),
        ),
        Align(
          alignment: Alignment.bottomCenter,
          child: SizedBox(
            height: SpacingTokens.xxl,
            width: double.infinity,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [paper.withValues(alpha: 0), paper],
                ),
              ),
            ),
          ),
        ),
      ],
    ),
  );
}

/// 山水沿纸面铺开，底部锚定保留亭子与近岸；纸边淡出衔接正文。
class _PineLandscape extends StatelessWidget {
  const _PineLandscape({
    required this.image,
    required this.ink,
    required this.paper,
    required this.actionInset,
    required this.dark,
  });

  final String image;
  final Color ink;
  final Color paper;
  final double actionInset;
  final bool dark;

  @override
  Widget build(BuildContext context) {
    final landscape =
        MediaQuery.orientationOf(context) == Orientation.landscape;
    final art = Image.asset(
      image,
      fit: landscape ? BoxFit.contain : BoxFit.cover,
      alignment: Alignment.bottomRight,
      cacheWidth: 960,
      color: ink,
      opacity: AlwaysStoppedAnimation(dark ? .14 : .32),
      excludeFromSemantics: true,
    );
    return RepaintBoundary(
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned.fill(
            right: landscape
                ? actionInset + MediaQuery.paddingOf(context).right
                : 0,
            // 横屏山水在操作区前收笔，淡出图片右缘而不遮住背景。
            child: landscape
                ? ShaderMask(
                    blendMode: BlendMode.dstIn,
                    shaderCallback: (bounds) => const LinearGradient(
                      colors: [Colors.white, Colors.white, Colors.transparent],
                      stops: [0, .92, 1],
                    ).createShader(bounds),
                    child: art,
                  )
                : art,
          ),
          // 水墨在纸边淡出，避免页头成为一个独立的实色横幅。
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [paper.withValues(alpha: 0), paper],
                stops: const [.72, 1],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
