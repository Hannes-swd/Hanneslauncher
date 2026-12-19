import 'dart:io';

import 'package:flutter/foundation.dart';

/// The file at [path], or null when there is none - asking the disk only the
/// first time a path turns out to be there.
///
/// The icon getters that use this are read on every build of every row: a
/// scrub along the alphabet bar is a dozen synchronous trips to the disk per
/// frame, on the thread that draws. Only a file that was found is
/// remembered. One that goes missing later - a cache directory Android
/// emptied - is caught where it is drawn, by the image's error builder, which
/// falls back exactly as a missing file did here before.
File? knownFile(String? path) {
  if (path == null) return null;
  final file = File(path);
  if (_found.contains(path)) return file;
  if (!file.existsSync()) return null;
  _found.add(path);
  return file;
}

final Set<String> _found = {};

/// Forgets every path, so tests that delete files see them gone again.
@visibleForTesting
void debugForgetKnownFiles() => _found.clear();
