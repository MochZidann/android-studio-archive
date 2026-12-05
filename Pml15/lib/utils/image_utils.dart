import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:gal/gal.dart';
import 'package:image/image.dart' as img;

/// Utilitas pemrosesan gambar kamera, anotasi hasil rekognisi, dan penyimpanan galeri.
/// Dikonversi dari ImageUtils.kt pada modul Pemrograman Mobile Lanjut.
class ImageUtils {
  /// Mengonversi [CameraImage] (YUV420 / BGRA8888) menjadi [img.Image].
  static img.Image? convertCameraImageToImage(CameraImage cameraImage) {
    if (cameraImage.format.group == ImageFormatGroup.yuv420) {
      return _convertYuv420ToImage(cameraImage);
    } else if (cameraImage.format.group == ImageFormatGroup.bgra8888) {
      return _convertBgra8888ToImage(cameraImage);
    }
    return null;
  }

  static img.Image _convertBgra8888ToImage(CameraImage cameraImage) {
    final plane = cameraImage.planes[0];
    return img.Image.fromBytes(
      width: cameraImage.width,
      height: cameraImage.height,
      bytes: plane.bytes.buffer,
      order: img.ChannelOrder.bgra,
      rowStride: plane.bytesPerRow,
    );
  }

  static img.Image _convertYuv420ToImage(CameraImage cameraImage) {
    final width = cameraImage.width;
    final height = cameraImage.height;

    final yPlane = cameraImage.planes[0];
    final uPlane = cameraImage.planes[1];
    final vPlane = cameraImage.planes[2];

    final yBytes = yPlane.bytes;
    final uBytes = uPlane.bytes;
    final vBytes = vPlane.bytes;

    final yRowStride = yPlane.bytesPerRow;
    final uvRowStride = uPlane.bytesPerRow;
    final uvPixelStride = uPlane.bytesPerPixel ?? 1;

    final image = img.Image(width: width, height: height);

    for (var y = 0; y < height; y++) {
      final yRowOffset = y * yRowStride;
      final uvRowOffset = (y >> 1) * uvRowStride;

      for (var x = 0; x < width; x++) {
        final yIndex = yRowOffset + x;
        final uvIndex = uvRowOffset + (x >> 1) * uvPixelStride;

        final yp = yBytes[yIndex] & 0xff;
        final up = (uBytes[uvIndex] & 0xff) - 128;
        final vp = (vBytes[uvIndex] & 0xff) - 128;

        final r = (yp + 1.402 * vp).round().clamp(0, 255);
        final g = (yp - 0.344136 * up - 0.714136 * vp).round().clamp(0, 255);
        final b = (yp + 1.772 * up).round().clamp(0, 255);

        image.setPixelRgb(x, y, r, g, b);
      }
    }

    return image;
  }

  /// Memutar gambar sesuai sudut [degrees] dan mencerminkan jika [isMirrored] true.
  static img.Image rotateImage(
    img.Image image,
    int degrees, {
    bool isMirrored = false,
  }) {
    var result = image;
    if (degrees != 0) {
      result = img.copyRotate(result, angle: degrees);
    }
    if (isMirrored) {
      result = img.flipHorizontal(result);
    }
    return result;
  }

  /// Memotong gambar menjadi rasio 1:1 (persegi) di bagian tengah.
  static img.Image cropToSquare(img.Image image) {
    final width = image.width;
    final height = image.height;
    if (width == height) return image;

    final dim = math.min(width, height);
    final x = (width - dim) ~/ 2;
    final y = (height - dim) ~/ 2;
    return img.copyCrop(image, x: x, y: y, width: dim, height: dim);
  }

  /// Menggambar kotak label hasil rekognisi & titik indikator hijau di atas gambar,
  /// lalu mengembalikan bytes JPEG siap tampil / simpan.
  static Future<Uint8List> drawRecognitionOnImage(
    img.Image source,
    String label,
    double confidence,
  ) async {
    final width = source.width;
    final height = source.height;

    final rgbaBytes = source.getBytes(order: img.ChannelOrder.rgba);
    final immutableBuffer = await ui.ImmutableBuffer.fromUint8List(rgbaBytes);
    final descriptor = ui.ImageDescriptor.raw(
      immutableBuffer,
      width: width,
      height: height,
      pixelFormat: ui.PixelFormat.rgba8888,
    );
    final codec = await descriptor.instantiateCodec();
    final frame = await codec.getNextFrame();
    final uiImage = frame.image;

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);

