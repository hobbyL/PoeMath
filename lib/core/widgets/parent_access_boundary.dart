import 'dart:async';

import 'package:poemath/core/widgets/app_feedback.dart';
import 'package:poemath/core/widgets/app_scaffold.dart';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:poemath/core/routing/app_routes.dart';
import 'package:poemath/core/services/parent_access_service.dart';
import 'package:poemath/core/theme/design_tokens.dart';

/// 弹窗、文件选择或排队写入后重新校验，不重复弹出解锁提示。
void assertParentAccess(BuildContext context, {ParentAccessService? service}) {
  if (!context.mounted || ModalRoute.of(context)?.isCurrent == false) {
    throw const ParentAccessDenied();
  }
  (service ?? ParentAccessService.instance).assertAllowed();
}

Future<bool> ensureParentAccess(
  BuildContext context, {
  ParentAccessService? service,
}) async =>
    await _ensureParentAccess(context, service: service) ==
    _ParentAccessResult.allowed;

enum _ParentAccessResult { allowed, cancelled, denied }

/// 单次操作始终弹出 PIN 验证，不能借用另一请求或已解锁的家长会话。
Future<ParentActionAuthorization?> confirmParentAction(
  BuildContext context, {
  required String title,
  required String message,
  required String action,
}) async {
  if (!_isCurrentPage(context)) return null;
  final access = ParentAccessService.instance;
  access.observeLifecycle();
  try {
    await access.initialize();
  } on Object {
    if (context.mounted) _showStorageError(context);
    return null;
  }
  if (!context.mounted || !_isCurrentPage(context)) return null;
  if (!access.enabled) {
    if (access.canSetPin) await _openParentSetup(context);
    return null;
  }
  final result = await showDialog<ParentActionAuthorization>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _ParentUnlockDialog(
      access,
      confirmation: (title: title, message: message, action: action),
    ),
  );
  return context.mounted && _isCurrentPage(context) ? result : null;
}

Future<_ParentAccessResult> _ensureParentAccess(
  BuildContext context, {
  ParentAccessService? service,
}) async {
  final access = service ?? ParentAccessService.instance;
  if (!context.mounted || !_isCurrentPage(context)) {
    return _ParentAccessResult.denied;
  }
  final route = ModalRoute.of(context);
  final pending = _requests[access];
  if (pending != null &&
      pending.context.mounted &&
      identical(route, pending.route)) {
    final result = await pending.done.future;
    if (!context.mounted || !_isCurrentPage(context)) {
      return _ParentAccessResult.denied;
    }
    if (result == _ParentAccessResult.allowed && !access.isUnlocked) {
      return _ParentAccessResult.denied;
    }
    return result;
  }
  final request = _ParentAccessRequest(route, context);
  _requests[access] = request;
  var result = _ParentAccessResult.denied;
  try {
    result = await _requestParentAccess(context, access);
    return result;
  } on Object {
    if (context.mounted) _showStorageError(context);
    return _ParentAccessResult.denied;
  } finally {
    if (identical(_requests[access], request)) _requests[access] = null;
    request.done.complete(result);
  }
}

final _requests = Expando<_ParentAccessRequest>();

class _ParentAccessRequest {
  _ParentAccessRequest(this.route, this.context);
  final ModalRoute<dynamic>? route;
  final BuildContext context;
  final done = Completer<_ParentAccessResult>();
}

bool _isCurrentPage(BuildContext context) =>
    context.mounted &&
    ModalRoute.of(context)?.isCurrent != false &&
    (WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed);

void _showStorageError(BuildContext context) {
  if (!_isCurrentPage(context)) return;
  AppFeedback.show(
    context,
    '安全存储暂时无法读取，家长区保持锁定，请稍后重试',
    kind: AppFeedbackKind.error,
  );
}

Future<void> _openParentSetup(BuildContext context) async {
  if (!_isCurrentPage(context)) return;
  final router = GoRouter.maybeOf(context);
  if (router == null) {
    AppFeedback.show(
      context,
      '设置与管理需要家长密码，请先前往家长设置',
      kind: AppFeedbackKind.warning,
    );
    return;
  }
  if (router.routerDelegate.currentConfiguration.lastOrNull?.matchedLocation ==
      AppRoutes.parentProtection) {
    return;
  }
  await router.push<void>(AppRoutes.parentProtection, extra: true);
}

