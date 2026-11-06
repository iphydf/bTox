import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:btox/attachments/pictures.dart';
import 'package:btox/attachments/qoi.dart';
import 'package:btox/models/content.dart';
import 'package:btox/models/crypto.dart';
import 'package:btox/platform/any_platform.dart';
import 'package:crypto/crypto.dart' show sha256;
import 'package:image_picker/image_picker.dart' show XFile;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

const filesSupported = true;

const _imageExtensions = {'.gif', '.jpeg', '.jpg', '.png', '.webp'};

Future<String> attachmentsDirectory() async {
  final dir = Directory(
    path.join((await getApplicationSupportDirectory()).path, 'attachments'),
  );
  await dir.create(recursive: true);
  return dir.path;
}

const _files = MethodChannel('btox/files');

/// Open the attachment at [path] in an external app or the viewer of iOS and
/// return whether it succeeded. Phones show it as [name].
Future<bool> openAttachment(String path, String name) async =>
    AnyPlatform.instance.isMobile
    ? await _files.invokeMethod<bool>('open', [path, name]) ?? false
    : launchUrl(Uri.file(path));

// Maximum file name length in bytes on most file systems.
const _maxNameBytes = 255;

/// A new path in [directory] that keeps [name] recognisable, cut short to
/// fit, keeping its extension.
String newAttachmentPath(String directory, String name) {
  final prefix = '${DateTime.now().microsecondsSinceEpoch}_';
  final base = path.basename(name);
  final extension = path.extension(base);
  final room = _maxNameBytes - prefix.length;
  final extensionBytes = utf8.encode(extension).length;
  final fitted = utf8.encode(base).length <= room
      ? base
      : extensionBytes <= room ~/ 2
      ? _cut(path.withoutExtension(base), room - extensionBytes) + extension
      : _cut(base, room);
  return path.join(directory, '$prefix$fitted');
}

/// The start of [text] that fits in [bytes] of UTF-8.
String _cut(String text, int bytes) {
  final kept = StringBuffer();
  for (final rune in text.runes) {
    final char = String.fromCharCode(rune);
    bytes -= utf8.encode(char).length;
    if (bytes < 0) {
      break;
    }
    kept.write(char);
  }
  return kept.toString();
}

/// Copies [file] into [directory], where the background service can read it.
Future<FileContent> saveAttachment(String directory, XFile file) async {
  final target = newAttachmentPath(directory, file.name);
  await file.saveTo(target);
  return FileContent(
    name: file.name,
    size: await File(target).length(),
    path: target,
  );
}

/// Copy the attachment [file] into [directory] under a new name so each chat
/// gets a separate copy.
Future<FileContent> copyAttachment(String directory, FileContent file) async {
  final target = newAttachmentPath(directory, file.name);
  await File(file.path).copy(target);
  return file.copyWith(path: target);
}

/// Shrunk and stripped by [sendablePicture].
Future<FileContent> savePicture(String directory, XFile file) async {
  final size = await _sizeOf(file.path);
  final sendable = size == null
      ? null
      : await sendablePicture(
          file.path,
          width: size.width.round(),
          height: size.height.round(),
        );
  if (sendable == null) {
    return saveAttachment(directory, file);
  }
  final (bytes, extension) = sendable;
  final name = '${path.basenameWithoutExtension(file.name)}$extension';
  final target = newAttachmentPath(directory, name);
  await File(target).writeAsBytes(bytes);
  return FileContent(name: name, size: bytes.length, path: target);
}

/// Save [file] as a QOI image in [directory]. Animated images and images too
/// large to decode are copied unchanged.
Future<FileContent> savePictureAsQoi(String directory, XFile file) async {
  ui.Image? image;
  // Decoding needs memory for every pixel.
  if (await _sizeOf(file.path) case final size?
      when size.width * size.height <= maxQoiPixels) {
    try {
      final codec = await ui.instantiateImageCodecWithSize(
        await ui.ImmutableBuffer.fromUint8List(await file.readAsBytes()),
        getTargetSize: (width, height) {
          final (fittedWidth, fittedHeight) = fittedSize(width, height);
          return ui.TargetImageSize(width: fittedWidth, height: fittedHeight);
        },
      );
      try {
        if (codec.frameCount == 1) {
          image = (await codec.getNextFrame()).image;
        }
      } finally {
        codec.dispose();
      }
    } on Exception {
      image = null;
    }
  }
  if (image == null) {
    return saveAttachment(directory, file);
  }
  final (width, height) = (image.width, image.height);
  final pixels = await image.toByteData(
    format: ui.ImageByteFormat.rawStraightRgba,
  );
  image.dispose();
  if (pixels == null) {
    return saveAttachment(directory, file);
  }
  final qoi = await compute(_encodeQoi, (
    pixels.buffer.asUint8List(),
    width,
    height,
  ));
  final name = '${path.basenameWithoutExtension(file.name)}.qoi';
  final target = newAttachmentPath(directory, name);
  await File(target).writeAsBytes(qoi);
  return FileContent(name: name, size: qoi.length, path: target);
}

Uint8List _encodeQoi((Uint8List, int, int) picture) =>
    encodeQoi(picture.$1, picture.$2, picture.$3);

Future<void> deleteAttachment(String path) => File(path).delete();

bool attachmentExists(String path) => File(path).existsSync();

Future<BlobId> blobOf(String path) async => BlobId(
  Uint8List.fromList((await sha256.bind(File(path).openRead()).first).bytes),
);

