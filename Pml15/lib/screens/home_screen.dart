import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;
import 'package:permission_handler/permission_handler.dart';

import '../services/tflite_classifier.dart';
import '../utils/image_utils.dart';
import '../widgets/custom_toast.dart';

/// Layar Utama Praktikum 15 - CameraX & TFLite (Flutter Conversion)
/// Menggunakan tema Slate & Indigo dari template Pml15.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  List<CameraDescription> _cameras = [];
  CameraController? _cameraController;
  int _selectedCameraIndex = 0;

  bool _isCameraInitialized = false;
  bool _hasPermission = false;
  bool _isTorchOn = false;
  bool _isAnalysisEnabled = false;
  bool _isAnalyzingFrame = false;
  bool _isCapturing = false;

  late final TFLiteClassifier _tfClassifier;
  Uint8List? _latestAnalyzedBytes;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _tfClassifier = TFLiteClassifier();
    _initClassifierAndPermissions();
  }

  Future<void> _initClassifierAndPermissions() async {
    await _tfClassifier.loadModelAndLabels();
    await _requestAppPermissions();
  }

  Future<void> _requestAppPermissions() async {
    final cameraStatus = await Permission.camera.request();
    if (!mounted) return;

    if (cameraStatus.isGranted) {
      setState(() => _hasPermission = true);
      await _startCamera();
    } else {
      setState(() => _hasPermission = false);
      CustomToast.show(
        context,
        'Izin akses kamera ditolak',
        isError: true,
      );
    }
  }

  Future<void> _startCamera() async {
    try {
      if (_cameras.isEmpty) {
        _cameras = await availableCameras();
      }
      if (_cameras.isEmpty) {
        if (mounted) {
          CustomToast.show(context, 'Kamera tidak ditemukan', isError: true);
        }
        return;
      }

      final previousController = _cameraController;
      if (previousController != null) {
        if (previousController.value.isStreamingImages) {
          await previousController.stopImageStream();
        }
        await previousController.dispose();
      }

      final camera = _cameras[_selectedCameraIndex];
      final controller = CameraController(
        camera,
        ResolutionPreset.medium,
        enableAudio: false,
        imageFormatGroup: Platform.isAndroid
            ? ImageFormatGroup.yuv420
            : ImageFormatGroup.bgra8888,
      );

      _cameraController = controller;
      await controller.initialize();
      await controller.setFlashMode(FlashMode.off);

      if (!mounted) return;
      setState(() {
        _isCameraInitialized = true;
        _isTorchOn = false;
      });

      await controller.startImageStream(_onCameraImageAvailable);
    } catch (e) {
      if (mounted) {
        CustomToast.show(
          context,
          'Gagal memulai kamera: $e',
          isError: true,
        );
      }
    }
  }

  void _onCameraImageAvailable(CameraImage cameraImage) {
    // Backpressure strategy: lewati frame jika rekognisi nonaktif atau masih memproses frame
    if (!_isAnalysisEnabled || _isAnalyzingFrame || !mounted) return;
    _isAnalyzingFrame = true;
    unawaited(_processImageProxy(cameraImage));
  }

  Future<void> _processImageProxy(CameraImage cameraImage) async {
    try {
      if (!_isAnalysisEnabled || !mounted) return;

      final rawImage = ImageUtils.convertCameraImageToImage(cameraImage);
      if (rawImage == null) return;

      final camera = _cameras[_selectedCameraIndex];
      final isFrontCamera = camera.lensDirection == CameraLensDirection.front;
      final rotationDegrees = camera.sensorOrientation;

      final rotated = ImageUtils.rotateImage(
        rawImage,
        rotationDegrees,
        isMirrored: isFrontCamera,
      );
      final squareImage = ImageUtils.cropToSquare(rotated);

      // Klasifikasi objek menggunakan TensorFlow Lite
      final result = _tfClassifier.classify(squareImage);

      // Gambar hasil klasifikasi di atas gambar 1:1
      final annotatedBytes = await ImageUtils.drawRecognitionOnImage(
        squareImage,
        result.label,
        result.confidence,
      );

      if (!mounted || !_isAnalysisEnabled) return;
      setState(() {
        _latestAnalyzedBytes = annotatedBytes;
      });
    } catch (_) {
      // Abaikan error per-frame agar stream kamera tetap berjalan mulus
    } finally {
      _isAnalyzingFrame = false;
    }
  }

  Future<void> _toggleTorch() async {
    final controller = _cameraController;
    if (controller == null || !controller.value.isInitialized) return;

    final camera = _cameras[_selectedCameraIndex];
    if (camera.lensDirection == CameraLensDirection.front) {
      CustomToast.show(
        context,
        'Flash tidak tersedia pada kamera depan',
        isError: true,
      );
      return;
    }

    try {
      final nextState = !_isTorchOn;
      await controller.setFlashMode(
        nextState ? FlashMode.torch : FlashMode.off,
      );
      if (!mounted) return;
      setState(() => _isTorchOn = nextState);
      CustomToast.show(
        context,
        nextState ? 'FLASH ON' : 'FLASH OFF',
        isSuccess: nextState,
      );
    } catch (e) {
      if (mounted) {
        CustomToast.show(context, 'Gagal mengubah flash: $e', isError: true);
      }
    }
  }

  Future<void> _switchCamera() async {
    if (_cameras.length < 2) {
      CustomToast.show(
        context,
        'Hanya tersedia 1 kamera pada perangkat ini',
        isError: true,
      );
      return;
    }

    setState(() {
      _isCameraInitialized = false;
      _isTorchOn = false;
      _selectedCameraIndex = (_selectedCameraIndex + 1) % _cameras.length;
    });
    await _startCamera();
  }

  void _toggleAnalysis() {
    setState(() {
      _isAnalysisEnabled = !_isAnalysisEnabled;
      if (!_isAnalysisEnabled) {
        _latestAnalyzedBytes = null;
      }
    });
  }

  Future<void> _captureImage() async {
    final controller = _cameraController;
    if (controller == null || !controller.value.isInitialized) {
      CustomToast.show(context, 'Kamera belum siap.', isError: true);
      return;
    }
    if (_isCapturing) return;

    setState(() => _isCapturing = true);

    try {
      // Jika rekognisi aktif dan sudah ada hasil analisis terbaru, langsung simpan
      if (_isAnalysisEnabled && _latestAnalyzedBytes != null) {
        final saved = await ImageUtils.saveImageToPicturesPml15(
          _latestAnalyzedBytes!,
        );
        if (!mounted) return;
        if (saved) {
          CustomToast.show(
            context,
            'Foto rekognisi disimpan di Pictures/Pml15!',
            isSuccess: true,
          );
        } else {
          CustomToast.show(context, 'Gagal menyimpan gambar.', isError: true);
        }
        return;
      }

      // Ambil gambar langsung dari kamera
      final wasStreaming = controller.value.isStreamingImages;
      if (wasStreaming) {
        await controller.stopImageStream();
      }

      final xFile = await controller.takePicture();
      final rawBytes = await xFile.readAsBytes();

      if (wasStreaming && mounted) {
        await controller.startImageStream(_onCameraImageAvailable);
      }

      final decoded = img.decodeImage(rawBytes);
      if (decoded == null) {
        if (mounted) {
          CustomToast.show(context, 'Gagal memproses gambar.', isError: true);
        }
        return;
      }

      final baked = img.bakeOrientation(decoded);
      final camera = _cameras[_selectedCameraIndex];
      final isFrontCamera = camera.lensDirection == CameraLensDirection.front;
      final oriented = isFrontCamera ? img.flipHorizontal(baked) : baked;
      final squareImage = ImageUtils.cropToSquare(oriented);

      final Uint8List finalBytes;
      if (_isAnalysisEnabled) {
        final result = _tfClassifier.classify(squareImage);
        finalBytes = await ImageUtils.drawRecognitionOnImage(
          squareImage,
          result.label,
          result.confidence,
        );
      } else {
        finalBytes = ImageUtils.encodeJpg(squareImage);
      }

      final saved = await ImageUtils.saveImageToPicturesPml15(finalBytes);
      if (!mounted) return;
      if (saved) {
        final message = _isAnalysisEnabled
            ? 'Foto rekognisi disimpan di Pictures/Pml15!'
            : 'Foto disimpan di Pictures/Pml15!';
        CustomToast.show(context, message, isSuccess: true);
      } else {
        CustomToast.show(context, 'Gagal menyimpan gambar.', isError: true);
      }
    } catch (e) {
      if (mounted) {
        CustomToast.show(
          context,
          'Terjadi kesalahan saat mengambil gambar: $e',
          isError: true,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isCapturing = false);
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final controller = _cameraController;
    if (controller == null || !controller.value.isInitialized) return;

    if (state == AppLifecycleState.inactive) {
      if (controller.value.isStreamingImages) {
        controller.stopImageStream();
      }
      controller.dispose();
      _cameraController = null;
      if (mounted) setState(() => _isCameraInitialized = false);
    } else if (state == AppLifecycleState.resumed) {
      if (_hasPermission) {
        _startCamera();
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _cameraController?.dispose();
    _tfClassifier.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF8FAFC),
      appBar: AppBar(
        title: const Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Pml15',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w700,
                color: Colors.white,
              ),
            ),
            Text(
              'Teachable Machine CameraX - TFLite',
              style: TextStyle(fontSize: 11, color: Color(0xFF94A3B8)),
            ),
          ],
        ),
        backgroundColor: const Color(0xFF1E293B),
        elevation: 0,
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Header Status Card (Tema Slate & Indigo)
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: const Color(0xFFE2E8F0)),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.03),
                      blurRadius: 8,
                      offset: const Offset(0, 3),
                    ),
                  ],
                ),
                child: Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: const Color(0xFF4F46E5).withValues(alpha: 0.1),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: const Icon(
                        Icons.center_focus_strong_rounded,
                        color: Color(0xFF4F46E5),
                        size: 22,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Teachable Machine CameraX',
                            style: TextStyle(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w700,
                              color: Color(0xFF1E293B),
                            ),
                          ),
                          Text(
                            _tfClassifier.isModelLoaded
                                ? 'Model TFLite siap (${_tfClassifier.labels.length} kelas)'
                                : 'Mode fallback (letakkan model.tflite di assets/)',
                            style: const TextStyle(
                              fontSize: 11.5,
                              color: Color(0xFF64748B),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),

              // Area Preview Kamera & Hasil Analisis (1:1 Aspect Ratio)
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    // Container 1: PreviewView (Live Camera) rasio 1:1
                    Flexible(
                      child: _buildCameraPreviewCard(),
                    ),

                    // Container 2: Hasil Image Analysis & Rekognisi rasio 1:1
                    if (_isAnalysisEnabled) ...[
                      const SizedBox(height: 10),
                      Flexible(
                        child: _buildAnalysisResultCard(),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 12),

              // Bottom Controls: Tombol Toggle Rekognisi & Tombol Capture Image
              Row(
                children: [
                  Expanded(
                    child: SizedBox(
                      height: 52,
                      child: ElevatedButton.icon(
                        onPressed: _toggleAnalysis,
                        icon: Icon(
                          _isAnalysisEnabled
                              ? Icons.visibility_rounded
                              : Icons.visibility_off_rounded,
                          size: 18,
                        ),
                        label: Text(
                          _isAnalysisEnabled
                              ? 'Rekognisi: AKTIF'
                              : 'Rekognisi: NONAKTIF',
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: _isAnalysisEnabled
                              ? const Color(0xFF16A34A)
                              : const Color(0xFFDC2626),
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: SizedBox(
                      height: 52,
                      child: ElevatedButton.icon(
                        onPressed: _isCapturing ? null : _captureImage,
                        icon: _isCapturing
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : const Icon(Icons.camera_alt_rounded, size: 18),
                        label: Text(
                          _isCapturing ? 'Menyimpan...' : 'Capture Image',
                          style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF4F46E5),
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCameraPreviewCard() {
    return AspectRatio(
      aspectRatio: 1.0,
      child: Container(
        decoration: BoxDecoration(
          color: const Color(0xFF1E293B),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: const Color(0xFFE2E8F0), width: 1.5),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.06),
              blurRadius: 12,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (_isCameraInitialized && _cameraController != null)
              FittedBox(
                fit: BoxFit.cover,
                child: SizedBox(
                  width: _cameraController!.value.previewSize?.height ?? 1,
                  height: _cameraController!.value.previewSize?.width ?? 1,
                  child: CameraPreview(_cameraController!),
                ),
              )
            else if (!_hasPermission)
              Center(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.no_photography_outlined,
                        color: Colors.white70,
                        size: 40,
                      ),
                      const SizedBox(height: 10),
                      const Text(
                        'Izin kamera diperlukan',
                        style: TextStyle(color: Colors.white70, fontSize: 13),
                      ),
                      const SizedBox(height: 10),
                      ElevatedButton(
                        onPressed: _requestAppPermissions,
                        child: const Text('Izinkan Kamera'),
                      ),
                    ],
                  ),
                ),
              )
            else
              const Center(
                child: CircularProgressIndicator(color: Colors.white),
              ),

            // Overlay Tombol Flash & Ganti Kamera di bagian atas
            Positioned(
              top: 10,
              right: 10,
              left: 10,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  _OverlayControlButton(
                    icon: _isTorchOn
                        ? Icons.flash_on_rounded
                        : Icons.flash_off_rounded,
                    label: _isTorchOn ? 'Flash: ON' : 'Flash: OFF',
                    isActive: _isTorchOn,
                    onTap: _toggleTorch,
                  ),
                  const SizedBox(width: 8),
                  _OverlayControlButton(
                    icon: Icons.cameraswitch_rounded,
                    label: 'Ganti Kamera',
                    onTap: _switchCamera,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAnalysisResultCard() {
    return AspectRatio(
      aspectRatio: 1.0,
      child: Container(
        decoration: BoxDecoration(
          color: const Color(0xFF1E293B),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: const Color(0xFFE2E8F0), width: 1.5),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.06),
              blurRadius: 12,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        clipBehavior: Clip.antiAlias,
        child: _latestAnalyzedBytes != null
            ? Image.memory(
                _latestAnalyzedBytes!,
                fit: BoxFit.cover,
                gaplessPlayback: true,
              )
            : const Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    CircularProgressIndicator(color: Colors.white),
                    SizedBox(height: 8),
                    Text(
                      'Menganalisis objek...',
                      style: TextStyle(color: Colors.white70, fontSize: 12),
                    ),
                  ],
                ),
              ),
      ),
    );
  }
}

class _OverlayControlButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool isActive;
  final VoidCallback onTap;

  const _OverlayControlButton({
    required this.icon,
    required this.label,
    required this.onTap,
    this.isActive = false,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: isActive ? const Color(0xFF16A34A) : const Color(0xAA000000),
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: const Color(0x55FFFFFF)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, color: Colors.white, size: 15),
              const SizedBox(width: 5),
              Text(
                label,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
