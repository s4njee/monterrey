package dev.monterrey.monterrey

import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.Intent
import android.content.pm.LabeledIntent
import android.content.res.AssetFileDescriptor
import android.content.res.loader.AssetsProvider
import android.content.res.loader.ResourcesLoader
import android.content.res.loader.ResourcesProvider
import android.os.BatteryManager
import android.os.Build
import android.os.Bundle
import android.os.ParcelFileDescriptor
import android.os.PowerManager
import android.graphics.Rect
import android.net.Uri
import android.provider.OpenableColumns
import android.provider.Settings
import android.view.DragEvent
import android.view.InputDevice
import android.view.KeyEvent
import android.view.KeyboardShortcutGroup
import android.view.KeyboardShortcutInfo
import android.view.Menu
import android.view.MotionEvent
import android.view.PointerIcon
import android.view.View
import android.view.ViewGroup
import android.webkit.MimeTypeMap
import android.webkit.WebView
import android.widget.TextView
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.android.FlutterView
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.UUID
import java.util.concurrent.Executors
import org.json.JSONObject
import org.json.JSONTokener

class MainActivity : FlutterFragmentActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        files = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.monterrey/files").apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "ready" -> {
                        filesReady = true
                        result.success(waiting.toList())
                        waiting.clear()
                    }
                    "drag" -> {
                        (call.arguments as? String)?.let(::dragText)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }
        voice?.close()
        voice = BookVoice(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        widget = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.monterrey/widget").apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "ready" -> {
                        widgetReady = true
                        result.success(tapped)
                        tapped = null
                    }
                    "show" -> {
                        ContinueWidget.show(applicationContext, call.arguments())
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        }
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
                    // Players in the book's pages (B15.6, media.js).
                    "shown", "quiet" -> {
                        val path = (call.arguments as? String)?.let(JSONObject::quote)
                        val script = if (path != null) "window.__cafeShown && __cafeShown($path)"
                        else "window.__cafeQuiet && __cafeQuiet()"
                        webViews(window.decorView) { it.evaluateJavascript(script, null) }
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
                    // Where a pencil is (pencil.js): the page answers with text.
                    "pencil" -> pencil(call, result)
                    // A drawing just tapped (drawings.js).
                    "drawing" -> askPage("window.__cafeDrawing ? __cafeDrawing() : 'none'", result)
                    // The ruler, scrolling and held taps (aids.js), in the
                    // page on the screen or in every one.
                    "aid" -> {
                        val ask = call.argument<String>("ask") ?: "{}"
                        val script = "window.__cafeAid ? __cafeAid($ask) : ''"
                        if (call.argument<Boolean>("all") == true) {
                            webViews(window.decorView) { it.evaluateJavascript(script, null) }
                            result.success("")
                        } else {
                            askPage(script, result)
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
                    // Battery Saver, and how warm the device is on iOS's scale
                    // of 0 to 3 (B16.2, B16.9).
                    "savingPower" -> {
                        val power = getSystemService(POWER_SERVICE) as? PowerManager
                        result.success(power?.isPowerSaveMode ?: false)
                    }
                    "heat" -> {
                        val power = getSystemService(POWER_SERVICE) as? PowerManager
                        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q || power == null) {
                            result.success(null)
                        } else {
                            result.success(
                                when (power.currentThermalStatus) {
                                    PowerManager.THERMAL_STATUS_NONE -> 0
                                    PowerManager.THERMAL_STATUS_LIGHT,
                                    PowerManager.THERMAL_STATUS_MODERATE -> 1
                                    PowerManager.THERMAL_STATUS_SEVERE -> 2
                                    else -> 3
                                },
                            )
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Not the same files again when Android brings the app back.
        val again = intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY != 0
        if (savedInstanceState == null && !again) {
            takeFiles(intent)
            takeBook(intent)
        }
        findViewById<View>(android.R.id.content).setOnDragListener(::filesDragged)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        takeFiles(intent)
        takeBook(intent)
    }

    /** Reads PDFs aloud (B15.5). */
    private var voice: BookVoice? = null

    override fun onDestroy() {
        voice?.close()
        voice = null
        copying.shutdown()
        super.onDestroy()
    }

    /** The Continue reading widget (B12.7), and a book tapped on it before the app was ready. */
    private var widget: MethodChannel? = null
    private var widgetReady = false
    private var tapped: String? = null

    private fun takeBook(intent: Intent) {
        if (intent.action != ContinueWidget.READ) return
        val book = intent.getStringExtra(ContinueWidget.BOOK) ?: return
        if (widgetReady) widget?.invokeMethod("open", book) else tapped = book
    }

    /** Books from other apps (B11.2, B11.3): lib/data/incoming_files.dart takes them. */
    private var files: MethodChannel? = null
    private var filesReady = false
    private val waiting = mutableListOf<Map<String, Any>>()
    private val copying = Executors.newSingleThreadExecutor()

    private fun takeFiles(intent: Intent) {
        @Suppress("DEPRECATION") // the typed one is broken on Android 13
        val uris: List<Uri?> = when (intent.action) {
            Intent.ACTION_VIEW -> listOf(intent.data)
            Intent.ACTION_SEND -> listOf(intent.getParcelableExtra(Intent.EXTRA_STREAM))
            Intent.ACTION_SEND_MULTIPLE -> intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM).orEmpty()
            else -> return
        }
        copyFiles(uris.filterNotNull(), shared = intent.action != Intent.ACTION_VIEW)
    }

    /**
     * Copies what [uris] lead to into the cache, since permission to read them ends,
     * and tells the app. Only another app's content: a file:// address, or a provider
     * of our own, could be a trick to have the app hand over its own files.
     */
    private fun copyFiles(uris: List<Uri>, shared: Boolean, done: () -> Unit = {}) {
        copying.execute {
            val copied = uris
                .filter { it.scheme == "content" && it.authority?.startsWith(packageName) == false }
                .mapNotNull { uri ->
                    val folder = File(cacheDir, "incoming/${UUID.randomUUID()}")
                    try {
                        folder.mkdirs()
                        val name = nameOf(uri)
                        val file = File(folder, name)
                        val input = contentResolver.openInputStream(uri) ?: return@mapNotNull null
                        input.use { from -> file.outputStream().use { from.copyTo(it) } }
                        mapOf("path" to file.path, "name" to name, "shared" to shared)
                    } catch (_: Exception) { // whatever the other app's provider throws
                        folder.deleteRecursively()
                        null
                    }
                }
            runOnUiThread {
                done()
                if (filesReady) files?.invokeMethod("opened", copied) else waiting += copied
            }
        }
    }

    private fun nameOf(uri: Uri): String {
        val shown = try {
            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
                ?.use { if (it.moveToFirst()) it.getString(0) else null }
        } catch (_: Exception) {
            null
        }
        val name = (shown ?: uri.lastPathSegment.orEmpty())
            .substringAfterLast('/').replace(Regex("[\\p{Cntrl}\\\\:]"), "_").trim('.', ' ').takeLast(120)
        if (name.contains('.')) return name
        val type = contentResolver.getType(uri)
        val extension = MimeTypeMap.getSingleton().getExtensionFromMimeType(type)
        return name.ifEmpty { "Book" } + if (extension == null) "" else ".$extension"
    }

    /** Files dropped on the app from another window. */
    private fun filesDragged(view: View, event: DragEvent): Boolean = when (event.action) {
        DragEvent.ACTION_DRAG_STARTED -> event.localState == null && event.clipDescription.let {
            it != null && (0 until it.mimeTypeCount).any { i -> !it.getMimeType(i).startsWith("text/") }
        }
        DragEvent.ACTION_DROP -> {
            val clip = event.clipData
            val uris = (0 until clip.itemCount).mapNotNull { clip.getItemAt(it).uri }
            val permission = requestDragAndDropPermissions(event)
            if (uris.isNotEmpty()) copyFiles(uris, shared = true) { permission?.release() }
            uris.isNotEmpty()
        }
        else -> true
    }

    /** A quote held in the app goes with the finger, to be dropped in another one. */
    private fun dragText(text: String) {
        val root = window.decorView
        val density = resources.displayMetrics.density
        val shown = TextView(this).apply {
            this.text = text
            maxLines = 4
            setTextColor(0xFF221C15.toInt())
            setBackgroundColor(0xF2F7F1E3.toInt())
            val pad = (12 * density).toInt()
            setPadding(pad, pad, pad, pad)
            measure(
                View.MeasureSpec.makeMeasureSpec((260 * density).toInt(), View.MeasureSpec.AT_MOST),
                View.MeasureSpec.makeMeasureSpec(0, View.MeasureSpec.UNSPECIFIED),
            )
            layout(0, 0, measuredWidth, measuredHeight)
        }
        root.startDragAndDrop(
            ClipData.newPlainText("Quote", text),
            View.DragShadowBuilder(shown),
            root, // so a quote dropped back here isn't taken for a file
            View.DRAG_FLAG_GLOBAL,
        )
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
            "=" -> KeyEvent.KEYCODE_EQUALS
            "-" -> KeyEvent.KEYCODE_MINUS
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

    private fun pencil(call: MethodCall, result: MethodChannel.Result) {
        val page = shownPage()
        val step = call.argument<String>("step").orEmpty().filter { it.isLetter() }
        if (page == null || page.width == 0 || page.height == 0) return result.success("")
        val corner = IntArray(2).also(page::getLocationInWindow)
        val density = resources.displayMetrics.density
        val x = (call.argument<Double>("x")!! * density - corner[0]) / page.width
        val y = (call.argument<Double>("y")!! * density - corner[1]) / page.height
        askPage(
            "window.__cafePencil ? __cafePencil('$step', $x * innerWidth, $y * innerHeight) : ''",
            result,
        )
    }

    /** Runs a script in the page on the screen, and answers with the text it gives. */
    private fun askPage(script: String, result: MethodChannel.Result) {
        val page = shownPage() ?: return result.success("")
        page.evaluateJavascript(script) { answer ->
            result.success(runCatching { JSONTokener(answer).nextValue() as? String }.getOrNull().orEmpty())
        }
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
