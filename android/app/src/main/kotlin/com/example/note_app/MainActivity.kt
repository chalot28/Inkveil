package com.example.note_app

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterFragmentActivity() {
    private val updaterChannel = "inkveil/updater"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, updaterChannel)
            .setMethodCallHandler { call, result ->
                if (call.method == "installApk") {
                    val path = call.argument<String>("path")
                    if (path.isNullOrBlank()) {
                        result.error("INVALID_PATH", "Missing APK path", null)
                        return@setMethodCallHandler
                    }
                    try {
                        val status = launchApkInstaller(path)
                        result.success(status)
                    } catch (e: Exception) {
                        result.error("INSTALL_ERROR", e.message ?: "Failed to launch APK installer", null)
                    }
                } else {
                    result.notImplemented()
                }
            }
    }

    private fun launchApkInstaller(filePath: String): String {
        val apkFile = File(filePath).canonicalFile
        val allowedDir = File(cacheDir, "inkveil_updates").canonicalFile
        if (!apkFile.exists() || !apkFile.path.startsWith(allowedDir.path + File.separator)) {
            throw IllegalArgumentException("APK file not found or outside update cache")
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            !packageManager.canRequestPackageInstalls()
        ) {
            val settingsIntent = Intent(
                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                Uri.parse("package:$packageName")
            ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            startActivity(settingsIntent)
            return "needs_permission"
        }

        val apkUri = FileProvider.getUriForFile(
            this,
            "${packageName}.update_provider",
            apkFile
        )
        val installIntent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(apkUri, "application/vnd.android.package-archive")
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        startActivity(installIntent)
        return "launched"
    }
}
