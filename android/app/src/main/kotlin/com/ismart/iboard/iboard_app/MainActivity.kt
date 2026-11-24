package com.ismart.iboard.iboard_app

import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.pdf.PdfRenderer
import android.os.Build
import android.os.ParcelFileDescriptor
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors
import java.util.zip.ZipFile
import kotlin.math.roundToInt

class MainActivity : FlutterActivity() {
    private val pdfWorker = Executors.newSingleThreadExecutor()
    private val apkWorker = Executors.newSingleThreadExecutor()

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "iboard/android_maintenance")
            .setMethodCallHandler { call, result ->
                val worker = when (call.method) {
                    "validateApk" -> apkWorker
                    "renderPdfPage" -> pdfWorker
                    else -> { result.notImplemented(); return@setMethodCallHandler }
                }
                worker.execute {
                    try {
                        val path = File(requireNotNull(call.argument<String>("path"))).canonicalFile
                        val value = when (call.method) {
                            "validateApk" -> {
                                validateApk(path, requireNotNull(call.argument<Int>("versionCode")))
                                null
                            }
                            else -> renderPdfPage(path,
                                File(requireNotNull(call.argument<String>("output"))).canonicalFile,
                                requireNotNull(call.argument<Int>("page")),
                                requireNotNull(call.argument<Int>("maxEdge")))
                        }
                        runOnUiThread { result.success(value) }
                    } catch (e: Exception) {
                        runOnUiThread { result.error("maintenance_failed", e.message, null) }
                    } catch (_: OutOfMemoryError) {
                        runOnUiThread { result.error("maintenance_memory", "設備記憶體不足", null) }
                    }
                }
            }
    }

    @Suppress("DEPRECATION")
    private fun validateApk(file: File, expectedCode: Int) {
        require(file.isFile && file.length() > 0) { "找不到完整的安裝包" }
        val flags = if (Build.VERSION.SDK_INT >= 28) PackageManager.GET_SIGNING_CERTIFICATES
            else PackageManager.GET_SIGNATURES
        val installed = packageManager.getPackageInfo(packageName, flags)
        val archive = packageManager.getPackageArchiveInfo(file.path, flags)
            ?: error("安裝包損壞或無法讀取")
        require(archive.packageName == installed.packageName) { "安裝包的應用程式 ID 不符" }
        require(versionCode(archive) == expectedCode.toLong() && versionCode(archive) > versionCode(installed)) {
            "安裝包構建號與發布資訊不符，或低於已安裝版本"
        }
        val info = archive.applicationInfo ?: error("安裝包缺少應用程式資訊")
        require(info.minSdkVersion <= Build.VERSION.SDK_INT) { "此安裝包不支援設備的 Android 版本" }
        val installedSigners = signers(installed)
        require(installedSigners.isNotEmpty() && installedSigners == signers(archive)) { "安裝包與已安裝版本的簽名不符" }
        val supported = Build.SUPPORTED_ABIS.toSet()
        ZipFile(file).use { zip ->
            val abis = mutableSetOf<String>()
            val entries = zip.entries()
            while (entries.hasMoreElements()) {
                val name = entries.nextElement().name
                if (name.startsWith("lib/") && name.endsWith("/libflutter.so")) {
                    val abi = name.split('/')[1]
                    if (zip.getEntry("lib/$abi/libapp.so") != null) abis.add(abi)
                }
            }
            require(abis.any { it in supported }) { "此安裝包不支援設備的 CPU 架構，或缺少 Flutter 程式庫" }
        }
    }

    @Suppress("DEPRECATION")
    private fun versionCode(info: PackageInfo) = if (Build.VERSION.SDK_INT >= 28)
        info.longVersionCode else info.versionCode.toLong()

    @Suppress("DEPRECATION")
    private fun signers(info: PackageInfo): Set<String> {
        val signatures = if (Build.VERSION.SDK_INT >= 28) info.signingInfo?.apkContentsSigners else info.signatures
        return signatures?.map { it.toCharsString() }?.toSet().orEmpty()
    }

    private fun renderPdfPage(input: File, output: File, index: Int, maxEdge: Int): Map<String, Int> {
        require(index >= 0 && maxEdge in 320..1600) { "PDF 頁面參數無效" }
        val descriptor = ParcelFileDescriptor.open(input, ParcelFileDescriptor.MODE_READ_ONLY)
        val renderer = try { PdfRenderer(descriptor) } catch (e: Exception) { descriptor.close(); throw e }
        renderer.use { pdf ->
            require(index < pdf.pageCount) { "PDF 頁碼超出範圍" }
            pdf.openPage(index).use { page ->
                val scale = minOf(2.0, maxEdge.toDouble() / maxOf(page.width, page.height))
                val bitmap = Bitmap.createBitmap(maxOf(1, (page.width * scale).roundToInt()),
                    maxOf(1, (page.height * scale).roundToInt()), Bitmap.Config.ARGB_8888)
                try {
                    bitmap.eraseColor(android.graphics.Color.WHITE)
                    page.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                    output.outputStream().use { check(bitmap.compress(Bitmap.CompressFormat.PNG, 100, it)) }
                } finally {
                    bitmap.recycle()
                }
            }
            return mapOf("pageCount" to pdf.pageCount)
        }
    }

    override fun onDestroy() {
        apkWorker.shutdown()
        pdfWorker.shutdown()
        super.onDestroy()
    }
}
