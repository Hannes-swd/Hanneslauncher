import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// A picture file drawn with `BoxFit.cover`, decoded at the size it is
/// actually drawn at rather than at the size it was taken at.
///
/// A 12 megapixel photo set as the wallpaper used to sit in memory as all of
/// its 48 MB, for a screen that shows a fifth of those pixels. That memory is
/// what Android looks at when it decides which app to throw out, and a
/// launcher thrown out is a launcher that starts cold the next time home is
/// pressed.
///
/// It never costs sharpness: the decoded picture always still covers every
/// physical pixel of its box (see [coverTargetSize]), and a picture that is
/// smaller than that already is decoded exactly as before.
class CoverFileImage extends ImageProvider<CoverFileImageKey> {
  const CoverFileImage(this.file, {required this.width, required this.height});

  final File file;

  /// The box it is drawn into, in physical pixels.
  final int width;
  final int height;

  /// Every key handed out for a path, so a file that is replaced can have
  /// each size of it dropped from the image cache - see [evictFile].
  static final Map<String, Set<CoverFileImageKey>> _issued = {};

  /// Drops every decoded size of [file] from the image cache, and the
  /// full-size one an `Image.file` elsewhere may still hold.
  static Future<void> evictFile(File file) async {
    final keys = _issued.remove(file.path) ?? const <CoverFileImageKey>{};
    final cache = PaintingBinding.instance.imageCache;
    for (final key in keys) {
      cache.evict(key);
    }
    await FileImage(file).evict();
  }

  @override
  Future<CoverFileImageKey> obtainKey(ImageConfiguration configuration) {
    final key = CoverFileImageKey(file.path, width, height);
    _issued.putIfAbsent(file.path, () => {}).add(key);
    return SynchronousFuture(key);
  }

  @override
  ImageStreamCompleter loadImage(
    CoverFileImageKey key,
    ImageDecoderCallback decode,
  ) {
    return MultiFrameImageStreamCompleter(
      codec: _loadAsync(key, decode),
      scale: 1.0,
      debugLabel: key.path,
      informationCollector: () => <DiagnosticsNode>[
        ErrorDescription('Path: ${file.path}'),
      ],
    );
  }

  // The same as FileImage's own loading, with the target size added.
  Future<ui.Codec> _loadAsync(
    CoverFileImageKey key,
    ImageDecoderCallback decode,
  ) async {
    final length = await file.length();
    if (length == 0) {
      // An empty file is not cached as a failure - it may be written yet.
      PaintingBinding.instance.imageCache.evict(key);
      throw StateError('$file is empty and cannot be loaded as an image.');
    }
    final buffer = await ui.ImmutableBuffer.fromFilePath(file.path);
    return decode(
      buffer,
      getTargetSize: (w, h) => coverTargetSize(w, h, key.width, key.height),
    );
  }
}

@immutable
class CoverFileImageKey {
  const CoverFileImageKey(this.path, this.width, this.height);

  final String path;
  final int width;
  final int height;

  @override
  bool operator ==(Object other) =>
      other is CoverFileImageKey &&
      other.path == path &&
      other.width == width &&
      other.height == height;

  @override
  int get hashCode => Object.hash(path, width, height);
}

/// The size to decode an [imageWidth] x [imageHeight] picture at, so that it
/// covers a [boxWidth] x [boxHeight] box.
///
/// Two rules, both about looking exactly the same as the full-size picture:
///
/// - Never below cover size: the decoded picture is at least as wide and at
///   least as tall as the box, so nothing is ever stretched up on screen.
/// - Never below half the original size. The engine's last resize step is a
///   plain bilinear one, which is clean down to half and can start to shimmer
///   on fine patterns below that. That still takes a 12 megapixel photo down
///   to a quarter of its memory.
///
/// Only one side is given, so the decoder keeps the aspect ratio itself.
@visibleForTesting
ui.TargetImageSize coverTargetSize(
  int imageWidth,
  int imageHeight,
  int boxWidth,
  int boxHeight,
) {
  if (imageWidth <= 0 || imageHeight <= 0 || boxWidth <= 0 || boxHeight <= 0) {
    return const ui.TargetImageSize();
  }
  final scale = math.max(
    0.5,
    math.max(boxWidth / imageWidth, boxHeight / imageHeight),
  );
  if (scale >= 1) return const ui.TargetImageSize();
  return ui.TargetImageSize(width: (imageWidth * scale).ceil());
}

/// [Image.file] with `BoxFit.cover`, decoded through [CoverFileImage].
///
/// With [width] and [height] given, that is the box. Without, the box is read
/// off the layout - and where that is unbounded, the screen stands in for it.
class CoverImage extends StatelessWidget {
  const CoverImage(
    this.file, {
    super.key,
    this.width,
    this.height,
    this.frameBuilder,
    this.errorBuilder,
  });

  final File file;
  final double? width;
  final double? height;
  final ImageFrameBuilder? frameBuilder;
  final ImageErrorWidgetBuilder? errorBuilder;

  @override
  Widget build(BuildContext context) {
    final w = width != null && width!.isFinite ? width : null;
    final h = height != null && height!.isFinite ? height : null;
    if (w != null && h != null) return _image(context, Size(w, h));
    return LayoutBuilder(
      builder: (context, constraints) {
        final screen = MediaQuery.sizeOf(context);
        return _image(
          context,
          Size(
            w ??
                (constraints.hasBoundedWidth
                    ? constraints.maxWidth
                    : screen.width),
            h ??
                (constraints.hasBoundedHeight
                    ? constraints.maxHeight
                    : screen.height),
          ),
        );
      },
    );
  }

  Widget _image(BuildContext context, Size box) {
    final ratio = MediaQuery.devicePixelRatioOf(context);
    return Image(
      image: CoverFileImage(
        file,
        width: (box.width * ratio).ceil(),
        height: (box.height * ratio).ceil(),
      ),
      width: width,
      height: height,
      fit: BoxFit.cover,
      frameBuilder: frameBuilder,
      errorBuilder: errorBuilder,
    );
  }
}
