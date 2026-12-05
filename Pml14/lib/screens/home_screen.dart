import 'dart:async';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../widgets/custom_toast.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  static const _opencvChannel = MethodChannel('pml14/opencv');

  CameraController? _controller;
  List<CameraDescription> _cameras = const [];
  int _cameraIndex = 0;
  bool _torchOn = false;
  bool _edgeDetection = false;
  bool _busy = false;
  bool _isProcessingFrame = false;
  bool _permissionDenied = false;
  Uint8List? _edgeFrameBytes;
  int _cameraRequest = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _checkOpenCv();
    _startCamera();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _disposeController();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) {
      if (state == AppLifecycleState.resumed) {
        _startCamera();
      }
      return;
    }

    if (state == AppLifecycleState.inactive || state == AppLifecycleState.paused) {
      _disposeController();
    } else if (state == AppLifecycleState.resumed) {
      _startCamera();
    }
  }

  Future<void> _checkOpenCv() async {
    try {
      final ready = await _opencvChannel.invokeMethod<bool>('isOpenCvReady') ?? false;
      if (!ready && mounted) {
        CustomToast.show(context, 'Gagal menginisialisasi OpenCV', isError: true);
      }
    } on PlatformException {
      if (mounted) {
        CustomToast.show(context, 'Gagal menginisialisasi OpenCV', isError: true);
      }
    }
  }

  Future<void> _disposeController() async {
    final oldController = _controller;
    _controller = null;
    if (oldController != null) {
      if (oldController.value.isStreamingImages) {
        try {
          await oldController.stopImageStream();
        } catch (_) {}
      }
      await oldController.dispose();
    }
  }

  Future<void> _startCamera() async {
    final request = ++_cameraRequest;
    try {
      final cameras = _cameras.isNotEmpty ? _cameras : await availableCameras();
      if (cameras.isEmpty) {
        throw CameraException('no_camera', 'Kamera tidak tersedia');
      }
      final selectedCamera = cameras[_cameraIndex % cameras.length];

      await _disposeController();
      if (!mounted || request != _cameraRequest) return;

      final controller = CameraController(
        selectedCamera,
        ResolutionPreset.medium,
        enableAudio: false,
        imageFormatGroup: ImageFormatGroup.yuv420,
      );
      await controller.initialize();

      if (!mounted || request != _cameraRequest) {
        await controller.dispose();
        return;
      }

      _torchOn = false;
      setState(() {
        _cameras = cameras;
        _controller = controller;
        _permissionDenied = false;
      });

      if (_edgeDetection) {
        await _startEdgeStream(controller);
      }
    } on CameraException catch (error) {
      if (!mounted || request != _cameraRequest) return;
      final isPermissionError = error.code.toLowerCase().contains('accessdenied') ||
          error.code.toLowerCase().contains('permission');
      setState(() {
        _permissionDenied = isPermissionError;
      });
      CustomToast.show(
        context,
        isPermissionError
            ? 'Aplikasi membutuhkan izin kamera'
            : 'Gagal memulai kamera: ${error.description ?? error.code}',
        isError: true,
      );
    }
  }

  Future<void> _startEdgeStream(CameraController controller) async {
    if (!controller.value.isInitialized || controller.value.isStreamingImages) {
      return;
    }
    try {
      await controller.startImageStream(_onCameraImage);
    } on CameraException catch (error) {
      if (mounted) {
        CustomToast.show(
          context,
          'Gagal memulai deteksi tepi: ${error.description ?? error.code}',
          isError: true,
        );
      }
    }
  }

  Future<void> _stopEdgeStream(CameraController? controller) async {
    if (controller == null || !controller.value.isStreamingImages) return;
    try {
      await controller.stopImageStream();
    } catch (_) {}
  }

  Future<void> _onCameraImage(CameraImage image) async {
    final controller = _controller;
    if (!_edgeDetection ||
        _isProcessingFrame ||
        _busy ||
        !mounted ||
        controller == null ||
        image.planes.isEmpty) {
      return;
    }

    _isProcessingFrame = true;
    try {
      final yPlane = image.planes[0];
      final bytes = await _opencvChannel.invokeMethod<Uint8List>('sobelFrame', {
        'yPlane': yPlane.bytes,
        'width': image.width,
        'height': image.height,
        'bytesPerRow': yPlane.bytesPerRow,
        'rotationDegrees': controller.description.sensorOrientation,
        'isFrontCamera':
            controller.description.lensDirection == CameraLensDirection.front,
      });
      if (mounted && _edgeDetection && bytes != null) {
        setState(() {
          _edgeFrameBytes = bytes;
        });
      }
    } catch (_) {
      // Abaikan frame yang gagal agar stream real-time tetap lancar
    } finally {
      _isProcessingFrame = false;
    }
  }

  Future<void> _toggleFlash() async {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;
    if (controller.description.lensDirection != CameraLensDirection.back) {
      CustomToast.show(context, 'Flash hanya tersedia di kamera belakang');
      return;
    }

    final nextTorch = !_torchOn;
    try {
      await controller.setFlashMode(nextTorch ? FlashMode.torch : FlashMode.off);
      if (!mounted) return;
      setState(() => _torchOn = nextTorch);
      CustomToast.show(context, nextTorch ? 'Lampu ON' : 'Lampu OFF');
    } on CameraException catch (error) {
      if (mounted) {
        CustomToast.show(
          context,
          'Flash gagal: ${error.description ?? error.code}',
          isError: true,
        );
      }
    }
  }

  Future<void> _switchCamera() async {
    if (_cameras.length < 2 || _busy) return;
    final currentDirection = _controller?.description.lensDirection;
    final targetDirection = currentDirection == CameraLensDirection.front
        ? CameraLensDirection.back
        : CameraLensDirection.front;
    final targetIndex = _cameras.indexWhere(
      (camera) => camera.lensDirection == targetDirection,
    );
    setState(() {
      _cameraIndex = targetIndex >= 0
          ? targetIndex
          : (_cameraIndex + 1) % _cameras.length;
      _edgeFrameBytes = null;
    });
    await _startCamera();
  }

  Future<void> _onToggleEdgeDetection(bool value) async {
    setState(() {
      _edgeDetection = value;
      if (!value) {
        _edgeFrameBytes = null;
      }
    });

    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;
    if (value) {
      await _startEdgeStream(controller);
    } else {
      await _stopEdgeStream(controller);
    }
  }

  Future<void> _takePhoto() async {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized || _busy) return;

    setState(() => _busy = true);
    try {
      if (controller.value.isStreamingImages) {
        await _stopEdgeStream(controller);
      }

      final photo = await controller.takePicture();
      final method = _edgeDetection ? 'sobelPhoto' : 'savePhotoToGallery';
      final savedUri = await _opencvChannel.invokeMethod<String>(method, {
        'inputPath': photo.path,
      });

      if (mounted) {
        CustomToast.show(
          context,
          'Berhasil mengambil foto: $savedUri',
          isSuccess: true,
        );
      }
    } on CameraException catch (error) {
      if (mounted) {
        CustomToast.show(
          context,
          'Gagal mengambil foto: ${error.description ?? error.code}',
          isError: true,
        );
      }
    } on PlatformException catch (error) {
      if (mounted) {
        CustomToast.show(
          context,
          'Gagal mengambil foto: ${error.message ?? error.code}',
          isError: true,
        );
      }
    } catch (error) {
      if (mounted) {
        CustomToast.show(context, 'Gagal mengambil foto: $error', isError: true);
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
        if (_edgeDetection && _controller != null) {
          unawaited(_startEdgeStream(_controller!));
        }
      }
    }
  }

  Widget _buildViewFinder(bool ready) {
    final controller = _controller;
    return AspectRatio(
      aspectRatio: 4 / 3,
      child: Container(
        color: const Color(0xFF42A5F5),
        child: ClipRect(
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (ready && controller != null)
                _buildCameraPreview(controller)
              else if (_permissionDenied)
                Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text(
                        'Aplikasi membutuhkan izin kamera',
                        style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 12),
                      ElevatedButton(
                        onPressed: _startCamera,
                        child: const Text('Izinkan Kamera'),
                      ),
                    ],
                  ),
                )
              else
                const Center(
                  child: CircularProgressIndicator(color: Colors.white),
                ),
              if (_edgeDetection)
                Container(
                  color: Colors.black,
                  child: _edgeFrameBytes != null
                      ? Image.memory(
                          _edgeFrameBytes!,
                          fit: BoxFit.cover,
                          gaplessPlayback: true,
                        )
                      : const Center(
                          child: CircularProgressIndicator(color: Colors.white),
                        ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCameraPreview(CameraController controller) {
    final isPortrait =
        MediaQuery.of(context).orientation == Orientation.portrait;
    final previewRatio = controller.value.aspectRatio;
    final childRatio = isPortrait ? (1 / previewRatio) : previewRatio;

    return FittedBox(
      fit: BoxFit.cover,
      child: SizedBox(
        width: 100,
        height: 100 / childRatio,
        child: CameraPreview(controller),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ready = _controller?.value.isInitialized ?? false;

    return Scaffold(
      appBar: AppBar(title: const Text('Pml14')),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(8, 8, 8, 16),
          child: Column(
            children: [
              _buildViewFinder(ready),
              const SizedBox(height: 8),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    FloatingActionButton.small(
                      heroTag: 'flash',
                      backgroundColor: const Color(0xFF4FC3F7),
                      foregroundColor: Colors.black87,
                      elevation: 2,
                      shape: const CircleBorder(),
                      onPressed: ready ? _toggleFlash : null,
                      child: Icon(
                        _torchOn
                            ? Icons.flashlight_on
                            : Icons.wb_iridescent_outlined,
                      ),
                    ),
                    Container(
                      height: 40,
                      padding: const EdgeInsets.only(left: 10, right: 4),
                      color: const Color(0xFF7986CB),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Text(
                            'Edge Detection',
                            style: TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.bold,
                              fontSize: 14,
                            ),
                          ),
                          const SizedBox(width: 4),
                          Switch(
                            value: _edgeDetection,
                            onChanged: _onToggleEdgeDetection,
                            activeThumbColor: const Color(0xFFFFF176),
                            activeTrackColor: Colors.white70,
                            inactiveThumbColor: const Color(0xFFFFF176),
                            inactiveTrackColor: Colors.white,
                          ),
                        ],
                      ),
                    ),
                    FloatingActionButton.small(
                      heroTag: 'camera',
                      backgroundColor: const Color(0xFF4FC3F7),
                      foregroundColor: Colors.black87,
                      elevation: 2,
                      shape: const CircleBorder(),
                      onPressed: ready ? _switchCamera : null,
                      child: const Icon(Icons.autorenew),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              ElevatedButton(
                onPressed: (ready && !_busy) ? _takePhoto : null,
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF6750A4),
                  foregroundColor: Colors.white,
                  shape: const StadiumBorder(),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 24,
                    vertical: 12,
                  ),
                ),
                child: _busy
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Text(
                        'TAKE PHOTO',
                        style: TextStyle(fontWeight: FontWeight.w600),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
