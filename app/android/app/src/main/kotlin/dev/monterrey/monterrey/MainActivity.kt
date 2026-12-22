package dev.monterrey.monterrey

import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.LabeledIntent
import android.content.res.AssetFileDescriptor
import android.content.res.loader.AssetsProvider
import android.content.res.loader.ResourcesLoader
import android.content.res.loader.ResourcesProvider
import android.os.BatteryManager
import android.os.Build
import android.os.ParcelFileDescriptor
import android.graphics.Rect
import android.net.Uri
import android.provider.Settings
import android.view.InputDevice
import android.view.KeyEvent
import android.view.KeyboardShortcutGroup
import android.view.KeyboardShortcutInfo
import android.view.Menu
import android.view.MotionEvent
import android.view.PointerIcon
import android.view.View
import android.view.ViewGroup
import android.webkit.WebView
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.android.FlutterView
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterFragmentActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.monterrey/lookup")
            .setMethodCallHandler { call, result ->
                val text = call.argument<String>("text").orEmpty()
                try {
                    when (call.method) {
                        "lookUp" -> {
                            lookUp(text, call.argument<String>("fallback").orEmpty())
                            result.success(null)
                        }
                        "translate" -> result.success(translate(text))
                        "open" -> {
                            val url = Uri.parse(call.argument<String>("url").orEmpty())
                            startActivity(Intent(Intent.ACTION_VIEW, url))
                            result.success(null)
                        }
                        "clearSelection" -> {
                            webViews(window.decorView) {
                                it.evaluateJavascript("window.getSelection()?.removeAllRanges()", null)
                            }
                            result.success(null)
                        }
                        else -> result.notImplemented()
                    }
                } catch (e: ActivityNotFoundException) {
                    result.error("unavailable", "Nothing can look this up", null)
                }
            }
        // How a PDF's pages are fitted and coloured (B6.2, B6.3), cropped (B6.4) and marked (B6.6).
        supportFragmentManager.registerFragmentLifecycleCallbacks(pdfPages, true)
        pdf = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.monterrey/pdf")
            .apply { setMethodCallHandler(pdfPages::handle) }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.monterrey/fonts")
            .setMethodCallHandler { call, result ->
                if (call.method != "serve") return@setMethodCallHandler result.notImplemented()
                result.success(serveFonts(File(call.argument<String>("dir").orEmpty())))
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.monterrey/keys")
            .setMethodCallHandler { call, result ->
                if (call.method != "show") return@setMethodCallHandler result.notImplemented()
                shortcuts = call.arguments<List<Map<String, Any>>>().orEmpty().mapNotNull(::shortcut)
                result.success(null)
            }
        val pages = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.monterrey/pages")
        this.pages = pages
        pages.setMethodCallHandler { call, result ->
                when (call.method) {
                    "tapZones" -> {
                        val mode = call.argument<String>("mode")?.filter { it.isLetter() }.orEmpty()
                        val rtl = call.argument<Boolean>("rtl") == true
                        webViews(window.decorView) {
                            it.evaluateJavascript(
                                "window.__cafeTapZones && __cafeTapZones('$mode', $rtl)",
                                null,
                            )
                        }
                        result.success(null)
                    }
                    // Scrolls vertical text by a screen (vertical-taps.js);
                    // false when there's no more of the chapter.
                    "verticalTurn" -> {
                        val page = shownPage()
                        if (page == null) {
                            result.success(false)
                        } else {
                            page.evaluateJavascript(
                                "!!window.__cafeVerticalTurn && __cafeVerticalTurn(${call.arguments == true})",
                            ) { moved -> result.success(moved == "true") }
                        }
                    }
                    "watchMouse" -> {
                        mouseWatched = call.arguments == true
                        wheelTurns = false
                        result.success(null)
                    }
                    "hidePointer" -> {
                        hidePointer(call.arguments == true)
                        result.success(null)
                    }
                    else -> result.notImplemented()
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
                    // Its name (Europe/Paris) decides which day a book was
                    // finished on (B10.9).
                    "timeZone" -> result.success(java.util.TimeZone.getDefault().id)
                    else -> result.notImplemented()
                }
            }
    }

    /** The reader's keys while a book is open (B5.1), for the system's list. */
    private var shortcuts = emptyList<KeyboardShortcutInfo>()

    private fun shortcut(key: Map<String, Any>): KeyboardShortcutInfo? {
        val title = (key["title"] as? String).orEmpty()
        if (title.isEmpty()) return null
        val name = key["key"] as? String ?: return null
        val code = when (name) {
            "Right" -> KeyEvent.KEYCODE_DPAD_RIGHT
            "Left" -> KeyEvent.KEYCODE_DPAD_LEFT
            "Space" -> KeyEvent.KEYCODE_SPACE
            "Home" -> KeyEvent.KEYCODE_MOVE_HOME
            "End" -> KeyEvent.KEYCODE_MOVE_END
            "Enter" -> KeyEvent.KEYCODE_ENTER
            "Esc" -> KeyEvent.KEYCODE_ESCAPE
            "/" -> KeyEvent.KEYCODE_SLASH
            else -> KeyEvent.keyCodeFromString("KEYCODE_$name")
        }
        if (code == KeyEvent.KEYCODE_UNKNOWN) return null
        val held = (if (key["shift"] == true) KeyEvent.META_SHIFT_ON else 0) or
            (if (key["primary"] == true) KeyEvent.META_CTRL_ON else 0)
        return KeyboardShortcutInfo(title, code, held)
    }

    override fun onProvideKeyboardShortcuts(
        data: MutableList<KeyboardShortcutGroup>,
        menu: Menu?,
        deviceId: Int,
    ) {
        super.onProvideKeyboardShortcuts(data, menu, deviceId)
        if (shortcuts.isNotEmpty()) data.add(KeyboardShortcutGroup("Reading", shortcuts))
    }

    /**
     * Fonts an admin uploaded (B3.9), kept in [dir], become app assets under
     * flutter_assets/cafe-fonts/, so Readium serves them to the book like the
     * bundled fonts: it only serves the app's assets. Android 11 and later.
     */
    private fun serveFonts(dir: File): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return false
        fontLoader?.let { return true }
        val name = Regex("^(?:assets/)?flutter_assets/cafe-fonts/([0-9a-f]{16}\\.(?:ttf|otf|woff2))$")
        val provider = object : AssetsProvider {
            override fun loadAssetFd(path: String, accessMode: Int): AssetFileDescriptor? {
                val file = name.find(path)?.groupValues?.get(1)?.let { File(dir, it) }
                if (file == null || !file.isFile) return null
                val opened = ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
                return AssetFileDescriptor(opened, 0, file.length())
            }
        }
        val loader = ResourcesLoader().apply { addProvider(ResourcesProvider.empty(provider)) }
        resources.addLoaders(loader)
        applicationContext.resources.addLoaders(loader)
        fontLoader = loader
        return true
    }

    private var fontLoader: ResourcesLoader? = null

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
     * Hands [text] to the system's translator (B4.6): an app that answers
     * ACTION_TRANSLATE, or one of the translators that only take selected text.
     * False when there is none.
     */
    private fun translate(text: String): Boolean {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val translate = Intent(Intent.ACTION_TRANSLATE).putExtra(Intent.EXTRA_TEXT, text)
            // The Google app answers it with a web search, which isn't a
            // translator: text would leave the device without being asked.
            val app = packageManager.queryIntentActivities(translate, 0)
                .map { it.activityInfo }
                .firstOrNull { it.packageName != "com.google.android.googlequicksearchbox" }
            if (app != null) {
                startActivity(translate.setClassName(app.packageName, app.name))
                return true
            }
        }
        val process = Intent(Intent.ACTION_PROCESS_TEXT)
            .setType("text/plain")
            .putExtra(Intent.EXTRA_PROCESS_TEXT, text)
            .putExtra(Intent.EXTRA_PROCESS_TEXT_READONLY, true)
        val app = packageManager.queryIntentActivities(process, 0)
            .map { it.activityInfo }
            .firstOrNull { it.packageName in translators } ?: return false
        startActivity(process.setClassName(app.packageName, app.name))
        return true
    }

    private val translators = setOf(
        "com.google.android.apps.translate",
        "com.deepl.mobiletranslator",
        "com.microsoft.translator",
    )

    /** The book's pages, which are web views: the one shown and its neighbours. */
    private fun webViews(view: View, use: (WebView) -> Unit) {
        if (view is WebView) {
            use(view)
        } else if (view is ViewGroup) {
            for (i in 0 until view.childCount) webViews(view.getChildAt(i), use)
        }
    }

    /** The page on the screen, of the ones loaded beside each other. */
    private fun shownPage(): WebView? {
        var shown: WebView? = null
        var most = 0
        webViews(window.decorView) {
            val seen = Rect()
            if (it.isShown && it.getGlobalVisibleRect(seen) && seen.width() > most) {
                most = seen.width()
                shown = it
            }
        }
        return shown
    }

    private val pdfPages = PdfPages { pdf?.invokeMethod("selected", it) }
    private var pdf: MethodChannel? = null

    private var pages: MethodChannel? = null

    /** Whether a book is in front, and a scroll over its page turns it (B5.4). */
    private var mouseWatched = false
    private var wheelTurns = false
    private var mouseTold = 0L

    /**
     * A mouse or trackpad over the book's page: Android gives it to the page's
     * own view and not to Flutter, so the reader is told here.
     */
    override fun dispatchGenericMotionEvent(event: MotionEvent): Boolean {
        if (mouseWatched && event.isFromSource(InputDevice.SOURCE_CLASS_POINTER) && pageAt(event) != null) {
            when (event.actionMasked) {
                MotionEvent.ACTION_HOVER_MOVE, MotionEvent.ACTION_HOVER_ENTER ->
                    if (event.eventTime - mouseTold > 100) {
                        mouseTold = event.eventTime
                        // The answer: whether a scroll turns the page just now.
                        pages?.invokeMethod("moved", null, object : MethodChannel.Result {
                            override fun success(result: Any?) { wheelTurns = result == true }
                            override fun error(code: String, message: String?, details: Any?) {}
                            override fun notImplemented() {}
                        })
                    }
                MotionEvent.ACTION_SCROLL -> if (wheelTurns && event.metaState and KeyEvent.META_CTRL_ON == 0) {
                    pages?.invokeMethod(
                        "scrolled",
                        mapOf(
                            // A notch is 64 points, as Flutter counts it.
                            "dx" to event.getAxisValue(MotionEvent.AXIS_HSCROLL) * 64.0,
                            "dy" to -event.getAxisValue(MotionEvent.AXIS_VSCROLL) * 64.0,
                        ),
                    )
                    return true
                }
            }
        }
        return super.dispatchGenericMotionEvent(event)
    }

    /** The native view of the book's page, inside Flutter's, under [event]. */
    private fun pageAt(event: MotionEvent): View? = nativePages().firstOrNull {
        val at = IntArray(2)
        it.getLocationInWindow(at)
        event.x >= at[0] && event.x < at[0] + it.width && event.y >= at[1] && event.y < at[1] + it.height
    }

    private fun nativePages(): List<View> {
        fun flutter(view: View): FlutterView? = when (view) {
            is FlutterView -> view
            is ViewGroup -> (0 until view.childCount).firstNotNullOfOrNull { flutter(view.getChildAt(it)) }
            else -> null
        }
        val root = flutter(window.decorView) ?: return emptyList()
        return (0 until root.childCount).map(root::getChildAt).filter { it is ViewGroup && it.isShown }
    }

    /** The pointers of the page's views before they were hidden. */
    private var pointers: List<Pair<View, PointerIcon?>>? = null

    private fun hidePointer(hide: Boolean) {
        val shown = pointers
        if (hide == (shown != null)) return
        if (shown != null) {
            for ((view, icon) in shown) view.pointerIcon = icon
            pointers = null
            return
        }
        val views = nativePages().toMutableList()
        webViews(window.decorView) { views += it }
        pointers = views.map { it to it.pointerIcon }
        val none = PointerIcon.getSystemIcon(this, PointerIcon.TYPE_NULL)
        for (view in views) view.pointerIcon = none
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
