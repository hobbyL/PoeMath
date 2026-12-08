import 'dart:convert';
import 'dart:io';

import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/picture_story_practice_record.dart';

/// 已完成看图表达的可迁移备份映射，以及匹配本机录音后的恢复写入。
///
/// 不导出录音路径、识别错误或未完成重讲。主服务负责完整校验、授权、
/// 恢复队列与整体回滚，并单独保存含录音和草稿的本机原始快照。
class BackupPictureStoryTransfer {
  BackupPictureStoryTransfer._();

  static List<Map<String, dynamic>> exportPractice() => [
    for (final record in HiveBoxes.pictureStoryPractice.values)
      if (record.status == 'completed') _pictureStoryPracticeToJson(record),
  ];

  static Map<String, dynamic> _pictureStoryPracticeToJson(
    PictureStoryPracticeRecord record,
  ) {
    final decoded = jsonDecode(record.segmentsJson);
    if (decoded is! List) {
      throw const FormatException('看图表达分段记录无法备份');
    }
    final segments = <Map<String, dynamic>>[];
    for (final raw in decoded) {
      if (raw is! Map<String, dynamic>) {
        throw const FormatException('看图表达分段记录无法备份');
      }
      final segment = Map<String, dynamic>.from(raw)
        ..remove('audioPath')
        ..remove('recognitionError');
      segments.add(segment);
    }
    return {
      'id': record.id,
      'profileId': record.profileId,
      'promptId': record.promptId,
      'promptVersion': record.promptVersion,
      'startedAt': record.startedAt.toIso8601String(),
      'completedAt': (record.completedAt ?? record.startedAt).toIso8601String(),
      'status': record.status,
      'segmentsJson': jsonEncode(segments),
      'answerText': record.answerText,
      'feedbackJson': record.feedbackJson,
      'totalDurationSeconds': record.totalDurationSeconds,
      'usedHints': record.usedHints,
      'revisionsJson': record.revisionsJson,
      'revisionDraft': record.revisionDraft,
      'feedbackRevision': record.feedbackRevision,
      'petRewardIntentJson': record.petRewardIntentJson,
      if (record.retellingState case final state?)
        'retellingState': state.toJson(portable: true),
    };
  }

  static Future<int> restorePractice(Map<String, dynamic> data) async {
    final items = data['pictureStoryPractice'] as List<dynamic>;
    final box = HiveBoxes.pictureStoryPractice;
    final previous = <String, PictureStoryPracticeRecord>{
      for (final record in box.values)
        '${record.profileId}_${record.id}': record,
    };
    await box.clear();
    for (final raw in items) {
      final item = raw as Map<String, dynamic>;
      final id = item['id'] as String;
      final profileId = item['profileId'] as String;
      final promptId = item['promptId'] as String;
      final promptVersion = item['promptVersion'] as int;
      final old = previous['${profileId}_$id'];
      final rawState = item['retellingState'];
      final state = rawState == null
          ? null
          : PictureStoryRetellingState.fromJson(rawState, portable: true);
      final localTakes =
          old != null &&
              old.promptId == promptId &&
              old.promptVersion == promptVersion
          ? old.takes
          : const <PictureStoryTake>[];
      final currentId = state?.currentId ?? '$id:first';
      final localCurrent = localTakes
          .where((take) => take.id == currentId)
          .firstOrNull;
      final sourceSegments = (jsonDecode(
        item['segmentsJson'] as String,
      ) as List).cast<Map<String, dynamic>>();
      final segments = <Map<String, dynamic>>[];
      for (final segment in sourceSegments) {
        final local = localCurrent?.segments
            .where((value) => value.id == segment['id'])
            .firstOrNull;
        var audioPath = '';
        if (local != null &&
            local.durationSeconds == segment['durationSeconds'] &&
            local.transcript == segment['transcript'] &&
            local.audioPath.isNotEmpty &&
            await File(local.audioPath).exists()) {
          audioPath = local.audioPath;
        }
        segments.add(
          Map<String, dynamic>.from(segment)
            ..remove('recognitionError')
            ..['audioPath'] = audioPath,
        );
      }
      final record = PictureStoryPracticeRecord(
        id: id,
        profileId: profileId,
        promptId: promptId,
        promptVersion: promptVersion,
        startedAt: DateTime.parse(item['startedAt'] as String),
        completedAt: DateTime.parse(item['completedAt'] as String),
        status: item['status'] as String,
        segmentsJson: jsonEncode(segments),
        answerText: item['answerText'] as String,
        feedbackJson: item['feedbackJson'] as String,
        totalDurationSeconds: item['totalDurationSeconds'] as int,
        usedHints: item['usedHints'] as bool,
        revisionsJson: item['revisionsJson'] as String,
        revisionDraft: item['revisionDraft'] as String?,
        feedbackRevision: item['feedbackRevision'] as int,
        petRewardIntentJson: item['petRewardIntentJson'] as String?,
      );
      if (state != null) {
        final restoredTakes = <PictureStoryTake>[];
        for (final take in state.archived) {
          final local = localTakes.where((t) => t.id == take.id).firstOrNull;
          final restoredSegments = <PictureStorySegment>[];
          for (final segment in take.segments) {
            final prior = local?.segments
                .where((s) => s.id == segment.id)
                .firstOrNull;
            final canReuse =
                prior != null &&
                prior.transcript == segment.transcript &&
                prior.durationSeconds == segment.durationSeconds &&
                prior.audioPath.isNotEmpty &&
                await File(prior.audioPath).exists();
            restoredSegments.add(
              segment.copyWith(audioPath: canReuse ? prior.audioPath : ''),
            );
          }
          restoredTakes.add(take.withSegments(restoredSegments));
        }
        record.retellingStateJson = jsonEncode(
          PictureStoryRetellingState(
            archived: restoredTakes,
            currentId: state.currentId,
            currentStartedAt: state.currentStartedAt,
            currentCompletedAt: state.currentCompletedAt,
          ).toJson(),
        );
      }
      await box.put('${record.profileId}_picture_story:${record.id}', record);
    }
    return items.length;
  }
}
