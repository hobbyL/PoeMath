import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:poemath/core/services/english_course_generation_service.dart';
import 'package:poemath/core/services/textbook_pdf_source.dart';
import 'package:poemath/core/services/tts/tts_models.dart';
import 'package:poemath/core/services/tts/fish_tts_client.dart';
import 'package:poemath/core/utils/profile_scope.dart';
import 'package:poemath/data/hive/hive_boxes.dart';
import 'package:poemath/data/models/english_course.dart';
import 'package:poemath/data/models/english_progress.dart';
import 'package:poemath/data/models/textbook.dart';
import 'package:poemath/data/models/textbook_page_text.dart';
import 'package:poemath/data/providers/repository_providers.dart';
import 'package:poemath/data/repositories/english_course_repository.dart';
import 'package:poemath/data/repositories/english_progress_repository.dart';
import 'package:poemath/data/repositories/practice_draft_repository.dart';
import 'package:poemath/domain/english_course_parser.dart';
import 'package:poemath/features/textbook/providers/textbook_providers.dart';

final englishCourseRepositoryProvider = Provider(
  (ref) => EnglishCourseRepository(),
);
final englishBookProvider = Provider.family<Textbook?, String>(
  (ref, id) => ref
      .watch(textbookListProvider)
      .where((b) => b.pdfSha256 == id && b.subject == TextbookSubject.english)
      .firstOrNull,
);
final englishCourseProvider = FutureProvider.autoDispose
    .family<EnglishCourse?, String>((ref, id) {
      final book = ref.watch(englishBookProvider(id));
      return book == null
          ? null
          : ref.watch(englishCourseRepositoryProvider).load(book);
    });

/// Recover numbered picture-card order from the cached original page layout.
/// English courses predating this evidence can use the ordering immediately
/// without replacing their reviewed lesson data.
final englishTargetCardNumberProvider = FutureProvider.autoDispose
    .family<Map<String, int>, (String, String)>((ref, key) async {
      try {
        final book = ref.watch(englishBookProvider(key.$1));
        if (book == null) return const {};
        final files = ref.read(textbookFileServiceProvider);
        final courseFuture = ref.watch(englishCourseProvider(key.$1).future);
        final course = await courseFuture;
        final lesson = course?.lesson(key.$2);
        if (lesson == null) return const {};
        final sourcesByPage = <int, Map<String, EnglishSource>>{};
        for (final target in lesson.targets) {
          if (target.kind != EnglishTargetKind.sentence) continue;
          final source =
              target.sources
                  .where((source) => lesson.containsPage(source.page))
                  .firstOrNull ??
              target.sources.first;
          sourcesByPage.putIfAbsent(source.page, () => {})[target.id] = source;
        }
        if (sourcesByPage.isEmpty) return const {};

        final cache = files.contentCache(book);
        final layouts = <int, TextbookPageText>{};
        final missingPages = <int>[];
        for (final page in sourcesByPage.keys) {
          final layout = await cache.cachedPageLayout(page);
          if (layout == null) {
            missingPages.add(page);
          } else {
            layouts[page] = layout;
          }
        }
        if (missingPages.isNotEmpty) {
          final path = await files.installedPath(book);
          if (path != null) {
            final source = await NativeTextbookPdfSource.open(
              path: path,
              book: book,
              cache: cache,
              token: TextbookDraftToken(),
            );
            try {
              for (final page in missingPages) {
                layouts[page] = await source.page(page);
              }
            } finally {
              await source.close();
            }
          }
        }
        final result = <String, int>{};
        for (final entry in sourcesByPage.entries) {
          final layout = layouts[entry.key];
          if (layout == null) continue;
          final lines = englishPageLines(layout);
          for (final target in entry.value.entries) {
            final number = englishNumberedCardForSource(target.value, lines);
            if (number != null) result[target.key] = number;
          }
        }
        return result;
      } on Object {
        // Missing derived page layout falls back to geometric reading order.
        return const {};
      }
    });

