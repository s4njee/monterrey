package dev.monterrey.monterrey

import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.LabeledIntent
import android.os.BatteryManager
import android.os.Build
import android.net.Uri
import android.provider.Settings
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterFragmentActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.monterrey/lookup")
            .setMethodCallHandler { call, result ->
                if (call.method != "lookUp") return@setMethodCallHandler result.notImplemented()
                val text = call.argument<String>("text").orEmpty()
                val fallback = call.argument<String>("fallback").orEmpty()
                try {
                    lookUp(text, fallback)
                    result.success(null)
                } catch (e: ActivityNotFoundException) {
                    result.error("unavailable", "Nothing can look this up", null)
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.monterrey/device")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    // The battery level for the reader's clock (TAB-8), which
                    // hides the status bar. -1 where it isn't known.
                    "battery" -> {
                        val battery = getSystemService(BATTERY_SERVICE) as? BatteryManager
                        result.success(
                            battery?.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY) ?: -1,
                        )
                    }
                    // Android 16 ignores orientation requests on large
                    // screens, so the rotation lock (TAB-6) asks first.
                    "sdk" -> result.success(Build.VERSION.SDK_INT)
                    // The name the server shows for this device (PR-3).
                    "model" -> result.success(deviceModel())
                    else -> result.notImplemented()
                }
            }
    }

    /**
     * The device's name as Settings > About shows it ("Galaxy Tab S9"), which
     * the owner may have changed. Without one, the maker and model: Build.MODEL
     * alone is often a code such as "SM-X710".
     */
    private fun deviceModel(): String {
        val named = Settings.Global.getString(contentResolver, Settings.Global.DEVICE_NAME)
        if (!named.isNullOrBlank()) return named.trim()
        val maker = Build.MANUFACTURER.replaceFirstChar { it.uppercase() }
        return if (Build.MODEL.startsWith(Build.MANUFACTURER, ignoreCase = true)) {
            Build.MODEL
        } else {
            "$maker ${Build.MODEL}"
        }
    }

    /**
     * Android has no system dictionary. Selected text goes to the apps that
     * handle it (dictionaries, Translate) with the same PROCESS_TEXT intent the
     * system text menu uses, offered beside Wiktionary in the browser, since
     * those apps aren't always dictionaries. With none installed, Wiktionary
     * opens straight away.
     */
    private fun lookUp(text: String, fallback: String) {
        val wiktionary = Intent(Intent.ACTION_VIEW, Uri.parse(fallback))
        val process = Intent(Intent.ACTION_PROCESS_TEXT)
            .setType("text/plain")
            .putExtra(Intent.EXTRA_PROCESS_TEXT, text)
            .putExtra(Intent.EXTRA_PROCESS_TEXT_READONLY, true)
        val apps = packageManager.queryIntentActivities(process, 0)
            .filter { it.activityInfo.packageName != packageName }
        if (apps.isEmpty()) {
            startActivity(wiktionary)
            return
        }
        // Named for what it does rather than as the browser that opens it,
        // where the chooser shows such names (newer ones show the app).
        val browser = packageManager.resolveActivity(wiktionary, 0)
        val labelled = if (browser == null) wiktionary else LabeledIntent(
            wiktionary,
            browser.activityInfo.packageName,
            "Wiktionary",
            browser.iconResource,
        )
        startActivity(
            Intent.createChooser(process, "Look up “$text”")
                .putExtra(Intent.EXTRA_INITIAL_INTENTS, arrayOf(labelled)),
        )
    }
}
