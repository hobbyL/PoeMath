import 'package:poemath/data/models/english_course.dart';
import 'package:poemath/data/models/textbook_course.dart';

final englishInitiationCourseId = textbookTextDigest(
  'poemath:builtin:english-initiation',
);
const englishInitiationEdition = 'initiation-v1';

/// Authored curriculum, independent of PDFs and the phonics course.
class EnglishInitiationCourse {
  EnglishInitiationCourse._({
    required this.editionId,
    required this.title,
    required this.contentVersion,
    required this.publication,
    required this.stages,
    required this.units,
    required this.blocks,
    required this.lessons,
  });
  final String editionId, title, contentVersion;
  final Map<String, dynamic> publication;
  final Map<String, String> stages;
  final List<InitiationUnit> units;
  final Map<String, InitiationBlock> blocks;
  final List<InitiationLesson> lessons;
  late final Map<String, InitiationText> items = Map.unmodifiable({
    for (final l in lessons)
      for (final t in l.study) t.id: t,
    for (final b in blocks.values)
      for (final t in b.items) t.id: t,
  });
  InitiationLesson? lesson(String? id) =>
      lessons.where((l) => l.id == id).firstOrNull;
  InitiationUnit unit(String id) => units.firstWhere((u) => u.id == id);
  final _fingerprints = <String, String>{};
  String fingerprint(InitiationLesson lesson) => _fingerprints.putIfAbsent(
    lesson.id,
    () => textbookContentDigest({
      'lesson': lesson.toJson(),
      'materials': [
        for (final id in [...lesson.dialogueIds, ...lesson.readingIds])
          blocks[id]!.toJson(),
      ],
      'questionSources': [
        for (final q in lesson.questions)
          for (final id in q.sourceRefs) items[id]!.toJson(),
      ],
    }),
  );

  factory EnglishInitiationCourse.fromJson(Object? raw) {
    final j = englishObject(raw);
    if (j['schemaVersion'] != 1) {
      throw const FormatException('启蒙课程版本不受支持');
    }
    final publication = englishObject(j['publication']);
    if (!['draft', 'reviewed', 'published'].contains(publication['status']) ||
        (publication['status'] != 'draft' &&
            (publication['reviewer'] is! String ||
                (publication['reviewer'] as String).trim().isEmpty ||
                DateTime.tryParse('${publication['reviewedAt']}') == null))) {
      throw const FormatException('启蒙内容审核信息无效');
    }
    final blocks = englishList(j['blocks'], InitiationBlock.fromJson);
    final course = EnglishInitiationCourse._(
      editionId: englishString(j['editionId'], max: 160),
      title: englishString(j['title'], max: 300),
      contentVersion: englishString(j['contentVersion'], max: 160),
      publication: Map.unmodifiable(publication),
      stages: Map.unmodifiable(
        englishObject(j['stages'])
            .map((k, v) => MapEntry(englishString(k), englishString(v))),
      ),
      units: englishList(j['units'], InitiationUnit.fromJson, max: 100),
      blocks: Map.unmodifiable({for (final b in blocks) b.id: b}),
      lessons: englishList(j['lessons'], InitiationLesson.fromJson, max: 500),
    );
    if (course.blocks.length != blocks.length || course.lessons.isEmpty) {
      throw const FormatException('启蒙材料重复或课程为空');
    }
    course._validate();
    return course;
  }