/// [file] if it's an image, decoded to fit [size] physical pixels square:
/// photos are far bigger than they're shown.
Widget? imagePreview(String file, {required int size}) =>
    switch (path.extension(file).toLowerCase()) {
      '.qoi' => _shaped(
        file,
        Image(
          image: _QoiImage(file, size: size),
          fit: BoxFit.cover,
          errorBuilder: _missing,
        ),
      ),
      final extension when _imageExtensions.contains(extension) => _shaped(
        file,
        Image(
          image: ResizeImage(
            FileImage(File(file)),
            width: size,
            height: size,
            policy: ResizeImagePolicy.fit,
          ),
          fit: BoxFit.cover,
          errorBuilder: _missing,
        ),
      ),
      _ => null,
    };

// Maximum pixel count for displayed pictures because Flutter may decode the
// full image regardless of display size. This equals 64 Mi pixels (256 MiB as
// RGBA), which still allows 50 MP photos.
const _maxPixels = 1 << 26;

final _sizes = <String, Size>{};

/// Return the display-oriented size of the picture [file] from the image
/// header. This is much faster than decoding the pixels.
Future<Size?> _sizeOf(String file) async {
  if (_sizes[file] case final size?) {
    return size;
  }
  try {
    final Size size;
    if (path.extension(file).toLowerCase() == '.qoi') {
      final opened = await File(file).open();
      try {
        final (:width, :height) = qoiSize(await opened.read(qoiHeaderSize));
        size = Size(width.toDouble(), height.toDouble());
      } finally {
        await opened.close();
      }
    } else {
      final buffer = await ui.ImmutableBuffer.fromFilePath(file);
      try {
        final descriptor = await ui.ImageDescriptor.encoded(buffer);
        size = Size(descriptor.width.toDouble(), descriptor.height.toDouble());
        descriptor.dispose();
      } finally {
        buffer.dispose();
      }
    }
    return _sizes[file] = size;
  } on Exception {
    // Display as missing because the image will not decode either.
    return null;
  }
}

/// Display the picture [file] with [shown] once the header confirms at most
/// [_maxPixels] pixels. Otherwise show [missing].
final class _Sized extends HookWidget {
  final String file;
  final Widget Function(Size size) shown;
  final Widget waiting;
  final Widget missing;

  const _Sized({
    required this.file,
    required this.shown,
    required this.waiting,
    this.missing = _broken,
  });

  @override
  Widget build(BuildContext context) {
    final read = useFuture(
      useMemoized(() => _sizeOf(file), [file]),
      initialData: _sizes[file],
    );
    return switch (read.data) {
      final size? when size.width * size.height <= _maxPixels => shown(size),
      null when read.connectionState != ConnectionState.done => waiting,
      _ => missing,
    };
  }
}

/// Reserve the size and aspect ratio of the picture [file] for [child] so the
/// chat does not jump when the image loads.
Widget _shaped(String file, Widget child) => _Sized(
  file: file,
  // No bigger than the picture, which isn't scaled up.
  shown: (size) => ConstrainedBox(
    constraints: BoxConstraints.loose(size),
    child: AspectRatio(aspectRatio: size.width / size.height, child: child),
  ),
  waiting: const AspectRatio(aspectRatio: 1),
  missing: const AspectRatio(aspectRatio: 1, child: _broken),
);

/// [file] at full size.
Widget picture(String file) => _Sized(
  file: file,
  shown: (_) => Image(
    image: path.extension(file).toLowerCase() == '.qoi'
        ? _QoiImage(file)
        : FileImage(File(file)),
    errorBuilder: _missing,
  ),
  waiting: const SizedBox.shrink(),
);

QoiPixels _decodeQoi((Uint8List, int?) picture) =>
    decodeQoi(picture.$1, fit: picture.$2);

/// A QOI picture, which Flutter can't decode, decoded off the UI thread to fit
/// [size] pixels square.
@immutable
final class _QoiImage extends ImageProvider<_QoiImage> {
  final String file;
  final int? size;

  const _QoiImage(this.file, {this.size});

  @override
  Future<_QoiImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(_QoiImage key, ImageDecoderCallback decode) =>
      OneFrameImageStreamCompleter(_load());

  Future<ImageInfo> _load() async {
    if (await File(file).length() > maxQoiBytes) {
      throw const FormatException('Too big for a QOI picture to show');
    }
    final (:width, :height, :rgba) = await compute(_decodeQoi, (
      await File(file).readAsBytes(),
      size,
    ));
    final buffer = await ui.ImmutableBuffer.fromUint8List(rgba);
    final descriptor = ui.ImageDescriptor.raw(
      buffer,
      width: width,
      height: height,
      pixelFormat: ui.PixelFormat.rgba8888,
    );
    try {
      final codec = await descriptor.instantiateCodec();
      try {
        return ImageInfo(image: (await codec.getNextFrame()).image);
      } finally {
        codec.dispose();
      }
    } finally {
      descriptor.dispose();
      buffer.dispose();
    }
  }

  @override
  bool operator ==(Object other) =>
      other is _QoiImage && other.file == file && other.size == size;

  @override
  int get hashCode => Object.hash(file, size);
}

const _broken = Icon(Icons.broken_image);

Widget _missing(BuildContext context, Object error, StackTrace? stackTrace) =>
    _broken;

final class Attachment {
  final RandomAccessFile _file;

  Attachment.create(String path)
    : _file = File(path).openSync(mode: FileMode.write);

  Attachment.open(String path) : _file = File(path).openSync();

  Attachment.resume(String path)
    : _file = File(path).openSync(mode: FileMode.append);

  int get length => _file.lengthSync();

  Uint8List read(int position, int length) {
    _file.setPositionSync(position);
    return _file.readSync(length);
  }

  void write(int position, Uint8List data) {
    _file.setPositionSync(position);
    _file.writeFromSync(data);
  }

  void close() => _file.closeSync();
}
