package com.example.pml14

import android.content.ContentValues
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.media.ExifInterface
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import org.opencv.android.OpenCVLoader
import org.opencv.android.Utils
import org.opencv.core.Core
import org.opencv.core.CvType
import org.opencv.core.Mat
import org.opencv.core.MatOfByte
import org.opencv.core.MatOfInt
import org.opencv.core.Rect
import org.opencv.core.Size
import org.opencv.imgcodecs.Imgcodecs
import org.opencv.imgproc.Imgproc
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val channelName = "pml14/opencv"
    private val cameraExecutor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    private val openCvReady: Boolean by lazy {
        try {
            System.loadLibrary("opencv_java4")
            true
        } catch (_: UnsatisfiedLinkError) {
            try {
                OpenCVLoader.initDebug()
            } catch (_: UnsatisfiedLinkError) {
                false
            }
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "isOpenCvReady" -> {
                        result.success(openCvReady)
                    }

                    "sobelFrame" -> {
                        if (!openCvReady) {
                            result.error("OPENCV_UNAVAILABLE", "Gagal menginisialisasi OpenCV", null)
                            return@setMethodCallHandler
                        }
                        val yPlane = call.argument<ByteArray>("yPlane")
                        val width = call.argument<Int>("width")
                        val height = call.argument<Int>("height")
                        val bytesPerRow = call.argument<Int>("bytesPerRow") ?: width
                        val rotationDegrees = call.argument<Int>("rotationDegrees") ?: 0
                        val isFrontCamera = call.argument<Boolean>("isFrontCamera") ?: false

                        if (yPlane == null || width == null || height == null || bytesPerRow == null) {
                            result.error("INVALID_ARGUMENT", "Parameter frame tidak lengkap", null)
                            return@setMethodCallHandler
                        }

                        cameraExecutor.execute {
                            try {
                                val outputBytes = processLiveSobelFrame(
                                    yPlane = yPlane,
                                    width = width,
                                    height = height,
                                    bytesPerRow = bytesPerRow,
                                    rotationDegrees = rotationDegrees,
                                    isFrontCamera = isFrontCamera,
                                )
                                mainHandler.post { result.success(outputBytes) }
                            } catch (e: Exception) {
                                mainHandler.post {
                                    result.error("PROCESS_FAILED", e.message, null)
                                }
                            }
                        }
                    }

                    "sobelPhoto" -> {
                        if (!openCvReady) {
                            result.error("OPENCV_UNAVAILABLE", "Gagal menginisialisasi OpenCV", null)
                            return@setMethodCallHandler
                        }
                        val inputPath = call.argument<String>("inputPath")
                        if (inputPath.isNullOrBlank()) {
                            result.error("INVALID_ARGUMENT", "Path gambar wajib diisi", null)
                            return@setMethodCallHandler
                        }

                        cameraExecutor.execute {
                            try {
                                val savedUri = processAndSaveSobelPhoto(inputPath)
                                mainHandler.post { result.success(savedUri) }
                            } catch (e: Exception) {
                                mainHandler.post {
                                    result.error("PROCESS_FAILED", e.message, null)
                                }
                            }
                        }
                    }

                    "savePhotoToGallery" -> {
                        val inputPath = call.argument<String>("inputPath")
                        if (inputPath.isNullOrBlank()) {
                            result.error("INVALID_ARGUMENT", "Path gambar wajib diisi", null)
                            return@setMethodCallHandler
                        }

                        cameraExecutor.execute {
                            try {
                                val savedUri = saveFileToMediaStore(inputPath)
                                mainHandler.post { result.success(savedUri) }
                            } catch (e: Exception) {
                                mainHandler.post {
                                    result.error("SAVE_FAILED", e.message, null)
                                }
                            }
                        }
                    }

                    else -> result.notImplemented()
                }
            }
    }

    override fun onDestroy() {
        super.onDestroy()
        cameraExecutor.shutdown()
    }

    private fun processLiveSobelFrame(
        yPlane: ByteArray,
        width: Int,
        height: Int,
        bytesPerRow: Int,
        rotationDegrees: Int,
        isFrontCamera: Boolean,
    ): ByteArray {
        val paddedMat = Mat(height, bytesPerRow, CvType.CV_8UC1)
        paddedMat.put(0, 0, yPlane)

        val grayMat = if (bytesPerRow > width) {
            val roi = Mat(paddedMat, Rect(0, 0, width, height))
            val cloned = roi.clone()
            roi.release()
            paddedMat.release()
            cloned
        } else {
            paddedMat
        }

        val rotatedMat = Mat()
        when ((rotationDegrees % 360 + 360) % 360) {
            90 -> Core.rotate(grayMat, rotatedMat, Core.ROTATE_90_CLOCKWISE)
            180 -> Core.rotate(grayMat, rotatedMat, Core.ROTATE_180)
            270 -> Core.rotate(grayMat, rotatedMat, Core.ROTATE_90_COUNTERCLOCKWISE)
            else -> grayMat.copyTo(rotatedMat)
        }
        grayMat.release()

        val orientedMat = if (isFrontCamera) {
            val flipped = Mat()
            Core.flip(rotatedMat, flipped, 1)
            rotatedMat.release()
            flipped
        } else {
            rotatedMat
        }

        val croppedMat = cropMatTo43(orientedMat)
        if (croppedMat !== orientedMat) {
            orientedMat.release()
        }

        val targetWidth = 480
        val targetHeight = (croppedMat.rows() * (targetWidth.toFloat() / croppedMat.cols()))
            .toInt()
            .coerceAtLeast(1)
        val scaledMat = if (croppedMat.cols() == targetWidth && croppedMat.rows() == targetHeight) {
            croppedMat
        } else {
            val resized = Mat()
            Imgproc.resize(croppedMat, resized, Size(targetWidth.toDouble(), targetHeight.toDouble()))
            croppedMat.release()
            resized
        }

        val gradX = Mat()
        val gradY = Mat()
        val absGradX = Mat()
        val absGradY = Mat()
        val sobelMat = Mat()
        val encoded = MatOfByte()
        val params = MatOfInt(Imgcodecs.IMWRITE_JPEG_QUALITY, 75)

        try {
            // Hitung gradien Sobel horizontal (dx=1, dy=0) dan vertikal (dx=0, dy=1)
            Imgproc.Sobel(scaledMat, gradX, CvType.CV_16S, 1, 0)
            Imgproc.Sobel(scaledMat, gradY, CvType.CV_16S, 0, 1)
            Core.convertScaleAbs(gradX, absGradX)
            Core.convertScaleAbs(gradY, absGradY)
            Core.addWeighted(absGradX, 0.5, absGradY, 0.5, 0.0, sobelMat)

            Imgcodecs.imencode(".jpg", sobelMat, encoded, params)
            return encoded.toArray()
        } finally {
            scaledMat.release()
            gradX.release()
            gradY.release()
            absGradX.release()
            absGradY.release()
            sobelMat.release()
            encoded.release()
            params.release()
        }
    }

    private fun processAndSaveSobelPhoto(inputPath: String): String {
        val rawBitmap = BitmapFactory.decodeFile(inputPath)
            ?: throw IllegalStateException("Gambar tidak dapat dibaca: $inputPath")

        val rotationDegrees = readExifRotationDegrees(inputPath)
        val rotated = rotateBitmap(rawBitmap, rotationDegrees, isLivePreview = false)
        if (rotated !== rawBitmap) {
            rawBitmap.recycle()
        }

        val squared = cropTo43(rotated)
        if (squared !== rotated) {
            rotated.recycle()
        }

        val edgeBitmap = applySobelEdgeDetection(squared, squared.width)
        squared.recycle()

        try {
            return saveBitmapToMediaStore(edgeBitmap)
        } finally {
            edgeBitmap.recycle()
            File(inputPath).delete()
        }
    }

    private fun readExifRotationDegrees(path: String): Int {
        val exif = ExifInterface(path)
        return when (exif.getAttributeInt(
            ExifInterface.TAG_ORIENTATION,
            ExifInterface.ORIENTATION_NORMAL,
        )) {
            ExifInterface.ORIENTATION_ROTATE_90 -> 90
            ExifInterface.ORIENTATION_ROTATE_180 -> 180
            ExifInterface.ORIENTATION_ROTATE_270 -> 270
            else -> 0
        }
    }

    private fun rotateBitmap(bitmap: Bitmap, degrees: Int, isLivePreview: Boolean): Bitmap {
        val matrix = Matrix().apply {
            if (degrees != 0) postRotate(degrees.toFloat())
            if (isLivePreview) {
                postScale(-1f, 1f, bitmap.width / 2f, bitmap.height / 2f)
            }
        }
        return if (matrix.isIdentity) {
            bitmap
        } else {
            Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, matrix, true)
        }
    }

    private fun cropTo43(bitmap: Bitmap): Bitmap {
        val targetRatio = 4.0 / 3.0
        val currentRatio = bitmap.width.toDouble() / bitmap.height.toDouble()
        val newWidth: Int
        val newHeight: Int
        if (currentRatio > targetRatio) {
            newHeight = bitmap.height
            newWidth = (newHeight * targetRatio).toInt()
        } else {
            newWidth = bitmap.width
            newHeight = (newWidth / targetRatio).toInt()
        }
        val x = (bitmap.width - newWidth) / 2
        val y = (bitmap.height - newHeight) / 2
        return if (x == 0 && y == 0 && newWidth == bitmap.width && newHeight == bitmap.height) {
            bitmap
        } else {
            Bitmap.createBitmap(bitmap, x, y, newWidth, newHeight)
        }
    }

    private fun cropMatTo43(mat: Mat): Mat {
        val targetRatio = 4.0 / 3.0
        val width = mat.cols()
        val height = mat.rows()
        val currentRatio = width.toDouble() / height.toDouble()
        val newWidth: Int
        val newHeight: Int
        if (currentRatio > targetRatio) {
            newHeight = height
            newWidth = (newHeight * targetRatio).toInt()
        } else {
            newWidth = width
            newHeight = (newWidth / targetRatio).toInt()
        }
        val x = (width - newWidth) / 2
        val y = (height - newHeight) / 2
        return if (x == 0 && y == 0 && newWidth == width && newHeight == height) {
            mat
        } else {
            val roi = Mat(mat, Rect(x, y, newWidth, newHeight))
            val cloned = roi.clone()
            roi.release()
            cloned
        }
    }

    private fun applySobelEdgeDetection(bitmap: Bitmap, targetWidth: Int): Bitmap {
        val targetHeight = (bitmap.height * (targetWidth.toFloat() / bitmap.width))
            .toInt()
            .coerceAtLeast(1)
        val scaled = if (bitmap.width == targetWidth && bitmap.height == targetHeight) {
            bitmap
        } else {
            Bitmap.createScaledBitmap(bitmap, targetWidth, targetHeight, false)
        }

        val mat = Mat()
        val gray = Mat()
        val gradX = Mat()
        val gradY = Mat()
        val absGradX = Mat()
        val absGradY = Mat()
        val sobelMat = Mat()
        val resultMat = Mat()

        try {
            Utils.bitmapToMat(scaled, mat)
            Imgproc.cvtColor(mat, gray, Imgproc.COLOR_RGBA2GRAY)
            // Hitung gradien Sobel horizontal (dx=1, dy=0) dan vertikal (dx=0, dy=1)
            Imgproc.Sobel(gray, gradX, CvType.CV_16S, 1, 0)
            Imgproc.Sobel(gray, gradY, CvType.CV_16S, 0, 1)
            Core.convertScaleAbs(gradX, absGradX)
            Core.convertScaleAbs(gradY, absGradY)
            // Gabungkan gradien X dan Y: 0.5 * absGradX + 0.5 * absGradY
            Core.addWeighted(absGradX, 0.5, absGradY, 0.5, 0.0, sobelMat)
            Imgproc.cvtColor(sobelMat, resultMat, Imgproc.COLOR_GRAY2RGBA)

            val resultBitmap = Bitmap.createBitmap(
                scaled.width,
                scaled.height,
                Bitmap.Config.ARGB_8888,
            )
            Utils.matToBitmap(resultMat, resultBitmap)
            return resultBitmap
        } finally {
            if (scaled !== bitmap) {
                scaled.recycle()
            }
            mat.release()
            gray.release()
            gradX.release()
            gradY.release()
            absGradX.release()
            absGradY.release()
            sobelMat.release()
            resultMat.release()
        }
    }

    private fun saveBitmapToMediaStore(bitmap: Bitmap): String {
        val name = "PML-${SimpleDateFormat("yyyyMMddHHmmssSSS", Locale.US).format(Date())}"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val cv = ContentValues().apply {
                put(MediaStore.MediaColumns.DISPLAY_NAME, name)
                put(MediaStore.MediaColumns.MIME_TYPE, "image/jpeg")
                put(MediaStore.Images.Media.RELATIVE_PATH, "Pictures/PML")
            }
            val uri = contentResolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, cv)
                ?: throw IllegalStateException("Gagal membuat file MediaStore")
            contentResolver.openOutputStream(uri)?.use { stream ->
                if (!bitmap.compress(Bitmap.CompressFormat.JPEG, 100, stream)) {
                    throw IllegalStateException("Gagal menyimpan foto")
                }
            } ?: throw IllegalStateException("Gagal membuka output stream MediaStore")
            return uri.toString()
        } else {
            @Suppress("DEPRECATION")
            val dir = File(
                Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_PICTURES),
                "PML",
            )
            if (!dir.exists()) dir.mkdirs()
            val file = File(dir, "$name.jpg")
            FileOutputStream(file).use { stream ->
                if (!bitmap.compress(Bitmap.CompressFormat.JPEG, 100, stream)) {
                    throw IllegalStateException("Gagal menyimpan foto")
                }
            }
            return file.toURI().toString()
        }
    }

    private fun saveFileToMediaStore(inputPath: String): String {
        val sourceFile = File(inputPath)
        if (!sourceFile.exists()) {
            throw IllegalStateException("File foto tidak ditemukan: $inputPath")
        }
        val name = "PML-${SimpleDateFormat("yyyyMMddHHmmssSSS", Locale.US).format(Date())}"
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val cv = ContentValues().apply {
                    put(MediaStore.MediaColumns.DISPLAY_NAME, name)
                    put(MediaStore.MediaColumns.MIME_TYPE, "image/jpeg")
                    put(MediaStore.Images.Media.RELATIVE_PATH, "Pictures/PML")
                }
                val uri = contentResolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, cv)
                    ?: throw IllegalStateException("Gagal membuat file MediaStore")
                contentResolver.openOutputStream(uri)?.use { out ->
                    FileInputStream(sourceFile).use { input ->
                        input.copyTo(out)
                    }
                } ?: throw IllegalStateException("Gagal membuka output stream MediaStore")
                return uri.toString()
            } else {
                @Suppress("DEPRECATION")
                val dir = File(
                    Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_PICTURES),
                    "PML",
                )
                if (!dir.exists()) dir.mkdirs()
                val destFile = File(dir, "$name.jpg")
                sourceFile.copyTo(destFile, overwrite = true)
                return destFile.toURI().toString()
            }
        } finally {
            sourceFile.delete()
        }
    }
}