  void _validate() {
    final ids = <String>{};
    void unique(String id) {
      if (!ids.add(id)) throw FormatException('启蒙内容身份重复：$id');
    }

    for (final u in units) {
      unique(u.id);
      if (!stages.containsKey(u.stageId)) {
        throw const FormatException('启蒙阶段引用无效');
      }
    }
    final ordered = [for (final u in units) ...u.lessonIds];
    if (ordered.length != lessons.length) {
      throw const FormatException('启蒙单元课时数量不一致');
    }
    for (final (i, l) in lessons.indexed) {
      unique(l.id);
      if (ordered[i] != l.id ||
          !units.any((u) => u.id == l.unitId && u.lessonIds.contains(l.id)) ||
          l.unlockAfterLessonId != (i == 0 ? null : lessons[i - 1].id)) {
        throw const FormatException('启蒙课时顺序或前置条件无效');
      }
      for (final t in l.study) {
        unique(t.id);
      }
      for (final a in l.activities) {
        unique(a.id);
      }
      for (final q in l.questions) {
        unique(q.id);
      }
      for (final step in l.steps) {
        unique(step.id);
      }
    }
    for (final b in blocks.values) {
      unique(b.id);
      if (lesson(b.lessonId) == null) {
        throw const FormatException('启蒙材料课时不存在');
      }
      for (final t in b.items) {
        unique(t.id);
        if (b.kind == 'dialogue' && !b.roles.containsKey(t.role)) {
          throw const FormatException('对话角色无效');
        }
      }
    }
    final itemOrder = {
      for (final (index, l) in lessons.indexed)
        for (final t in l.study) t.id: index,
      for (final b in blocks.values)
        for (final t in b.items) t.id: lessons.indexOf(lesson(b.lessonId)!),
    };
    for (final (index, l) in lessons.indexed) {
      for (final id in [...l.dialogueIds, ...l.readingIds]) {
        final b = blocks[id];
        if (b == null ||
            lessons.indexOf(lesson(b.lessonId)!) > index ||
            (l.dialogueIds.contains(id) && b.kind != 'dialogue') ||
            (l.readingIds.contains(id) && b.kind != 'reading')) {
          throw const FormatException('启蒙材料引用越界');
        }
      }
      final usable = {
        ...l.study.map((t) => t.id),
        ...l.dialogueIds,
        ...l.readingIds,
        ...l.questions.map((q) => q.id),
        ...l.activities.map((a) => a.id),
      };
      final expectedKinds = [
        if (l.study.isNotEmpty) 'listenAndUnderstand',
        'dialogue',
        'supportedReading',
        'activity',
        'questions',
      ];
      final allowedRefs = <String, Set<String>>{
        'listenAndUnderstand': l.study.map((t) => t.id).toSet(),
        'dialogue': l.dialogueIds.toSet(),
        'supportedReading': l.readingIds.toSet(),
        'activity': l.activities.map((a) => a.id).toSet(),
        'questions': l.questions.map((q) => q.id).toSet(),
      };
      if (l.steps.map((s) => s.kind).join('/') != expectedKinds.join('/') ||
          l.steps.any(
            (s) =>
                s.contentRefs.isEmpty ||
                s.contentRefs.toSet().length != s.contentRefs.length ||
                s.contentRefs.length != allowedRefs[s.kind]?.length ||
                s.contentRefs.any(
                  (r) =>
                      !usable.contains(r) ||
                      !(allowedRefs[s.kind]?.contains(r) ?? false),
                ),
          )) {
        throw const FormatException('启蒙学习步骤或引用无效');
      }
      for (final q in l.questions) {
        if (q.sourceRefs.any(
          (id) => !items.containsKey(id) || itemOrder[id]! > index,
        )) {
          throw const FormatException('练习缺少原材料');
        }
        final owner = lesson(q.sourceLessonId);
        final original = owner?.questions
            .where((o) => o.id == q.evidenceKey)
            .firstOrNull;
        if (owner == null ||
            lessons.indexOf(owner) > index ||
            original == null ||
            (l.kind == 'learn' && q.sourceLessonId != l.id) ||
            (l.kind == 'review' && q.sourceLessonId == l.id)) {
          throw const FormatException('复习目标或来源越界');
        }
        if (l.kind == 'review') {
          String signature(InitiationQuestion v) => textbookContentDigest({
            'kind': v.semanticKind,
            'sources': v.sourceRefs,
            'prompt': v.prompt,
            'audio': v.audioRequired,
            'options': v.options.values.toList(),
            'answers': [for (final id in v.answerOptionIds) v.options[id]],
            'explanation': v.explanation,
          });
          if (signature(q) != signature(original)) {
            throw const FormatException('复习题改变了原题依据');
          }
        }
      }
    }
  }
}

class InitiationUnit {
  InitiationUnit.fromJson(Object? raw) : this._(englishObject(raw));
  InitiationUnit._(Map<String, dynamic> j)
    : id = englishString(j['id'], max: 160),
      stageId = englishString(j['stageId'], max: 20),
      title = englishString(j['title'], max: 300),
      goal = englishString(j['goal']),
      lessonIds = englishList(
        j['lessonIds'],
        (v) => englishString(v, max: 160),
      );
  final String id, stageId, title, goal;
  final List<String> lessonIds;
}

