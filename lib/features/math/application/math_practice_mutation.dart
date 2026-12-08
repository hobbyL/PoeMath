import 'package:poemath/data/repositories/activity_settlement_ledger.dart';
import 'package:poemath/data/repositories/practice_draft_repository.dart';

/// 页面创建时捕获的恢复屏障与探险所有权检查，不放入共享 Provider。
class MathPracticeMutation {
  const MathPracticeMutation({
    required this.drafts,
    required this.ensureCurrent,
  });

  final PracticeDraftRepository drafts;
  final void Function() ensureCurrent;

  /// 恢复数据须等待整个检查点/结算完成，包括排队中的幂等奖励写入。
  Future<T> run<T>(Future<T> Function() action) => drafts.guard(
    () => ActivitySettlementLedger.withGuard(ensureCurrent, () async {
      ensureCurrent();
      return action();
    }),
  );
}
