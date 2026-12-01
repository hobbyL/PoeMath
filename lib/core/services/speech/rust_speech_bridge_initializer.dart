import 'package:poemath/core/services/speech/rust/frb_generated.dart';

/// Shares the one generated FRB runtime between the offline and online bridges.
final class RustSpeechBridgeInitializer {
  RustSpeechBridgeInitializer._();

  static Future<void>? _initialization;

  static Future<void> initialize() => _initialization ??= RustLib.init();
}
