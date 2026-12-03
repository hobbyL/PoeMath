import 'dart:async';
import 'dart:math';

/// One cancellable wait between complete actions, never a polling/frame timer.
/// The host supplies only unlocked actions present in the current local pack.
class PetIdleBehavior {
  PetIdleBehavior({required this.onAction, Random? random})
    : _random = random ?? Random();

  final void Function(String action) onAction;
  final Random _random;
  Timer? _timer;
  String? _identity, _lastAction;
  String _state = 'idle';
  Set<String> _actions = {};
  bool _disposed = false;

  void update({
    required String identity,
    required String state,
    required Iterable<String> actions,
  }) {
    if (_disposed) return;
    if (identity != _identity || state != _state) {
      pause();
      if (identity != _identity) _lastAction = null;
    }
    _identity = identity;
    _state = state;
    _actions = actions.toSet();
    if (_choices().isEmpty) {
      pause();
      return;
    }
    // Rebuilding the page must not indefinitely postpone an idle action.
    if (_timer != null) return;
    final (minimum, range) = switch (state) {
      'sleeping' => (20, 21),
      'resting' => (8, 11),
      _ => (6, 11),
    };
    _timer = Timer(Duration(seconds: minimum + _random.nextInt(range)), () {
      _timer = null;
      final choices = _choices();
      if (_disposed || choices.isEmpty) return;
      final action = choices[_random.nextInt(choices.length)];
      _lastAction = action;
      // Re-armed by the host after completion, never while an action plays.
      onAction(action);
    });
  }

  List<String> _choices() {
    final candidates = switch (_state) {
      'sleeping' => const ['wake'],
      'resting' => const ['stand', 'stand', 'sleep', 'greet'],
      'sad' => const ['soothe'],
      _ => const [
        'eggWiggle',
        'greet',
        'greet',
        'greet',
        'move',
        'move',
        'yawn',
        'yawn',
        'sit',
        'lieDown',
        'sleep',
        'affection',
        'jump',
        'roll',
        'turn',
      ],
    };
    final available = candidates.where(_actions.contains).toList();
    if (available.any((action) => action != _lastAction)) {
      available.removeWhere((action) => action == _lastAction);
    }
    return available;
  }

  void pause() {
    _timer?.cancel();
    _timer = null;
  }

  void dispose() {
    _disposed = true;
    pause();
  }
}