    // Gambar bitmap asli ke canvas
    canvas.drawImage(uiImage, Offset.zero, Paint());

    // Tentukan teks label dan persentase keyakinan
    final displayText = confidence > 0
        ? '$label (${(confidence * 100).toStringAsFixed(1)}%)'
        : label;

    final double textSize = (width * 0.045).clamp(24.0, 54.0);
    final double paddingHorizontal = textSize * 0.7;
    final double paddingVertical = textSize * 0.5;

    final textPainter = TextPainter(
      text: TextSpan(
        text: displayText,
        style: TextStyle(
          color: Colors.white,
          fontSize: textSize,
          fontWeight: FontWeight.bold,
        ),
      ),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout(maxWidth: width - 48.0);

    const double margin = 24.0;
    final double dotRadius = textSize * 0.22;
    final double dotSpace = dotRadius * 2 + paddingHorizontal * 0.6;

    final double left = margin;
    final double top = margin;
    final double right = math.min(
      left + textPainter.width + dotSpace + paddingHorizontal * 2,
      width - margin,
    );
    final double bottom = top + textPainter.height + paddingVertical * 2;

    // Latar belakang hitam 70% transparan (#B3000000)
    final bgPaint = Paint()
      ..color = const Color(0xB3000000)
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    canvas.drawRRect(
      RRect.fromLTRBR(left, top, right, bottom, const Radius.circular(16)),
      bgPaint,
    );

    // Indikator status titik hijau (#4CAF50)
    final dotPaint = Paint()
      ..color = const Color(0xFF4CAF50)
      ..style = PaintingStyle.fill
      ..isAntiAlias = true;

    final double dotCenterX = left + paddingHorizontal * 0.6 + dotRadius;
    final double dotCenterY = top + (bottom - top) / 2;
    canvas.drawCircle(Offset(dotCenterX, dotCenterY), dotRadius, dotPaint);

    // Render teks nama objek
    final double textStartX =
        dotCenterX + dotRadius + paddingHorizontal * 0.6;
    final double textStartY = top + paddingVertical;
    textPainter.paint(canvas, Offset(textStartX, textStartY));

    final picture = recorder.endRecording();
    final annotatedUiImage = await picture.toImage(width, height);
    final byteData = await annotatedUiImage.toByteData(
      format: ui.ImageByteFormat.rawRgba,
    );

    uiImage.dispose();
    annotatedUiImage.dispose();
    descriptor.dispose();
    immutableBuffer.dispose();
    codec.dispose();

    final annotatedRgba = byteData!.buffer.asUint8List();
    final annotatedImg = img.Image.fromBytes(
      width: width,
      height: height,
      bytes: annotatedRgba.buffer,
      order: img.ChannelOrder.rgba,
    );

    return Uint8List.fromList(img.encodeJpg(annotatedImg, quality: 95));
  }

  /// Mengonversi [img.Image] langsung menjadi bytes JPEG kualitas 95%.
  static Uint8List encodeJpg(img.Image image) {
    return Uint8List.fromList(img.encodeJpg(image, quality: 95));
  }

  /// Menyimpan gambar JPEG ke galeri pada folder/album Pictures/Pml15.
  static Future<bool> saveImageToPicturesPml15(Uint8List jpegBytes) async {
    try {
      final hasAccess = await Gal.hasPermission(toAlbum: true);
      if (!hasAccess) {
        final granted = await Gal.requestPermission(toAlbum: true);
        if (!granted) return false;
      }
      final filename = 'Pml15_${DateTime.now().millisecondsSinceEpoch}';
      await Gal.putImageBytes(jpegBytes, album: 'Pml15', name: filename);
      return true;
    } catch (_) {
      return false;
    }
  }
}