final _englishSettingsChanges = StreamProvider(
  (ref) => HiveBoxes.settings.watch().map((e) => e.key),
);
final _englishProfiles = StreamProvider((ref) => ProfileScope.changes);
final _englishEpoch = StreamProvider(
  (ref) => HiveBoxes.meta.watch(key: 'practice_draft_epoch'),
);
final englishProgressRepositoryProvider = Provider.autoDispose
    .family<EnglishProgressRepository?, String>((ref, id) {
      ref.watch(_englishProfiles);
      ref.watch(_englishEpoch);
      final book = ref.watch(englishBookProvider(id));
      return book == null
          ? null
          : EnglishProgressRepository(
              book,
              ref.watch(englishCourseRepositoryProvider),
              activities: ref.watch(learningActivityRepositoryProvider),
            );
    });
final englishDraftChangesProvider = StreamProvider(
  (ref) => PracticeDraftRepository().changes(),
);
final englishSavedProgressProvider =
    Provider.autoDispose<List<EnglishProgress>>((ref) {
      ref.watch(_englishSettingsChanges);
      ref.watch(_englishProfiles);
      return EnglishProgressRepository.savedForProfile();
    });
final englishProgressProvider = Provider.autoDispose
    .family<EnglishProgress?, String>((ref, id) {
      ref.watch(_englishSettingsChanges);
      return ref.watch(englishProgressRepositoryProvider(id))?.load() ??
          ref
              .watch(englishSavedProgressProvider)
              .where((p) => p.bookId == id)
              .firstOrNull;
    });

// 云端偏好单独存储，旧系统音色不能成为云端请求参数。
String get englishVoiceSettingKey => ProfileScope.key('english_cloud_voice_v1');
String englishVoiceKey(WorkerTtsVoice voice) =>
    'cloud|${voice.locale}|${voice.shortName}';

final _englishTtsEndpointProvider =
    Provider.family<(TtsBackend, String), TtsBackend>((ref, requestedBackend) {
      ref.watch(_englishSettingsChanges);
      final settings = ref.watch(settingsRepositoryProvider);
      final backend = requestedBackend == TtsBackend.none
          ? TtsBackend.worker
          : requestedBackend;
      return (
        backend,
        switch (backend) {
          TtsBackend.fish => settings.fishTtsBaseUrl,
          TtsBackend.mimo => settings.mimoTtsBaseUrl,
          _ => settings.ttsCloudBaseUrl,
        },
      );
    });

final englishVoiceCatalogProvider = FutureProvider.autoDispose
    .family<List<WorkerTtsVoice>, TtsBackend>((ref, requestedBackend) async {
      final (backend, _) = ref.watch(
        _englishTtsEndpointProvider(requestedBackend),
      );
      if (backend == TtsBackend.mimo) return kMimoEnglishVoices;
      if (backend == TtsBackend.fish) {
        final saved = ref.watch(englishSavedVoiceProvider(backend)) ?? '';
        return [
          fishTtsVoice(
            saved,
            english: true,
            name: ref.watch(settingsRepositoryProvider).fishTtsEnglishVoiceName,
          ),
        ];
      }
      final voices = await ref
          .watch(ttsServiceProvider)
          .listCloudVoices(locale: 'en', backend: backend);
      return voices
          .where(
            (voice) =>
                voice.locale.split(RegExp('[-_]')).first.toLowerCase() == 'en',
          )
          .toList();
    });

final englishVoicesProvider = FutureProvider.autoDispose<List<WorkerTtsVoice>>((
  ref,
) {
  ref.watch(_englishSettingsChanges);
  final settings = ref.watch(settingsRepositoryProvider);
  final backend = settings.ttsBackend == TtsBackend.none
      ? TtsBackend.worker
      : settings.ttsBackend;
  return ref.watch(englishVoiceCatalogProvider(backend).future);
});

final englishSavedVoiceProvider = Provider.family<String?, TtsBackend>((
  ref,
  backend,
) {
  ref.watch(_englishSettingsChanges);
  ref.watch(_englishProfiles);
  final settings = ref.watch(settingsRepositoryProvider);
  if (backend == TtsBackend.fish) return settings.fishTtsEnglishVoice;
  return backend == TtsBackend.mimo
      ? settings.mimoTtsEnglishVoice
      : HiveBoxes.settings.get(englishVoiceSettingKey) as String?;
});

WorkerTtsVoice? _selectedEnglishVoice(
  List<WorkerTtsVoice> voices,
  String? saved,
) =>
    voices.where((voice) => voice.shortName == saved).firstOrNull ??
    voices.where((voice) => voice.locale == 'en-US').firstOrNull ??
    voices.firstOrNull;