class InitiationText {
  InitiationText.fromJson(Object? raw) : this._(englishObject(raw));
  InitiationText._(Map<String, dynamic> j)
    : id = englishString(j['id'], max: 160),
      text = englishString(j['text']),
      meaning = englishString(j['meaningZh']),
      role = j['role'] == null ? null : englishString(j['role'], max: 100),
      category = j['category'] as String?,
      expressionKind = j['expressionKind'] as String?,
      canSpeak = j['canSpeak'] == true {
    if (j['canSpeak'] is! bool ||
        (canSpeak && RegExp(r'[{}]').hasMatch(text))) {
      throw const FormatException('启蒙示范文本不能包含模板占位词');
    }
  }
  final String id, text, meaning;
  final String? role, category, expressionKind;
  final bool canSpeak;
  String get fingerprint => textbookContentDigest(toJson());
  Map<String, dynamic> toJson() => {
    'id': id,
    'text': text,
    'meaningZh': meaning,
    'canSpeak': canSpeak,
    if (role != null) 'role': role,
    if (category != null) 'category': category,
    if (expressionKind != null) 'expressionKind': expressionKind,
  };
}

class InitiationBlock {
  InitiationBlock.fromJson(Object? raw) : this._(englishObject(raw));
  InitiationBlock._(Map<String, dynamic> j)
    : id = englishString(j['id'], max: 160),
      lessonId = englishString(j['lessonId'], max: 160),
      kind = englishString(j['kind'], max: 30),
      roles = Map.unmodifiable(
        englishObject(j['roles'])
            .map((k, v) => MapEntry(englishString(k), englishString(v))),
      ),
      items = englishList(j['items'], InitiationText.fromJson, max: 100) {
    if (!['dialogue', 'reading'].contains(kind) || items.isEmpty) {
      throw const FormatException('启蒙对话或听读为空');
    }
  }
  final String id, lessonId, kind;
  final Map<String, String> roles;
  final List<InitiationText> items;
  Map<String, dynamic> toJson() => {
    'id': id,
    'lessonId': lessonId,
    'kind': kind,
    'roles': roles,
    'items': items.map((i) => i.toJson()).toList(),
  };
}

class InitiationQuestion {
  InitiationQuestion.fromJson(Object? raw) : this._(englishObject(raw));
  InitiationQuestion._(Map<String, dynamic> j)
    : id = englishString(j['id'], max: 160),
      semanticKind = englishString(j['semanticKind'], max: 30),
      transportKind = englishString(j['transportKind'], max: 30),
      evidenceKey = englishString(j['evidenceKey'], max: 160),
      sourceLessonId = englishString(j['sourceLessonId'], max: 160),
      prompt = englishString(j['promptZh']),
      explanation = englishString(j['explanationZh']),
      audioRequired = j['audioRequired'] == true,
      sourceRefs = englishList(
        j['sourceRefs'],
        (v) => englishString(v, max: 160),
      ),
      options = Map.unmodifiable({
        for (final o in englishList(j['options'], englishObject, max: 30))
          englishString(o['id'], max: 160): englishString(o['text']),
      }),
      answerOptionIds = englishList(
        j['answerOptionIds'],
        (v) => englishString(v, max: 160),
        max: 30,
      ) {
    if (![
          'listen',
          'reading',
          'response',
          'context',
          'transfer',
          'sequence',
        ].contains(semanticKind) ||
        !['singleChoice', 'sequence'].contains(transportKind) ||
        j['audioRequired'] is! bool ||
        (semanticKind == 'listen') != audioRequired ||
        options.length != (j['options'] as List).length ||
        options.length < 2 ||
        options.values.toSet().length != options.length ||
        sourceRefs.isEmpty ||
        answerOptionIds.isEmpty ||
        answerOptionIds.toSet().length != answerOptionIds.length ||
        answerOptionIds.any((id) => !options.containsKey(id)) ||
        (!sequence && answerOptionIds.length != 1) ||
        (sequence && answerOptionIds.length != options.length)) {
      throw const FormatException('启蒙题目选项或答案无效');
    }
  }
  final String id, semanticKind, transportKind, evidenceKey, sourceLessonId;
  final String prompt, explanation;
  final bool audioRequired;
  final List<String> sourceRefs, answerOptionIds;
  final Map<String, String> options;
  bool get sequence => transportKind == 'sequence';
  String get label => const {
    'listen': '听辨',
    'reading': '听读理解',
    'response': '情景回应',
    'context': '情境理解',
    'transfer': '换个情境',
    'sequence': '事件排序',
  }[semanticKind]!;
  Map<String, dynamic> toJson() => {
    'id': id,
    'semanticKind': semanticKind,
    'transportKind': transportKind,
    'evidenceKey': evidenceKey,
    'sourceLessonId': sourceLessonId,
    'promptZh': prompt,
    'explanationZh': explanation,
    'audioRequired': audioRequired,
    'sourceRefs': sourceRefs,
    'options': [
      for (final e in options.entries) {'id': e.key, 'text': e.value},
    ],
    'answerOptionIds': answerOptionIds,
  };
}

