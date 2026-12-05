import 'dart:typed_data';
import 'package:flutter/services.dart' show rootBundle;
import 'package:image/image.dart' as img;
import 'package:tflite_flutter/tflite_flutter.dart';

/// Menyimpan hasil klasifikasi objek dari TensorFlow Lite.
class ClassificationResult {
  final String label;
  final double confidence;

  const ClassificationResult({
    required this.label,
    required this.confidence,
  });
}

/// Pembungkus [Interpreter] TensorFlow Lite untuk klasifikasi gambar secara lokal.
/// Dikonversi dari TFLiteClassifier.kt pada modul Pemrograman Mobile Lanjut.
class TFLiteClassifier {
  final String modelFileName;
  final String labelFileName;

  Interpreter? _interpreter;
  final List<String> _labels = [];
  bool isModelLoaded = false;

  int inputWidth = 224;
  int inputHeight = 224;
  bool isQuantized = false;

  TFLiteClassifier({
    this.modelFileName = 'assets/model.tflite',
    this.labelFileName = 'assets/labels.txt',
  });

  List<String> get labels => List.unmodifiable(_labels);

  /// Memuat daftar label dan model TensorFlow Lite dari folder assets.
  Future<void> loadModelAndLabels() async {
    try {
      await _loadLabels();
      await _loadModel();
      isModelLoaded = true;
    } catch (_) {
      isModelLoaded = false;
    }
  }

  Future<void> _loadLabels() async {
    _labels.clear();
    try {
      final rawLabels = await rootBundle.loadString(labelFileName);
      final lines = rawLabels.split(RegExp(r'\r?\n'));
      final indexPrefix = RegExp(r'^\d+\s+');

      for (final line in lines) {
        final trimmed = line.trim();
        if (trimmed.isNotEmpty) {
          final cleanLabel = trimmed.replaceFirst(indexPrefix, '');
          _labels.add(cleanLabel);
        }
      }
    } catch (_) {
      // Abaikan error membaca file, akan menggunakan label cadangan di bawah.
    }

    if (_labels.isEmpty) {
      _labels.addAll(['Mouse', 'Laptop', 'Laki-laki', 'Berhijab']);
    }
  }

  Future<void> _loadModel() async {
    final options = InterpreterOptions()..threads = 4;
    final tflite = await Interpreter.fromAsset(modelFileName, options: options);
    _interpreter = tflite;

    final inputTensor = tflite.getInputTensor(0);
    final inputShape = inputTensor.shape;
    if (inputShape.length >= 4) {
      inputHeight = inputShape[1];
      inputWidth = inputShape[2];
    }
    isQuantized = inputTensor.type == TensorType.uint8;
  }

  /// Menjalankan inferensi klasifikasi pada [image] yang sudah di-crop 1:1.
  ClassificationResult classify(img.Image image) {
    final tflite = _interpreter;
    if (tflite == null || !isModelLoaded) {
      return const ClassificationResult(
        label: 'Letakkan model.tflite di folder assets',
        confidence: 0.0,
      );
    }

    final resized = img.copyResize(
      image,
      width: inputWidth,
      height: inputHeight,
      interpolation: img.Interpolation.linear,
    );

    final Object inputBuffer;
    if (isQuantized) {
      final bytes = Uint8List(inputWidth * inputHeight * 3);
      var offset = 0;
      for (var y = 0; y < inputHeight; y++) {
        for (var x = 0; x < inputWidth; x++) {
          final pixel = resized.getPixel(x, y);
          bytes[offset++] = pixel.r.toInt();
          bytes[offset++] = pixel.g.toInt();
          bytes[offset++] = pixel.b.toInt();
        }
      }
      inputBuffer = bytes;
    } else {
      final floats = Float32List(inputWidth * inputHeight * 3);
      var offset = 0;
      for (var y = 0; y < inputHeight; y++) {
        for (var x = 0; x < inputWidth; x++) {
          final pixel = resized.getPixel(x, y);
          floats[offset++] = (pixel.r.toDouble() - 127.5) / 127.5;
          floats[offset++] = (pixel.g.toDouble() - 127.5) / 127.5;
          floats[offset++] = (pixel.b.toDouble() - 127.5) / 127.5;
        }
      }
      inputBuffer = floats.buffer;
    }

    final outputTensor = tflite.getOutputTensor(0);
    final numClasses = outputTensor.shape[1];
    final isOutputQuantized = outputTensor.type == TensorType.uint8;

    var maxIndex = 0;
    var maxConfidence = -1.0;

    if (isOutputQuantized) {
      final outputScores = [List<int>.filled(numClasses, 0)];
      tflite.run(inputBuffer, outputScores);
      for (var i = 0; i < numClasses; i++) {
        final score = outputScores[0][i] / 255.0;
        if (score > maxConfidence) {
          maxConfidence = score;
          maxIndex = i;
        }
      }
    } else {
      final outputScores = [List<double>.filled(numClasses, 0.0)];
      tflite.run(inputBuffer, outputScores);
      for (var i = 0; i < numClasses; i++) {
        final score = outputScores[0][i];
        if (score > maxConfidence) {
          maxConfidence = score;
          maxIndex = i;
        }
      }
    }

    final label = (maxIndex >= 0 && maxIndex < _labels.length)
        ? _labels[maxIndex]
        : 'Kelas #$maxIndex';

    return ClassificationResult(label: label, confidence: maxConfidence);
  }

  /// Menutup interpreter untuk membebaskan memori perangkat.
  void close() {
    _interpreter?.close();
    _interpreter = null;
  }
}