Future<_ParentAccessResult> _requestParentAccess(
  BuildContext context,
  ParentAccessService access,
) async {
  access.observeLifecycle();
  // 当前会话已经验证过 PIN，跨页复用这次授权；有效期与生命周期计时由服务检查。
  if (access.isUnlocked) return _ParentAccessResult.allowed;
  await access.initialize();
  if (!context.mounted || !_isCurrentPage(context)) {
    return _ParentAccessResult.denied;
  }
  if (access.needsResetNotice) {
    AppFeedback.show(
      context,
      '此设备没有原家长验证记录，请重新设置家长密码',
      kind: AppFeedbackKind.warning,
    );
  }
  if (!access.enabled) {
    if (access.canSetPin) await _openParentSetup(context);
    return _ParentAccessResult.denied;
  }
  if (access.isUnlocked) return _ParentAccessResult.allowed;
  final result = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _ParentUnlockDialog(access),
  );
  if (!context.mounted || !_isCurrentPage(context)) {
    return _ParentAccessResult.denied;
  }
  if (!access.enabled && access.canSetPin) {
    await _openParentSetup(context);
    return _ParentAccessResult.denied;
  }
  if (result == true && access.isUnlocked) return _ParentAccessResult.allowed;
  return result == false
      ? _ParentAccessResult.cancelled
      : _ParentAccessResult.denied;
}

class _ParentUnlockDialog extends StatefulWidget {
  const _ParentUnlockDialog(this.service, {this.confirmation});
  final ParentAccessService service;
  final ({String title, String message, String action})? confirmation;
  @override
  State<_ParentUnlockDialog> createState() => _ParentUnlockDialogState();
}

class _ParentUnlockDialogState extends State<_ParentUnlockDialog> {
  final _input = TextEditingController();
  bool _recovery = false;
  bool _busy = false;
  String? _error;
  Future<void> _unlock() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (widget.confirmation != null) {
        final authorization = await widget.service.authorizeOnce(
          _input.text.trim(),
          isCurrent: () => mounted && _isCurrentPage(context),
        );
        if (!mounted || !_isCurrentPage(context)) return;
        if (authorization == null) {
          setState(() => _error = 'PIN 不正确或验证已失效');
        } else {
          Navigator.pop(context, authorization);
        }
        return;
      }
      final success = await widget.service.authenticate(
        _input.text.trim(),
        recovery: _recovery,
        isCurrent: () => _isCurrentPage(context),
      );
      // 锁定可先关闭此弹窗；晚到的验证只能关闭自己的当前路由。
      if (!mounted || !_isCurrentPage(context)) return;
      if (success) {
        Navigator.pop(context, true);
        return;
      }
      setState(() => _error = _recovery ? '恢复码不正确' : 'PIN 不正确');
    } on Object catch (error) {
      if (mounted) setState(() => _error = '$error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(
      widget.confirmation?.title ?? (_recovery ? '使用一次性恢复码' : '家长解锁'),
    ),
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.confirmation case final confirmation?) ...[
            Text(confirmation.message),
            const SizedBox(height: SpacingTokens.md),
          ],
          if (_recovery) ...[
            const Text('恢复成功后需重新设置家长密码，此恢复码随即失效。'),
            const SizedBox(height: SpacingTokens.md),
          ],
          TextField(
            controller: _input,
            autofocus: true,
            enabled: !_busy,
            obscureText: !_recovery,
            keyboardType: _recovery ? TextInputType.text : TextInputType.number,
            decoration: InputDecoration(
              labelText: _recovery ? '恢复码' : '6 位数字 PIN',
              errorText: _error,
            ),
            onSubmitted: (_) => _unlock(),
          ),
          if (widget.confirmation == null)
            TextButton(
              onPressed: _busy
                  ? null
                  : () => setState(() {
                      _recovery = !_recovery;
                      _input.clear();
                      _error = null;
                    }),
              child: Text(_recovery ? '使用 PIN' : '忘记 PIN，使用恢复码'),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: _busy
            ? null
            : () {
                if (widget.confirmation != null) {
                  Navigator.pop(context);
                } else {
                  Navigator.pop(context, false);
                }
              },
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: _busy ? null : _unlock,
        child: Text(_busy ? '验证中…' : widget.confirmation?.action ?? '解锁'),
      ),
    ],
  );
}

/// 同时用于 GoRouter 和 Navigator 管理页面，存续期间暂停授权超时。
class ParentAccessBoundary extends StatefulWidget {
  const ParentAccessBoundary({
    super.key,
    required this.child,
    this.service,
    this.allowSetup = false,
  });
  final Widget child;
  final ParentAccessService? service;

  /// 仅独立家长设置路由使用；无 PIN 时只允许建立密码。
  final bool allowSetup;
  @override
  State<ParentAccessBoundary> createState() => _ParentAccessBoundaryState();
}

