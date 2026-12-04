import 'dart:typed_data';

/// Intrinsic pixel size of an encoded image.
class ImageSize {
  const ImageSize(this.width, this.height);

  final int width;
  final int height;

  @override
  String toString() => 'ImageSize(${width}x$height)';
}

/// Reads the intrinsic size from an encoded image header.
///
/// Pure Dart on purpose: the SDK must not depend on the Flutter engine to
/// describe a picture message (the method channel also runs in unit tests and
/// on Web). Only the header is inspected, so this is cheap even for large
/// files. Supported containers: PNG, JPEG, GIF, WebP (VP8/VP8L/VP8X) and BMP.
///
/// Returns `null` when the format is unknown or the header is truncated; the
/// caller then leaves `width`/`height` unset and the UI falls back to a square
/// bubble.
ImageSize? readImageSize(Uint8List bytes) {
  try {
    if (_startsWith(
        bytes, const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])) {
      return _pngSize(bytes);
    }
    if (_startsWith(bytes, const [0xFF, 0xD8])) {
      return _jpegSize(bytes);
    }
    if (_startsWith(bytes, 'GIF87a'.codeUnits) ||
        _startsWith(bytes, 'GIF89a'.codeUnits)) {
      return _gifSize(bytes);
    }
    if (_startsWith(bytes, 'RIFF'.codeUnits) && _ascii(bytes, 8, 4) == 'WEBP') {
      return _webpSize(bytes);
    }
    if (_startsWith(bytes, 'BM'.codeUnits)) {
      return _bmpSize(bytes);
    }
  } catch (_) {
    // Truncated / malformed headers must never break message creation.
  }
  return null;
}

bool _startsWith(Uint8List bytes, List<int> prefix) {
  if (bytes.length < prefix.length) return false;
  for (var i = 0; i < prefix.length; i++) {
    if (bytes[i] != prefix[i]) return false;
  }
  return true;
}

String? _ascii(Uint8List bytes, int offset, int length) {
  if (offset + length > bytes.length) return null;
  return String.fromCharCodes(bytes.sublist(offset, offset + length));
}

int _u16be(Uint8List bytes, int offset) =>
    (bytes[offset] << 8) | bytes[offset + 1];

int _u16le(Uint8List bytes, int offset) =>
    bytes[offset] | (bytes[offset + 1] << 8);

int _u32be(Uint8List bytes, int offset) =>
    (bytes[offset] << 24) |
    (bytes[offset + 1] << 16) |
    (bytes[offset + 2] << 8) |
    bytes[offset + 3];

int _u32le(Uint8List bytes, int offset) =>
    bytes[offset] |
    (bytes[offset + 1] << 8) |
    (bytes[offset + 2] << 16) |
    (bytes[offset + 3] << 24);

/// PNG: 8-byte signature, then the IHDR chunk (width/height as big-endian u32).
ImageSize? _pngSize(Uint8List bytes) {
  if (bytes.length < 24) return null;
  if (_ascii(bytes, 12, 4) != 'IHDR') return null;
  final width = _u32be(bytes, 16);
  final height = _u32be(bytes, 20);
  return _sane(width, height);
}

/// JPEG: walk the marker segments until a Start-Of-Frame marker.
ImageSize? _jpegSize(Uint8List bytes) {
  var offset = 2;
  while (offset + 9 < bytes.length) {
    if (bytes[offset] != 0xFF) {
      offset++;
      continue;
    }
    // Skip fill bytes (0xFF padding before a marker).
    var marker = bytes[offset + 1];
    while (marker == 0xFF && offset + 2 < bytes.length) {
      offset++;
      marker = bytes[offset + 1];
    }
    offset += 2;
    // Standalone markers without a length field.
    if (marker == 0xD8 ||
        marker == 0xD9 ||
        marker == 0x01 ||
        (marker >= 0xD0 && marker <= 0xD7)) {
      continue;
    }
    if (offset + 2 > bytes.length) return null;
    final segmentLength = _u16be(bytes, offset);
    if (segmentLength < 2) return null;
    final isStartOfFrame = marker >= 0xC0 &&
        marker <= 0xCF &&
        marker != 0xC4 && // DHT
        marker != 0xC8 && // JPG
        marker != 0xCC; // DAC
    if (isStartOfFrame) {
      if (offset + 7 >= bytes.length) return null;
      final height = _u16be(bytes, offset + 3);
      final width = _u16be(bytes, offset + 5);
      return _sane(width, height);
    }
    offset += segmentLength;
  }
  return null;
}

/// GIF: logical screen descriptor after the 6-byte signature.
ImageSize? _gifSize(Uint8List bytes) {
  if (bytes.length < 10) return null;
  return _sane(_u16le(bytes, 6), _u16le(bytes, 8));
}

/// WebP: three payload layouts (lossy VP8, lossless VP8L, extended VP8X).
ImageSize? _webpSize(Uint8List bytes) {
  if (bytes.length < 30) return null;
  final chunk = _ascii(bytes, 12, 4);
  switch (chunk) {
    case 'VP8 ':
      // Frame tag (3) + start code 0x9D 0x01 0x2A (3) + 14-bit size.
      if (bytes[23] != 0x9D || bytes[24] != 0x01 || bytes[25] != 0x2A) {
        return null;
      }
      final width = _u16le(bytes, 26) & 0x3FFF;
      final height = _u16le(bytes, 28) & 0x3FFF;
      return _sane(width, height);
    case 'VP8L':
      if (bytes[20] != 0x2F) return null;
      final bits = _u32le(bytes, 21);
      final width = (bits & 0x3FFF) + 1;
      final height = ((bits >> 14) & 0x3FFF) + 1;
      return _sane(width, height);
    case 'VP8X':
      final width = (bytes[24] | (bytes[25] << 8) | (bytes[26] << 16)) + 1;
      final height = (bytes[27] | (bytes[28] << 8) | (bytes[29] << 16)) + 1;
      return _sane(width, height);
  }
  return null;
}

/// BMP: BITMAPINFOHEADER stores signed little-endian width/height.
ImageSize? _bmpSize(Uint8List bytes) {
  if (bytes.length < 26) return null;
  final width = _u32le(bytes, 18);
  final rawHeight = _u32le(bytes, 22);
  // Negative height means a top-down bitmap.
  final height = rawHeight > 0x7FFFFFFF ? 0x100000000 - rawHeight : rawHeight;
  return _sane(width, height);
}

ImageSize? _sane(int width, int height) {
  if (width <= 0 || height <= 0) return null;
  // Guard against garbage headers producing absurd bubble sizes.
  if (width > 100000 || height > 100000) return null;
  return ImageSize(width, height);
}
