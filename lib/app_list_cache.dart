import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:installed_apps/app_category.dart';
import 'package:installed_apps/app_info.dart';
import 'package:installed_apps/platform_type.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// The installed apps as they were last read, icons and all, kept on disk so
/// a cold start has something to show straight away.
///
/// Reading the real list means every app's icon rendered and sent over the
/// platform channel, which takes a noticeable moment - and until it arrived
/// the home screen was a spinner, clock and pinned apps included. Android
/// stops a launcher in the background more often than any other app, so that
/// spinner was what pressing home looked like more often than it should.
/// Now the list from last time is up at once and the real one replaces it
/// the moment it lands.
///
/// Everything in here fails quietly: a cache that cannot be read is a cache
/// that is not there, and the start-up simply waits as it always did.
class AppListCache {
  AppListCache({Future<Directory> Function()? directory})
    : _directory = directory ?? getApplicationSupportDirectory;

  final Future<Directory> Function() _directory;

  static const _fileName = 'app_list_cache.bin';

  Future<File> _file() async =>
      File(p.join((await _directory()).path, _fileName));

  Future<List<AppInfo>?> read() async {
    try {
      final path = (await _file()).path;
      if (!await File(path).exists()) return null;
      // Off the UI thread: a few megabytes of icons are no work for a frame.
      return await Isolate.run(
        () => decodeAppList(File(path).readAsBytesSync()),
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> write(List<AppInfo> apps) async {
    try {
      final file = await _file();
      final bytes = await Isolate.run(() => encodeAppList(apps));
      // Written beside it and moved over, so a start that comes while it is
      // being written finds the old file whole rather than half a new one.
      final temporary = File('${file.path}.tmp');
      await temporary.writeAsBytes(bytes, flush: true);
      await temporary.rename(file.path);
    } catch (_) {
      // Next time, then.
    }
  }
}

// The layout: a format number, the length of a JSON header, the header with
// every field but the icon, then the icons one after the other. The icons are
// PNGs already; base64 inside the JSON would only make them a third bigger
// and slower to read.
const _format = 1;

@visibleForTesting
Uint8List encodeAppList(List<AppInfo> apps) {
  final icons = BytesBuilder(copy: false);
  final header = <Map<String, Object?>>[];
  for (final app in apps) {
    final icon = app.icon;
    header.add({
      'n': app.name,
      'p': app.packageName,
      'vn': app.versionName,
      'vc': app.versionCode,
      'pt': app.platformType.slug,
      'it': app.installedTimestamp,
      's': app.isSystemApp,
      'l': app.isLaunchableApp,
      'c': app.category.value,
      'i': icon?.length ?? -1,
    });
    if (icon != null) icons.add(icon);
  }
  final headerBytes = utf8.encode(jsonEncode(header));
  final out = BytesBuilder(copy: false);
  final prefix = ByteData(8)
    ..setUint32(0, _format)
    ..setUint32(4, headerBytes.length);
  out.add(prefix.buffer.asUint8List());
  out.add(headerBytes);
  out.add(icons.takeBytes());
  return out.takeBytes();
}

/// Null for anything that is not a whole file of the current format.
@visibleForTesting
List<AppInfo>? decodeAppList(Uint8List bytes) {
  if (bytes.length < 8) return null;
  final prefix = ByteData.sublistView(bytes, 0, 8);
  if (prefix.getUint32(0) != _format) return null;
  final headerLength = prefix.getUint32(4);
  if (8 + headerLength > bytes.length) return null;
  final header = jsonDecode(utf8.decode(bytes.sublist(8, 8 + headerLength)));
  if (header is! List) return null;
  var offset = 8 + headerLength;
  final apps = <AppInfo>[];
  for (final row in header) {
    if (row is! Map) return null;
    final iconLength = row['i'] as int;
    Uint8List? icon;
    if (iconLength >= 0) {
      if (offset + iconLength > bytes.length) return null;
      icon = Uint8List.fromList(bytes.sublist(offset, offset + iconLength));
      offset += iconLength;
    }
    apps.add(
      AppInfo(
        name: row['n'] as String,
        icon: icon,
        packageName: row['p'] as String,
        versionName: row['vn'] as String,
        versionCode: row['vc'] as int,
        platformType: PlatformType.parse(row['pt'] as String?),
        installedTimestamp: row['it'] as int,
        isSystemApp: row['s'] as bool,
        isLaunchableApp: row['l'] as bool,
        category: AppCategory.fromValue(row['c'] as int?),
      ),
    );
  }
  return offset == bytes.length ? apps : null;
}

/// [fresh], with each icon that has not changed swapped for the very same
/// bytes object it had in [previous].
///
/// Flutter's image cache knows an icon by that object, not by what is in it.
/// Every read of the list hands out new ones, so every install - and the
/// real list replacing the cached one at start-up - had every icon on the
/// screen decoded again and fading back in. Handed the old object, an icon
/// that did not change is simply drawn from the cache.
List<AppInfo> reuseUnchangedIcons(List<AppInfo> previous, List<AppInfo> fresh) {
  if (previous.isEmpty) return fresh;
  final byPackage = {for (final app in previous) app.packageName: app};
  return [
    for (final app in fresh) _withIconOf(byPackage[app.packageName], app),
  ];
}

AppInfo _withIconOf(AppInfo? old, AppInfo app) {
  final oldIcon = old?.icon;
  final icon = app.icon;
  if (oldIcon == null || icon == null || identical(oldIcon, icon)) return app;
  if (!listEquals(oldIcon, icon)) return app;
  return AppInfo(
    name: app.name,
    icon: oldIcon,
    packageName: app.packageName,
    versionName: app.versionName,
    versionCode: app.versionCode,
    platformType: app.platformType,
    installedTimestamp: app.installedTimestamp,
    isSystemApp: app.isSystemApp,
    isLaunchableApp: app.isLaunchableApp,
    category: app.category,
  );
}

/// Whether [a] and [b] would draw the same list - after
/// [reuseUnchangedIcons], an unchanged icon is the identical object.
bool sameAppList(List<AppInfo> a, List<AppInfo> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    final x = a[i], y = b[i];
    if (x.packageName != y.packageName ||
        x.name != y.name ||
        x.versionCode != y.versionCode ||
        x.versionName != y.versionName ||
        !identical(x.icon, y.icon)) {
      return false;
    }
  }
  return true;
}
