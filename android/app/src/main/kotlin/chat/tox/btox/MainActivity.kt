package chat.tox.btox

import android.Manifest
import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import android.view.inputmethod.InputMethodManager
import android.webkit.MimeTypeMap
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Android needs this permission to show the background service
        // notification.
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) !=
                PackageManager.PERMISSION_GRANTED
        ) {
            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 0)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "btox/keyboard")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "restart" -> {
                        currentFocus?.let {
                            getSystemService(InputMethodManager::class.java).restartInput(it)
                        }
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "btox/files")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    // True if an app opened the file.
                    "open" -> {
                        val (path, name) = (call.arguments as List<*>).map { it as String }
                        result.success(open(File(path), name))
                    }
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "btox/apps")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    // Look up the name of the installed app with a given
                    // package name.
                    "label" -> result.success(label(call.arguments as String))
                    else -> result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "btox/clipboard")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    // Android 13 already displays the copied content itself.
                    "confirmsCopies" ->
                        result.success(Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU)
                    else -> result.notImplemented()
                }
            }
    }

    private fun label(app: String): String? = try {
        packageManager.getApplicationLabel(packageManager.getApplicationInfo(app, 0)).toString()
    } catch (e: PackageManager.NameNotFoundException) {
        null
    }

    private fun open(file: File, name: String): Boolean {
        val type = MimeTypeMap.getSingleton()
            .getMimeTypeFromExtension(File(name).extension.lowercase()) ?: "*/*"
        return try {
            // Throws for files outside attachments/ (only that is shared).
            val uri = FileProvider.getUriForFile(this, "$packageName.attachments", file, name)
            startActivity(
                Intent(Intent.ACTION_VIEW)
                    .setDataAndType(uri, type)
                    .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION),
            )
            true
        } catch (e: IllegalArgumentException) {
            false
        } catch (e: ActivityNotFoundException) {
            false
        }
    }
}
