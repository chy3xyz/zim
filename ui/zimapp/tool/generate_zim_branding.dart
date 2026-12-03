import 'dart:io';
import 'dart:typed_data';

import 'package:image/image.dart' as img;

const _blueTop = (0x16, 0x77, 0xFF);
const _blueBottom = (0x0B, 0x4E, 0xD8);

img.Image _mark(int size) {
  final image = img.Image(width: size, height: size, numChannels: 4);
  final radius = size * 0.22;
  for (var y = 0; y < size; y++) {
    final t = y / (size - 1);
    final r = (_blueTop.$1 + (_blueBottom.$1 - _blueTop.$1) * t).round();
    final g = (_blueTop.$2 + (_blueBottom.$2 - _blueTop.$2) * t).round();
    final b = (_blueTop.$3 + (_blueBottom.$3 - _blueTop.$3) * t).round();
    for (var x = 0; x < size; x++) {
      final dx = x < radius
          ? radius - x
          : (x > size - radius ? x - (size - radius) : 0.0);
      final dy = y < radius
          ? radius - y
          : (y > size - radius ? y - (size - radius) : 0.0);
      if (dx * dx + dy * dy <= radius * radius) {
        image.setPixelRgba(x, y, r, g, b, 255);
      }
    }
  }

  final white = img.ColorRgba8(255, 255, 255, 255);
  final marginX = size * 0.22;
  final marginY = size * 0.27;
  final x0 = marginX.round();
  final x1 = (size - marginX).round();
  final y0 = marginY.round();
  final y1 = (size - marginY).round();
  final bar = (size * 0.105).round();

  img.fillRect(image, x1: x0, y1: y0, x2: x1, y2: y0 + bar, color: white);
  img.fillRect(image, x1: x0, y1: y1 - bar, x2: x1, y2: y1, color: white);
  img.fillPolygon(
    image,
    vertices: [
      img.Point(x1 - bar, y0 + bar),
      img.Point(x1, y0 + bar),
      img.Point(x0, y1 - bar),
      img.Point(x0 + bar, y1 - bar),
    ],
    color: white,
  );
  return image;
}

img.Image _resize(img.Image master, int size) => img.copyResize(master,
    width: size, height: size, interpolation: img.Interpolation.cubic);

void _write(String path, List<int> bytes) {
  final file = File(path);
  file.parent.createSync(recursive: true);
  file.writeAsBytesSync(bytes);
  stdout.writeln('wrote $path');
}

void _writePng(String path, img.Image master, int size) {
  _write(path, img.encodePng(_resize(master, size)));
}

void _writeWebp(String path, img.Image master, int size) {
  _write(path, img.encodeWebP(_resize(master, size), quality: 92));
}

void _writeIco(String path, img.Image master, List<int> sizes) {
  final pngs = [for (final s in sizes) img.encodePng(_resize(master, s))];
  final header = BytesBuilder();
  final data = ByteData(6);
  data.setUint16(0, 0, Endian.little);
  data.setUint16(2, 1, Endian.little);
  data.setUint16(4, sizes.length, Endian.little);
  header.add(data.buffer.asUint8List());
  var offset = 6 + sizes.length * 16;
  for (var i = 0; i < sizes.length; i++) {
    final entry = ByteData(16);
    entry.setUint8(0, sizes[i] >= 256 ? 0 : sizes[i]);
    entry.setUint8(1, sizes[i] >= 256 ? 0 : sizes[i]);
    entry.setUint8(2, 0);
    entry.setUint8(3, 0);
    entry.setUint16(4, 1, Endian.little);
    entry.setUint16(6, 32, Endian.little);
    entry.setUint32(8, pngs[i].length, Endian.little);
    entry.setUint32(12, offset, Endian.little);
    header.add(entry.buffer.asUint8List());
    offset += pngs[i].length;
  }
  for (final png in pngs) {
    header.add(png);
  }
  _write(path, header.toBytes());
}

void main() {
  final master = _mark(1024);

  // Admin: sidebar logo, favicon and PWA icons.
  for (final size in [512, 192, 128, 64, 32]) {
    _writePng('../admin/public/icons/icon-$size.png', master, size);
  }
  _writePng('../admin/public/icons/icon.png', master, 512);
  _writeIco('../admin/public/favicon.ico', master, [16, 32, 48, 64]);

  // Flutter web + PWA.
  for (final size in [192, 512]) {
    _writePng('web/icons/Icon-$size.png', master, size);
    _writePng('web/icons/Icon-maskable-$size.png', master, size);
  }
  _writePng('web/favicon.png', master, 32);

  // Android launcher icons.
  const android = {
    48: 'android/app/src/main/res/mipmap-mdpi/ic_launcher.png',
    72: 'android/app/src/main/res/mipmap-hdpi/ic_launcher.png',
    96: 'android/app/src/main/res/mipmap-xhdpi/ic_launcher.png',
    144: 'android/app/src/main/res/mipmap-xxhdpi/ic_launcher.png',
    192: 'android/app/src/main/res/mipmap-xxxhdpi/ic_launcher.png',
  };
  android.forEach((size, path) => _writePng(path, master, size));

  // iOS + macOS app icons.
  final iosDir = Directory('ios/Runner/Assets.xcassets/AppIcon.appiconset');
  if (iosDir.existsSync()) {
    final pattern = RegExp(r'Icon-App-(\d+)x\d+@(\d+)x\.png$');
    for (final file in iosDir.listSync().whereType<File>()) {
      final match = pattern.firstMatch(file.path);
      if (match == null) continue;
      final size = int.parse(match.group(1)!) * int.parse(match.group(2)!);
      _writePng(file.path, master, size);
    }
  }
  final macosDir = Directory('macos/Runner/Assets.xcassets/AppIcon.appiconset');
  if (macosDir.existsSync()) {
    final pattern = RegExp(r'app_icon_(\d+)\.png$');
    for (final file in macosDir.listSync().whereType<File>()) {
      final match = pattern.firstMatch(file.path);
      if (match == null) continue;
      _writePng(file.path, master, int.parse(match.group(1)!));
    }
  }

  // In-app login and splash marks.
  _writeWebp('openim_common/assets/images/ic_login_logo.webp', master, 512);
  _writeWebp('openim_common/assets/images/ic_splash_logo.webp', master, 512);
}