class _ParentAccessBoundaryState extends State<ParentAccessBoundary> {
  static final _boundaries = <_ParentAccessBoundaryState>[];
  bool _ready = false;
  bool _requesting = false;
  bool _scheduled = false;
  bool _setupAttempted = false;
  bool _storageFailed = false;
  bool _wasUnlocked = false;
  ParentAccessService get _access =>
      widget.service ?? ParentAccessService.instance;

  bool get _canShowChild =>
      _ready &&
      !_requesting &&
      (_access.isUnlocked ||
          (widget.allowSetup && !_access.enabled && _access.canSetPin));

  bool get _mustLock =>
      !_access.isUnlocked &&
      !(widget.allowSetup && _ready && !_access.enabled && _access.canSetPin);
  @override
  void initState() {
    super.initState();
    _boundaries.add(this);
    _access.observeLifecycle();
    _wasUnlocked = _access.isUnlocked;
    _access.enterManagementPage();
    // 已验证的会话可在首帧显示子页，不重新进入安全存储读取和解锁占位页。
    _ready = _wasUnlocked;
    _access.addListener(_changed);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_ready ||
        (!widget.allowSetup && !_access.enabled && !_setupAttempted)) {
      _scheduleRequest();
    }
  }

  void _scheduleRequest() {
    if (_scheduled || _requesting) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (mounted && _isCurrentPage(context)) {
        unawaited(_requestAccess());
      }
    });
  }

  Future<void> _requestAccess() async {
    if (_requesting || !_isCurrentPage(context)) return;
    setState(() {
      _requesting = true;
      _storageFailed = false;
      if (!_access.enabled && !widget.allowSetup) _setupAttempted = true;
    });
    try {
      var result = _ParentAccessResult.denied;
      if (widget.allowSetup) {
        await _access.initialize();
        if (!mounted) return;
        _ready = true;
        if (_access.enabled && !_access.isUnlocked) {
          result = await _ensureParentAccess(context, service: _access);
        }
      } else {
        result = await _ensureParentAccess(context, service: _access);
        if (mounted) {
          _ready = true;
          _storageFailed = _access.hasStorageError;
        }
      }
      // 只有主动取消才退出家长区；后台关闭、离页和读取失败仍可重试。
      if (result == _ParentAccessResult.cancelled &&
          mounted &&
          _isCurrentPage(context) &&
          !_access.isUnlocked) {
        _leave();
      }
    } on Object {
      if (mounted) {
        _storageFailed = true;
        _showStorageError(context);
      }
    } finally {
      if (mounted) setState(() => _requesting = false);
    }
  }

  void _changed() {
    if (!mounted) return;
    final lostAccess = _wasUnlocked && !_access.isUnlocked;
    _wasUnlocked = _access.isUnlocked;
    if (_access.enabled) {
      _setupAttempted = false;
    } else if (_requesting && !widget.allowSetup) {
      _setupAttempted = true;
    }
    setState(() {});
    if (_mustLock && _boundaries.lastOrNull == this) {
      final route = ModalRoute.of(context);
      if (route?.isActive == true && route?.isCurrent == false) {
        Navigator.of(context)
            .popUntil((candidate) => identical(candidate, route));
      }
    }
    if (_ready &&
        (lostAccess ||
            (!widget.allowSetup && !_access.enabled && !_setupAttempted)) &&
        _isCurrentPage(context)) {
      _scheduleRequest();
    }
  }

  void _leave() {
    final router = GoRouter.maybeOf(context);
    if (router != null) {
      router.go(AppRoutes.profile);
    } else {
      Navigator.maybePop(context);
    }
  }

  @override
  void dispose() {
    _boundaries.remove(this);
    _access.removeListener(_changed);
    _access.leaveManagementPage();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_canShowChild) return widget.child;
    final setup = !_access.enabled;
    return AppScaffold(
      appBar: AppBar(
        title: const Text('家长保护'),
        leading: IconButton(
          tooltip: '返回',
          onPressed: _leave,
          icon: const Icon(Icons.arrow_back),
        ),
      ),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(SpacingTokens.lg),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.lock_outline, size: 48),
              const SizedBox(height: SpacingTokens.md),
              Text(
                _storageFailed
                    ? '家长设置暂时无法读取，请稍后重试'
                    : setup
                    ? '设置与管理需要家长密码，请先设置'
                    : '请由家长解锁后继续',
              ),
              const SizedBox(height: SpacingTokens.md),
              FilledButton(
                onPressed: _requesting ? null : _requestAccess,
                child: Text(
                  _storageFailed
                      ? '重试'
                      : setup
                      ? '设置家长密码'
                      : '家长解锁',
                ),
              ),
              TextButton(onPressed: _leave, child: const Text('返回个人页')),
            ],
          ),
        ),
      ),
    );
  }
}
