import 'package:signals/signals.dart';

import '../../core/fs/file_sort.dart';
import '../../core/models/file_entry.dart';

class EntryOrderReconciler {
  List<FileEntry> _previousBrowseOrder = [];
  List<FileEntry> _previousSearchOrder = [];
  void Function()? _disposer;

  List<FileEntry> reconcileBrowse(List<FileEntry> current) =>
      _reconcile(current, _previousBrowseOrder);

  List<FileEntry> reconcileSearch(List<FileEntry> current) =>
      _reconcile(current, _previousSearchOrder);

  void startHistoryEffect({
    required List<FileEntry> Function() visibleFiles,
    required bool Function() showsSearchResults,
  }) {
    _disposer = effect(() {
      final shown = visibleFiles();
      if (showsSearchResults()) {
        _previousSearchOrder = shown;
      } else {
        _previousBrowseOrder = shown;
      }
    });
  }

  void dispose() {
    _disposer?.call();
    _disposer = null;
  }

  static List<FileEntry> _reconcile(
    List<FileEntry> current,
    List<FileEntry> previous,
  ) {
    if (previous.isEmpty) return current;
    final priorIndex = <String, int>{};
    for (var i = 0; i < previous.length; i++) {
      priorIndex[previous[i].path] = i;
    }
    final reordered = List<FileEntry>.of(current);
    stableSort(reordered, (a, b) {
      final ai = priorIndex[a.path];
      final bi = priorIndex[b.path];
      if (ai == null && bi == null) return 0;
      if (ai == null) return 1;
      if (bi == null) return -1;

      return ai.compareTo(bi);
    });

    return reordered;
  }
}
