import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hanneslauncher/app_list_cache.dart';
import 'package:hanneslauncher/cover_image.dart';
import 'package:installed_apps/app_category.dart';
import 'package:installed_apps/app_info.dart';
import 'package:installed_apps/platform_type.dart';

AppInfo _app(String name, Uint8List? icon, {int versionCode = 1}) => AppInfo(
  name: name,
  icon: icon,
  packageName: 'com.example.${name.toLowerCase()}',
  versionName: '1.0',
  versionCode: versionCode,
  platformType: PlatformType.flutter,
  installedTimestamp: 42,
  isSystemApp: false,
  isLaunchableApp: true,
  category: AppCategory.social,
);

void main() {
  group('a picture is never decoded smaller than it is drawn', () {
    test('a photo much bigger than the screen comes down to cover it', () {
      // Portrait photo on a tall phone: the height binds.
      final size = coverTargetSize(3000, 4000, 1080, 2400);
      expect(size.width, 1800);
      expect(size.height, isNull);
    });

    test('never below half the original, even when the box would allow', () {
      final size = coverTargetSize(4000, 4000, 400, 400);
      expect(size.width, 2000);
      expect(size.height, isNull);
    });

    test('the binding side always still covers the box', () {
      for (final (iw, ih, bw, bh) in [
        (4000, 3000, 1080, 2400),
        (3000, 4000, 1080, 2400),
        (8000, 2000, 1440, 3200),
        (1200, 9000, 1080, 2400),
        (512, 512, 132, 132),
      ]) {
        final size = coverTargetSize(iw, ih, bw, bh);
        // Smaller than the box to begin with: decoded as it is.
        if (size.width == null) continue;
        final width = size.width ?? iw;
        final height = width * ih / iw;
        expect(width, greaterThanOrEqualTo(bw), reason: '$iw x $ih');
        expect(height, greaterThanOrEqualTo(bh - 1), reason: '$iw x $ih');
        expect(width, greaterThanOrEqualTo(iw / 2), reason: '$iw x $ih');
      }
    });

    test('a picture already smaller than the box is left alone', () {
      final size = coverTargetSize(800, 600, 1080, 2400);
      expect(size.width, isNull);
      expect(size.height, isNull);
    });
  });

  group('the app list kept from last time', () {
    test('comes back exactly as it was written', () {
      final apps = [
        _app('Mail', Uint8List.fromList([1, 2, 3])),
        _app('Maps', null),
        _app('Ümlaut', Uint8List.fromList(List.generate(300, (i) => i % 256))),
      ];
      final back = decodeAppList(encodeAppList(apps))!;
      expect(back, hasLength(3));
      for (var i = 0; i < apps.length; i++) {
        expect(back[i].name, apps[i].name);
        expect(back[i].packageName, apps[i].packageName);
        expect(back[i].versionCode, apps[i].versionCode);
        expect(back[i].platformType, apps[i].platformType);
        expect(back[i].category, apps[i].category);
        expect(back[i].icon, apps[i].icon);
      }
    });

    test('a cut-off or foreign file reads as no cache at all', () {
      final bytes = encodeAppList([
        _app('Mail', Uint8List.fromList([1, 2])),
      ]);
      expect(decodeAppList(bytes.sublist(0, bytes.length - 1)), isNull);
      expect(decodeAppList(Uint8List.fromList([9, 9, 9])), isNull);
    });

    test('an icon that did not change keeps its very same bytes object', () {
      final old = [
        _app('Mail', Uint8List.fromList([1, 2, 3])),
      ];
      final fresh = [
        _app('Mail', Uint8List.fromList([1, 2, 3])),
      ];
      final merged = reuseUnchangedIcons(old, fresh);
      expect(identical(merged.single.icon, old.single.icon), isTrue);
      expect(sameAppList(old, merged), isTrue);
    });

    test('a changed icon or version counts as a change', () {
      final old = [
        _app('Mail', Uint8List.fromList([1, 2, 3])),
      ];
      final newIcon = reuseUnchangedIcons(old, [
        _app('Mail', Uint8List.fromList([1, 2, 4])),
      ]);
      expect(sameAppList(old, newIcon), isFalse);
      final newVersion = reuseUnchangedIcons(old, [
        _app('Mail', Uint8List.fromList([1, 2, 3]), versionCode: 2),
      ]);
      expect(sameAppList(old, newVersion), isFalse);
    });
  });
}
