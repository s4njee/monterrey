package dev.monterrey.monterrey

import android.animation.Animator
import android.animation.AnimatorListenerAdapter
import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Color
import android.graphics.ColorMatrixColorFilter
import android.graphics.Paint
import android.graphics.PointF
import android.graphics.RectF
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.View
import androidx.fragment.app.Fragment
import androidx.fragment.app.FragmentManager
import com.github.barteksc.pdfviewer.PDFView
import com.github.barteksc.pdfviewer.numberOf
import com.github.barteksc.pdfviewer.util.FitPolicy
import com.shockwave.pdfium.PdfiumCore
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.lang.reflect.Proxy
import kotlin.concurrent.thread
import kotlin.math.abs
import org.readium.adapter.pdfium.navigator.PdfiumDocumentFragment

/**
 * What the reader asks of a PDF's pages that flutter_readium 0.10.1 doesn't
 * pass on (backlog B6.1–B6.4, B6.6). Readium offers a listener that sets up its PDF
 * view before the file loads, and the plugin leaves it empty; without it every
 * page fills the width, so in landscape most of it is off the screen. The
 * listener is put in place here as Readium's fragment is created.
 *
 * If a later version keeps the listener somewhere else, pages fill the width
 * again and nothing else changes.
 */
class PdfPages(
    /** Tells the app what was done with selected text. */
    private val chosen: (Map<String, Any?>) -> Unit,
) : FragmentManager.FragmentLifecycleCallbacks() {
    enum class Fit {
        /** Whole pages, one to a screen. */
        PAGE,

        /** Pages as wide as the screen, one after the other. */
        WIDTH,

        /** One long column, as Readium lays it out. */
        SCROLL,
    }

    private var fit = Fit.PAGE

    /** What's shown of each page (B6.4), or null for all of it. */
    private var crop: PageCrop? = null
    private var fragment: PdfiumDocumentFragment? = null
    private var selection: PdfSelection? = null
    private var text: PdfText? = null
    private var marks: List<PdfMark> = emptyList()
    private var actions: List<Pair<String, String>> = emptyList()

    /** The app's calls on `dev.monterrey/pdf`; pdf_engine.dart makes them. */
    fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "look" -> {
                fit = when (call.argument<String>("fit")) {
                    "width" -> Fit.WIDTH
                    "scroll" -> Fit.SCROLL
                    else -> Fit.PAGE
                }
                colours = call.argument<List<Double>>("colours")?.map { it.toFloat() }?.toFloatArray()
                around = call.argument<Number>("around")?.toInt() ?: Color.WHITE
                shown?.let(::tint)
                val next = PageCrop.parse(call.argument("crop"))
                if (next != crop) {
                    crop = next
                    fragment?.let(::reload)
                }
                result.success(null)
            }
            "open" -> {
                close()
                text = call.argument<String>("path")?.takeIf { PdfText.available }?.let {
                    // A file Android's library can't open can still be read, without its text.
                    runCatching { PdfText(it) }.getOrNull()
                }
                actions = call.argument<List<Map<String, String>>>("actions").orEmpty()
                    .map { it.getValue("id") to it.getValue("title") }
                result.success(text != null)
            }
            "close" -> {
                close()
                result.success(null)
            }
            "marks" -> {
                marks = call.argument<List<Map<String, Any?>>>("marks").orEmpty().map { mark ->
                    PdfMark(
                        mark["id"] as String, (mark["page"] as Number).toInt(), (mark["colour"] as Number).toInt(),
                        mark["underline"] == true,
                        (mark["rects"] as List<*>).map { line ->
                            val sides = (line as List<*>).map { (it as Number).toFloat() }
                            RectF(sides[0], sides[1], sides[2], sides[3])
                        },
                    )
                }
                selection?.marks = marks
                result.success(null)
            }
            "tap" -> result.success(tapped(call.argument<Double>("x")!!, call.argument<Double>("y")!!))
            "pencil" -> {
                val at = shown?.let { inView(it, call.argument<Double>("x")!!, call.argument<Double>("y")!!) }
                result.success(at != null && selection?.pencil(call.argument<String>("step")!!, at.x, at.y) == true)
            }
            "turn" -> result.success(
                turn(call.argument<Boolean>("forward") == true, call.argument<Boolean>("animated") == true),
            )
            "text" -> result.success(runCatching { text?.page(call.argument<Int>("page")!!) }.getOrNull())
            // Where a part of that text is, line by line (B15.5).
            "lines" -> result.success(
                runCatching {
                    text?.lines(call.argument<Int>("page")!!, call.argument<Int>("start")!!, call.argument<Int>("end")!!)
                        ?.map { listOf(it.left, it.top, it.right, it.bottom).map(Float::toDouble) }
                }.getOrNull().orEmpty(),
            )
            "draw" -> {
                val path = call.argument<String>("path")!!
                val pages = call.argument<List<Int>>("pages")!!
                val width = call.argument<Int>("width")!!
                val main = Handler(Looper.getMainLooper())
                thread(name = "pdf-draw") {
                    val drawn = runCatching { PdfText.draw(path, pages, width) }
                    main.post {
                        drawn.fold(result::success) { result.error("draw", it.message, null) }
                    }
                }
            }
            else -> result.notImplemented()
        }
    }

    /**
     * What a tap at a point of the window did, in logical pixels: it put away
     * a selection, or it opens the highlight whose id is returned.
     */
    private fun tapped(x: Double, y: Double): String? {
        val view = shown ?: return null
        val on = selection ?: return null
        if (on.selected != null) {
            on.clear()
            return ""
        }
        val at = inView(view, x, y)
        return on.markAt(at.x, at.y)?.id
    }

    /** A point of the window, in logical pixels, as a point of the view. */
    private fun inView(view: PDFView, x: Double, y: Double): PointF {
        val corner = IntArray(2).also(view::getLocationInWindow)
        val density = view.resources.displayMetrics.density
        return PointF((x * density).toFloat() - corner[0], (y * density).toFloat() - corner[1])
    }

    private fun close() {
        text?.close()
        text = null
        marks = emptyList()
    }

    /** A 4x5 colour matrix for the pages, or null to show them as made. */
    private var colours: FloatArray? = null

    /** The colour around the pages. */
    private var around = Color.WHITE
    private var shown: PDFView? = null

    private var sliding: ValueAnimator? = null

    /** The page being turned to, or the one shown. */
    private var heading = 0

    /**
     * Turns the page, or moves down a page that is taller than the screen when
     * pages fill its width. False when Readium should do it.
     *
     * Readium turns to a page's left edge, which only suits pages as wide as
     * the screen.
     */
    private fun turn(forward: Boolean, animated: Boolean): Boolean {
        val view = shown ?: return false
        if (fit == Fit.SCROLL || view.isRecycled || view.pageCount == 0) return false
        val running = sliding?.isRunning == true
        val from = if (running) heading else view.currentPage
        sliding?.cancel()
        if (fit == Fit.WIDTH && !running) {
            val hidden = view.getPageSize(from).height * view.zoom - view.height
            val top = -view.currentYOffset
            if (if (forward) top < hidden - 2 else hidden > 2 && top > 2) {
                val step = view.height * 0.9f
                val to = (if (forward) top + step else top - step).coerceIn(0f, hidden)
                slide(view, view.currentXOffset, -to, animated) {}
                return true
            }
        }
        val page = from + if (forward) 1 else -1
        if (page !in 0 until view.pageCount) return true
        heading = page
        val low = if (forward || fit == Fit.PAGE) {
            0f
        } else {
            (view.getPageSize(page).height * view.zoom - view.height).coerceAtLeast(0f)
        }
        slide(view, centre(view, page), -low, animated) {
            view.jumpTo(page) // tells Readium
            view.moveTo(centre(view, page), -low)
            view.loadPages()
        }
        return true
    }

    /** Where the view is when [page] is in the middle of it. */
    private fun centre(view: PDFView, page: Int): Float =
        -(page * (view.width + view.spacingPx) + view.width / 2f) * view.zoom + view.width / 2f

    private fun slide(view: PDFView, x: Float, y: Float, animated: Boolean, done: () -> Unit) {
        view.stopFling()
        if (!animated) {
            view.moveTo(x, y)
            view.loadPages()
            done()
            return
        }
        val fromX = view.currentXOffset
        val fromY = view.currentYOffset
        sliding = ValueAnimator.ofFloat(0f, 1f).apply {
            duration = 300
            addUpdateListener {
                val part = it.animatedValue as Float
                view.moveTo(fromX + (x - fromX) * part, fromY + (y - fromY) * part)
                view.loadPages()
            }
            addListener(object : AnimatorListenerAdapter() {
                private var cancelled = false
                override fun onAnimationCancel(animation: Animator) { cancelled = true }
                override fun onAnimationEnd(animation: Animator) {
                    if (!cancelled && !view.isRecycled) done()
                }
            })
            start()
        }
    }

    /** Readium jumped to a page's left edge: puts the page in the middle. */
    private fun recentre(view: PDFView) {
        if (fit != Fit.PAGE || view.isRecycled || view.pageCount == 0 || sliding?.isRunning == true) return
        val page = view.currentPage
        val middle = centre(view, page)
        val edge = middle - (view.width - view.getPageSize(page).width) / 2 * view.zoom
        if (middle - edge > 1 && abs(view.currentXOffset - edge) < 1) {
            view.moveTo(middle, view.currentYOffset)
            view.loadPages()
        }
    }

    override fun onFragmentAttached(fm: FragmentManager, f: Fragment, context: Context) {
        if (f !is PdfiumDocumentFragment) return
        fragment = f
        try {
            val field = listenerField()
            field.get(f)?.let { field.set(f, fitting(field.type, it)) }
        } catch (e: ReflectiveOperationException) {
            Log.w("PdfPages", "Readium's PDF listener has moved: pages fill the width", e)
        }
    }

    override fun onFragmentViewCreated(fm: FragmentManager, f: Fragment, v: View, state: Bundle?) {
        if (v !is PDFView) return
        shown = v
        tint(v)
        try {
            val own = PDFView::class.java.getDeclaredField("dragPinchManager")
                .apply { isAccessible = true }.get(v) as View.OnTouchListener
            selection = PdfSelection(v, own, text, { page -> crop?.of(page) ?: PageCrop.ALL }, actions) { action, picked ->
                chosen(
                    mapOf(
                        "action" to action, "page" to picked.page, "text" to picked.text,
                        "before" to picked.before, "after" to picked.after,
                        "rects" to picked.lines.map { listOf(it.left, it.top, it.right, it.bottom).map(Float::toDouble) },
                    ),
                )
            }.also {
                it.marks = marks
                v.setOnTouchListener(it)
            }
        } catch (e: ReflectiveOperationException) {
            Log.w(TAG, "PDF text can't be selected", e)
        }
        v.viewTreeObserver.addOnPreDrawListener {
            if (v === shown) recentre(v)
            true
        }
    }

    override fun onFragmentViewDestroyed(fm: FragmentManager, f: Fragment) {
        if (f !is PdfiumDocumentFragment || f !== fragment) return
        sliding?.cancel()
        shown = null
        fragment = null
        selection = null
    }

    private fun tint(view: PDFView) {
        val matrix = colours
        // The matrix turns white into the page colour, around the pages too.
        view.setBackgroundColor(if (matrix == null) around else Color.WHITE)
        if (matrix == null) {
            view.setLayerType(View.LAYER_TYPE_NONE, null)
        } else {
            view.setLayerType(
                View.LAYER_TYPE_HARDWARE,
                Paint().apply { colorFilter = ColorMatrixColorFilter(matrix) },
            )
        }
    }

    /**
     * [readium]'s listener with the fit added. Its type is internal to Readium,
     * so it's stood in for by a proxy.
     */
    private fun fitting(type: Class<*>, readium: Any): Any =
        Proxy.newProxyInstance(type.classLoader, arrayOf(type)) { _, method, args ->
            val answer = method.invoke(readium, *(args ?: emptyArray()))
            val configurator = args?.singleOrNull() as? PDFView.Configurator
            if (configurator != null) prepare(configurator)
            // Auto spacing gives each page the screen to itself.
            if (configurator != null && fit != Fit.SCROLL) {
                configurator
                    .pageFitPolicy(if (fit == Fit.PAGE) FitPolicy.BOTH else FitPolicy.WIDTH)
                    .fitEachPage(true)
                    .autoSpacing(true)
            }
            answer
        }

    /** Crops the pages the view is about to load, and draws the highlights over them. */
    private fun prepare(configurator: PDFView.Configurator) {
        val pdf = fragment?.view as? PDFView ?: return
        try {
            val core = crop?.let { CroppingCore(pdf.context, it) } ?: PdfiumCore(pdf.context)
            PDFView::class.java.getDeclaredField("pdfiumCore").apply { isAccessible = true }.set(pdf, core)
        } catch (e: ReflectiveOperationException) {
            Log.w(TAG, "PDF pages aren't cropped", e)
        }
        configurator.onDrawAll { canvas, width, height, at -> selection?.draw(canvas, width, height, pdf.numberOf(at)) }
    }

    /** Loads the file again at the same page. */
    private fun reload(f: PdfiumDocumentFragment) {
        selection?.clear()
        try {
            PdfiumDocumentFragment::class.java.getDeclaredMethod("reset", Int::class.javaPrimitiveType)
                .apply { isAccessible = true }.invoke(f, f.pageIndex.value)
        } catch (e: ReflectiveOperationException) {
            Log.w(TAG, "The PDF will be cropped when it's next opened", e)
        }
    }

    companion object {
        private const val TAG = "PdfPages"

        /** Kept from R8 in proguard-rules.pro. */
        fun listenerField(): java.lang.reflect.Field =
            PdfiumDocumentFragment::class.java.getDeclaredField("listener").apply { isAccessible = true }
    }
}