class InitiationStep {
  InitiationStep.fromJson(Object? raw) : this._(englishObject(raw));
  InitiationStep._(Map<String, dynamic> j)
    : id = englishString(j['id'], max: 160),
      kind = englishString(j['kind'], max: 40),
      title = englishString(j['title'], max: 300),
      contentRefs = englishList(
        j['contentRefs'],
        (v) => englishString(v, max: 160),
      );
  final String id, kind, title;
  final List<String> contentRefs;
  Map<String, dynamic> toJson() => {
    'id': id,
    'kind': kind,
    'title': title,
    'contentRefs': contentRefs,
  };
}

class InitiationActivity {
  InitiationActivity.fromJson(Object? raw) : this._(englishObject(raw));
  InitiationActivity._(Map<String, dynamic> j)
    : id = englishString(j['id'], max: 160),
      instruction = englishString(j['instructionZh']),
      observation = englishString(j['observationZh']);
  final String id, instruction, observation;
  Map<String, dynamic> toJson() => {
    'id': id,
    'instructionZh': instruction,
    'observationZh': observation,
  };
}

class InitiationLesson {
  InitiationLesson.fromJson(Object? raw) : this._(englishObject(raw));
  InitiationLesson._(Map<String, dynamic> j)
    : id = englishString(j['id'], max: 160),
      code = englishString(j['code'], max: 40),
      unitId = englishString(j['unitId'], max: 160),
      title = englishString(j['title'], max: 300),
      kind = englishString(j['kind'], max: 30),
      goal = englishString(j['goal']),
      scene = englishString(j['sceneZh']),
      teachingNote = englishString(j['teachingNoteZh']),
      guard = englishString(j['guardZh']),
      unlockAfterLessonId = j['unlockAfterLessonId'] == null
          ? null
          : englishString(j['unlockAfterLessonId'], max: 160),
      study = englishList(j['study'], InitiationText.fromJson),
      dialogueIds = englishList(
        j['dialogueIds'],
        (v) => englishString(v, max: 160),
      ),
      readingIds = englishList(
        j['readingIds'],
        (v) => englishString(v, max: 160),
      ),
      questions = englishList(
        j['questions'],
        InitiationQuestion.fromJson,
        max: 100,
      ),
      steps = englishList(j['steps'], InitiationStep.fromJson, max: 20),
      activities = englishList(
        j['activities'],
        InitiationActivity.fromJson,
        max: 20,
      ) {
    if (!['learn', 'review'].contains(kind) ||
        steps.isEmpty ||
        questions.isEmpty ||
        dialogueIds.isEmpty ||
        readingIds.isEmpty ||
        activities.isEmpty ||
        (kind == 'review' && study.isNotEmpty)) {
      throw const FormatException('启蒙课时内容不完整');
    }
  }
  final String id, code, unitId, title, kind, goal, scene, teachingNote, guard;
  final String? unlockAfterLessonId;
  final List<InitiationText> study;
  final List<String> dialogueIds, readingIds;
  final List<InitiationQuestion> questions;
  final List<InitiationStep> steps;
  final List<InitiationActivity> activities;
  Map<String, dynamic> toJson() => {
    'id': id,
    'code': code,
    'unitId': unitId,
    'title': title,
    'kind': kind,
    'goal': goal,
    'sceneZh': scene,
    'unlockAfterLessonId': unlockAfterLessonId,
    'study': study.map((s) => s.toJson()).toList(),
    'dialogueIds': dialogueIds,
    'readingIds': readingIds,
    'questions': questions.map((s) => s.toJson()).toList(),
    'steps': steps.map((s) => s.toJson()).toList(),
    'activities': activities.map((s) => s.toJson()).toList(),
    'teachingNoteZh': teachingNote,
    'guardZh': guard,
  };
}