final englishVoiceForBackendProvider =
    Provider.family<WorkerTtsVoice?, TtsBackend>((ref, backend) {
      if (backend == TtsBackend.fish) {
        return fishTtsVoice(
          ref.watch(englishSavedVoiceProvider(backend)) ?? '',
          english: true,
          name: ref.watch(settingsRepositoryProvider).fishTtsEnglishVoiceName,
        );
      }
      final voices =
          ref.watch(englishVoiceCatalogProvider(backend)).valueOrNull ?? [];
      final saved = ref.watch(englishSavedVoiceProvider(backend));
      return _selectedEnglishVoice(voices, saved);
    });

final englishVoiceProvider = Provider<WorkerTtsVoice?>((ref) {
  ref.watch(_englishSettingsChanges);
  final settings = ref.watch(settingsRepositoryProvider);
  final backend = settings.ttsBackend == TtsBackend.none
      ? TtsBackend.worker
      : settings.ttsBackend;
  if (backend == TtsBackend.fish) {
    return ref.watch(englishVoiceForBackendProvider(backend));
  }
  return _selectedEnglishVoice(
    ref.watch(englishVoicesProvider).valueOrNull ?? [],
    ref.watch(englishSavedVoiceProvider(backend)),
  );
});

class EnglishGenerationState {
  const EnglishGenerationState({
    this.running = false,
    this.message = '',
    this.done = 0,
    this.total = 0,
  });
  final bool running;
  final String message;
  final int done, total;
}

final englishGenerationProvider =
    StateNotifierProvider<
      EnglishGenerationController,
      Map<String, EnglishGenerationState>
    >(
      (ref) => EnglishGenerationController(
        EnglishCourseGenerationService(
          ref.watch(englishCourseRepositoryProvider),
          ref.watch(textbookFileServiceProvider),
        ),
        (id) => ref.invalidate(englishCourseProvider(id)),
      ),
    );

class EnglishGenerationController
    extends StateNotifier<Map<String, EnglishGenerationState>> {
  EnglishGenerationController(this.service, this.changed) : super({});
  final EnglishCourseGenerationService service;
  final void Function(String) changed;
  TextbookDraftToken? _token;
  Future<void>? _active;
  String? _book;
  bool _disposed = false;
  int _request = 0;
  void pause(String id) {
    if (_book == id) {
      _request++;
      _token?.cancel();
    }
  }

  Future<void> drain() async {
    final active = _active;
    if (active != null) await active;
  }

  Future<void> start(
    Textbook book,
    void Function() authorize, {
    bool refresh = false,
  }) async {
    final request = ++_request;
    if (_active != null) {
      _token?.cancel();
      await drain();
    }
    if (_disposed || request != _request) return;
    authorize();
    final token = TextbookDraftToken(authorize: authorize);
    _token = token;
    _book = book.pdfSha256;
    void update(String message, int done, int total, {bool running = true}) {
      if (!_disposed) {
        state = {
          ...state,
          book.pdfSha256: EnglishGenerationState(
            running: running,
            message: message,
            done: done,
            total: total,
          ),
        };
      }
    }

    update('准备整理原书', 0, 0);
    final work = () async {
      try {
        await service.run(
          book,
          token,
          (m, d, t) => update(m, d, t),
          () => changed(book.pdfSha256),
          refresh: refresh,
        );
      } on TextbookDraftCancelled {
        update(
          '已暂停，已保存课时保留',
          state[book.pdfSha256]?.done ?? 0,
          state[book.pdfSha256]?.total ?? 0,
          running: false,
        );
      } on Object {
        update(
          '整理未完成，可继续重试；已保存内容保留',
          state[book.pdfSha256]?.done ?? 0,
          state[book.pdfSha256]?.total ?? 0,
          running: false,
        );
      } finally {
        if (!_disposed) {
          final last = state[book.pdfSha256]!;
          update(last.message, last.done, last.total, running: false);
        }
      }
    }();
    _active = work;
    try {
      await work;
    } finally {
      if (identical(_active, work)) {
        _active = null;
        _token = null;
        _book = null;
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _token?.cancel();
    super.dispose();
  }
}
