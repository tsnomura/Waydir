import 'package:path/path.dart' as p;

import '../models/file_entry.dart';

/// Sorts [list] in place, keeping the relative order of entries that
/// [compare] treats as equal (unlike [List.sort], which makes no such
/// guarantee).
void stableSort<T>(List<T> list, int Function(T a, T b) compare) {
  final indices = List<int>.generate(list.length, (i) => i);
  indices.sort((i, j) {
    final c = compare(list[i], list[j]);

    return c != 0 ? c : i.compareTo(j);
  });
  final sorted = [for (final i in indices) list[i]];
  for (var i = 0; i < list.length; i++) {
    list[i] = sorted[i];
  }
}

enum SortKey {
  name,
  size,
  date,
  kind,
  created,
  added,
  permissions,
  owner,
  location,
}

SortKey sortKeyFromString(String v) {
  switch (v) {
    case 'size':
      return SortKey.size;
    case 'date':
      return SortKey.date;
    case 'kind':
      return SortKey.kind;
    case 'created':
      return SortKey.created;
    case 'added':
      return SortKey.added;
    case 'permissions':
      return SortKey.permissions;
    case 'owner':
      return SortKey.owner;
    case 'location':
      return SortKey.location;
    default:
      return SortKey.name;
  }
}

String sortKeyToString(SortKey k) => k.name;

/// Returns a new list sorted by the given criteria.
///
/// When [foldersFirst] is true, folders are always grouped before files
/// regardless of the sort key/direction. When [sortFolders] is false, folders
/// keep their default name-ascending order and only files follow the chosen
/// key/direction. Names use a case-insensitive comparison. The sort is
/// stable: entries that tie under [key] keep their relative order from
/// [entries], so re-sorting by a new key on top of an already-sorted list
/// preserves the previous ordering within each group of ties.
List<FileEntry> sortEntries(
  List<FileEntry> entries, {
  required SortKey key,
  required bool ascending,
  required bool foldersFirst,
  bool naturalSort = false,
  bool sortFolders = true,
  int? Function(FileEntry entry)? folderSize,
}) {
  final out = List<FileEntry>.of(entries);
  int byName(FileEntry a, FileEntry b) => naturalSort
      ? compareNatural(a.nameLower, b.nameLower)
      : a.nameLower.compareTo(b.nameLower);
  final dirs = Expando<List<String>>();
  List<String> dirOf(FileEntry e) =>
      dirs[e] ??= [for (final s in p.split(p.dirname(e.path))) s.toLowerCase()];
  int byLocation(FileEntry a, FileEntry b) {
    final da = dirOf(a);
    final db = dirOf(b);
    final n = da.length < db.length ? da.length : db.length;
    for (var i = 0; i < n; i++) {
      final c = naturalSort
          ? compareNatural(da[i], db[i])
          : da[i].compareTo(db[i]);
      if (c != 0) return c;
    }
    if (da.length != db.length) return da.length < db.length ? -1 : 1;

    return byName(a, b);
  }

  stableSort(out, (a, b) {
    if (foldersFirst && a.type != b.type) {
      return a.type == FileItemType.folder ? -1 : 1;
    }
    final aFolder = a.type == FileItemType.folder;
    final bFolder = b.type == FileItemType.folder;
    final bothFolders = aFolder && bFolder;
    final aFolderSize = aFolder ? folderSize?.call(a) : null;
    final bFolderSize = bFolder ? folderSize?.call(b) : null;
    if (bothFolders &&
        (!sortFolders ||
            (key == SortKey.size &&
                aFolderSize == null &&
                bFolderSize == null))) {
      return byName(a, b);
    }
    int cmp;
    switch (key) {
      case SortKey.name:
        cmp = byName(a, b);
      case SortKey.size:
        final asize = aFolder ? (aFolderSize ?? 0) : a.size;
        final bsize = bFolder ? (bFolderSize ?? 0) : b.size;
        cmp = asize.compareTo(bsize);
      case SortKey.date:
        cmp = a.modifiedMs.compareTo(b.modifiedMs);
      case SortKey.kind:
        cmp = a.kind.toLowerCase().compareTo(b.kind.toLowerCase());
      case SortKey.created:
        cmp = a.createdMs.compareTo(b.createdMs);
      case SortKey.added:
        cmp = a.addedMs.compareTo(b.addedMs);
      case SortKey.permissions:
        cmp = a.mode.compareTo(b.mode);
      case SortKey.owner:
        cmp = a.ownerName.toLowerCase().compareTo(b.ownerName.toLowerCase());
      case SortKey.location:
        cmp = byLocation(a, b);
    }
    if (cmp == 0) return 0;

    return ascending ? cmp : -cmp;
  });

  return out;
}

/// Compares two strings the way a human reads them: runs of digits are
/// compared by numeric value rather than character by character, so "file2"
/// sorts before "file10". Inputs are expected to already be case-folded.
int compareNatural(String a, String b) {
  const zero = 0x30;
  const nine = 0x39;
  final la = a.length;
  final lb = b.length;
  var i = 0;
  var j = 0;
  while (i < la && j < lb) {
    final ca = a.codeUnitAt(i);
    final cb = b.codeUnitAt(j);
    final aDigit = ca >= zero && ca <= nine;
    final bDigit = cb >= zero && cb <= nine;
    if (aDigit && bDigit) {
      var si = i;
      var sj = j;
      while (si < la && a.codeUnitAt(si) == zero) {
        si++;
      }
      while (sj < lb && b.codeUnitAt(sj) == zero) {
        sj++;
      }
      var ei = si;
      var ej = sj;
      while (ei < la && a.codeUnitAt(ei) >= zero && a.codeUnitAt(ei) <= nine) {
        ei++;
      }
      while (ej < lb && b.codeUnitAt(ej) >= zero && b.codeUnitAt(ej) <= nine) {
        ej++;
      }
      final lenA = ei - si;
      final lenB = ej - sj;
      if (lenA != lenB) return lenA < lenB ? -1 : 1;
      for (var k = 0; k < lenA; k++) {
        final d = a.codeUnitAt(si + k) - b.codeUnitAt(sj + k);
        if (d != 0) return d < 0 ? -1 : 1;
      }
      final zerosA = si - i;
      final zerosB = sj - j;
      if (zerosA != zerosB) return zerosA < zerosB ? -1 : 1;
      i = ei;
      j = ej;
    } else {
      if (ca != cb) return ca < cb ? -1 : 1;
      i++;
      j++;
    }
  }
  final rest = (la - i) - (lb - j);

  return rest.sign;
}
