import 'dart:async';
import 'dart:typed_data';

import 'package:audio_stream_player/audio_stream_player.dart';

abstract interface class PcmStreamPlayer {
  /// Starts the Web Audio context from the initiating user action.
  Future<void> prepare();

  /// Feeds PCM16LE chunks and completes when the final sample has played.
  Future<void> play(
    Stream<Uint8List> chunks, {
    required void Function() onFirstChunk,
  });

  Future<void> stop();
  Future<void> dispose();
}

final class AudioStreamPcmPlayer implements PcmStreamPlayer {
  AudioStreamPlayer? _player;
  Future<AudioStreamPlayer>? _creation;
  int _generation = 0;
  bool _disposed = false;

  Future<AudioStreamPlayer> _resolvePlayer() {
    if (_disposed) throw StateError('PCM 播放器已释放');
    return _creation ??=
        AudioStreamPlayer.create(
              sampleRate: 24000,
              channels: 1,
              format: PcmFormat.s16le,
            )
            .then((player) {
              _player = player;
              return player;
            })
            .catchError((Object error) {
              _creation = null;
              throw error;
            });
  }

  @override
  Future<void> prepare() async {
    final generation = _generation;
    final player = await _resolvePlayer();
    if (_disposed || generation != _generation) return;
    await player.play();
  }

  @override
  Future<void> play(
    Stream<Uint8List> chunks, {
    required void Function() onFirstChunk,
  }) async {
    final generation = ++_generation;
    final player = await _resolvePlayer();
    if (!_current(generation)) return;
    await player.play();
    var started = false;
    try {
      await for (final chunk in chunks) {
        if (!_current(generation)) return;
        if (chunk.isEmpty) continue;
        if (!started) {
          started = true;
          onFirstChunk();
          if (!_current(generation)) return;
        }
        await player.feed(chunk);
      }
      if (!_current(generation)) return;
      await player.endOfStream();
    } on Object {
      if (_current(generation)) await player.stop();
      rethrow;
    }
  }

  bool _current(int generation) => !_disposed && generation == _generation;

  @override
  Future<void> stop() async {
    _generation++;
    final player = _player;
    if (player != null && !_disposed) await player.stop();
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _generation++;
    final creating = _creation;
    final player = _player ?? (creating == null ? null : await creating);
    _player = null;
    _creation = null;
    if (player != null) await player.dispose();
  }
}
