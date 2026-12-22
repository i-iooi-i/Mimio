import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';

import '../../api/models.dart';
import '../../api/providers.dart';
import '../../api/speakr_api.dart';
import '../auto_upload/auto_upload_controller.dart';

class LibraryFilter {
  const LibraryFilter({
    this.statusKey = 'all',
    this.tagId,
    this.folderId,
    this.query,
  });
  final String
  statusKey; // all | pending | processing | completed | failed | highlighted
  final int? tagId;
  final int? folderId;
  final String? query;

  LibraryFilter copyWith({
    String? statusKey,
    int? Function()? tagId,
    int? Function()? folderId,
    String? Function()? query,
  }) => LibraryFilter(
    statusKey: statusKey ?? this.statusKey,
    tagId: tagId == null ? this.tagId : tagId(),
    folderId: folderId == null ? this.folderId : folderId(),
    query: query == null ? this.query : query(),
  );
}

class LibraryFilterNotifier extends StateNotifier<LibraryFilter> {
  LibraryFilterNotifier() : super(const LibraryFilter());

  // Desktop navigation replaces the whole filter in one update. The compact
  // filter sheet still uses individual setters to combine visible filters.
  void navigateTo(LibraryFilter destination) => state = destination;

  void setStatus(String key) => state = state.copyWith(statusKey: key);
  void setTag(int? id) => state = state.copyWith(tagId: () => id);
  void setFolder(int? id) => state = state.copyWith(folderId: () => id);
  void setQuery(String? q) {
    final v = (q == null || q.isEmpty) ? null : q;
    state = state.copyWith(query: () => v);
  }
}

final libraryFilterProvider =
    StateNotifierProvider<LibraryFilterNotifier, LibraryFilter>(
      (_) => LibraryFilterNotifier(),
    );

// Repeating the same credentials cannot fix a rejected token. A manual
// retry or saving new credentials will still refresh all library queries.
Duration? _libraryRetry(int retryCount, Object error) {
  if (error is SpeakrApiException &&
      (error.statusCode == 401 || error.statusCode == 403)) {
    return null;
  }
  return ProviderContainer.defaultRetry(retryCount, error);
}

/// Bumped by any code path that mutates the server-side recording set
/// (uploads, deletions, scans). [libraryRecordingsProvider] watches this
/// so the list refetches whenever any feature signals "something changed."
/// Monotonic counter — concurrent bumps cannot collapse.
final uploadKickProvider = StateProvider<int>((_) => 0);

final libraryRecordingsProvider = FutureProvider.autoDispose<RecordingPage>((
  ref,
) async {
  ref.watch(uploadKickProvider);
  final api = ref.watch(speakrApiProvider);
  final f = ref.watch(libraryFilterProvider);
  final statusParam =
      (f.statusKey == 'all' ||
          f.statusKey == 'highlighted' ||
          f.statusKey == 'archived')
      ? null
      : f.statusKey;
  final page = await api.listRecordings(
    page: 1,
    perPage: 50,
    status: statusParam,
    archived: f.statusKey == 'archived' ? true : null,
    tagId: f.tagId,
    folderId: f.folderId,
    query: f.query,
  );
  if (f.statusKey == 'highlighted') {
    return RecordingPage(
      recordings: page.recordings.where((r) => r.isHighlighted).toList(),
      page: page.page,
      perPage: page.perPage,
      total: page.recordings.where((r) => r.isHighlighted).length,
      totalPages: 1,
    );
  }
  return page;
}, retry: _libraryRetry);

final tagsProvider = FutureProvider<List<Tag>>((ref) async {
  return ref.watch(speakrApiProvider).listTags();
}, retry: _libraryRetry);

final foldersProvider = FutureProvider<List<Folder>>((ref) async {
  return ref.watch(speakrApiProvider).listFolders();
}, retry: _libraryRetry);

/// One item in the merged Library list — either a server-side recording
/// or a local file in the watched auto-upload folder that hasn't been
/// uploaded yet.
sealed class LibraryItem {
  const LibraryItem();
  DateTime get when;
}

class RemoteLibraryItem extends LibraryItem {
  const RemoteLibraryItem(this.recording);
  final Recording recording;
  @override
  DateTime get when =>
      recording.meetingDate ?? recording.createdAt ?? DateTime.now();
}

class PendingLibraryItem extends LibraryItem {
  const PendingLibraryItem(this.pending);
  final PendingFile pending;
  @override
  DateTime get when => pending.dateTime;
}

/// The merged list shown on the Library screen. Pending local files take
/// precedence over their (eventual) remote counterparts and bubble to the
/// top of their respective day group.
final libraryItemsProvider = FutureProvider.autoDispose<List<LibraryItem>>((
  ref,
) async {
  final remote = await ref.watch(libraryRecordingsProvider.future);
  final pending = await ref.watch(pendingFilesProvider.future);
  final out = <LibraryItem>[
    if (ref.watch(libraryFilterProvider).statusKey != 'archived')
      ...pending.map((p) => PendingLibraryItem(p)),
    ...remote.recordings.map((r) => RemoteLibraryItem(r)),
  ];
  out.sort((a, b) => b.when.compareTo(a.when));
  return out;
});

/// Unfiltered server library, paginated independently of the visible list.
final libraryCountsRecordingsProvider = FutureProvider<List<Recording>>((
  ref,
) async {
  ref.watch(uploadKickProvider);
  final api = ref.watch(speakrApiProvider);
  final records = <int, Recording>{};
  var page = 1;
  while (true) {
    final result = await api.listRecordings(page: page, perPage: 100);
    for (final recording in result.recordings) {
      records[recording.id] = recording;
    }
    if (page >= result.totalPages || result.recordings.isEmpty) break;
    page++;
  }
  return records.values.toList();
});
