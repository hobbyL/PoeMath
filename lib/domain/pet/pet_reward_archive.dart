import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Lossless storage of old receipts. Decoded records still go through the
/// collection's normal reward replay, including duplicate and quota checks.
class PetRewardArchive {
  static const int recordsPerChunk = 512;
  static const int maxChunkBytes = 1024 * 1024;
  static const int maxExpandedBytes = 64 * 1024 * 1024;
  static const int maxChunks = 4096;
  static const int maxRecords = 200000;

  static List<String> encode(
    Iterable<Object?> records, {
    required int tailBytes,
  }) {
    final chunks = <String>[];
    var expandedBytes = tailBytes;
    var batch = BytesBuilder(copy: false)..addByte(0x5b);
    var count = 0;

    void flush() {
      if (count == 0) return;
      batch.addByte(0x5d);
      expandedBytes += batch.length;
      if (expandedBytes > maxExpandedBytes || chunks.length >= maxChunks) {
        throw const FormatException('宠物奖励历史超出允许大小，原数据已保留');
      }
      chunks.add(base64Encode(gzip.encode(batch.takeBytes())));
      batch = BytesBuilder(copy: false)..addByte(0x5b);
      count = 0;
    }

    for (final record in records) {
      final bytes = utf8.encode(jsonEncode(record));
      if (bytes.length + 2 > maxChunkBytes) {
        throw const FormatException('单条宠物奖励记录超出允许大小');
      }
      if (count == recordsPerChunk ||
          batch.length + bytes.length + 2 > maxChunkBytes) {
        flush();
      }
      if (count > 0) batch.addByte(0x2c);
      batch.add(bytes);
      count++;
    }
    flush();
    return chunks;
  }

  static List<Object?> decode(Object? value, List<Object?> tail) {
    if (value is! List || value.isEmpty || value.length > maxChunks) {
      throw const FormatException('宠物奖励归档分块无效');
    }
    final tailBytes = utf8.encode(jsonEncode(tail)).length;
    validateTail(tail.length, tailBytes);
    var expandedBytes = tailBytes;
    final records = <Object?>[];
    for (final chunk in value) {
      // A valid gzip chunk may be slightly larger than its uncompressed input.
      if (chunk is! String ||
          chunk.length > (maxChunkBytes + 1024) * 4 ~/ 3 + 4) {
        throw const FormatException('宠物奖励归档分块超出允许大小');
      }
      final compressed = base64Decode(chunk);
      final output = _LimitedBytesSink(
        (maxExpandedBytes - expandedBytes).clamp(0, maxChunkBytes),
      );
      final decoder = gzip.decoder.startChunkedConversion(output);
      try {
        for (var offset = 0; offset < compressed.length; offset += 1024) {
          final end = (offset + 1024).clamp(0, compressed.length);
          decoder.add(Uint8List.sublistView(compressed, offset, end));
        }
      } finally {
        decoder.close();
      }
      final bytes = output.bytes.takeBytes();
      expandedBytes += bytes.length;
      final decoded = jsonDecode(utf8.decode(bytes));
      if (decoded is! List ||
          decoded.isEmpty ||
          decoded.length > recordsPerChunk ||
          records.length + decoded.length + tail.length > maxRecords) {
        throw const FormatException('宠物奖励归档记录数量无效');
      }
      records.addAll(decoded);
    }
    return records..addAll(tail);
  }

  static void validateTail(int count, int byteLength) {
    if (count > recordsPerChunk || byteLength > maxChunkBytes) {
      throw const FormatException('宠物奖励近期记录超出允许大小');
    }
  }
}

/// Unlike a collecting conversion callback, this sink rejects output as each
/// decoder chunk arrives, before retaining an arbitrarily expanded archive.
class _LimitedBytesSink implements Sink<List<int>> {
  _LimitedBytesSink(this.limit);

  final int limit;
  final bytes = BytesBuilder(copy: false);

  @override
  void add(List<int> data) {
    if (data.length > limit - bytes.length) {
      throw const FormatException('宠物奖励归档解压后超出允许大小');
    }
    bytes.add(data);
  }

  @override
  void close() {}
}
