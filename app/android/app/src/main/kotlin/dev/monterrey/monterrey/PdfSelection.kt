package dev.monterrey.monterrey

import android.annotation.SuppressLint
import android.content.res.Resources
import android.graphics.Canvas
import android.graphics.Paint
import android.graphics.PorterDuff
import android.graphics.PorterDuffXfermode
import android.graphics.Rect
import android.graphics.RectF
import android.view.ActionMode
import android.view.GestureDetector
import android.view.HapticFeedbackConstants
import android.view.Menu
import android.view.MenuItem
import android.view.MotionEvent
import android.view.View
import com.github.barteksc.pdfviewer.PDFView
import com.github.barteksc.pdfviewer.PageSpot
import com.github.barteksc.pdfviewer.boxOf
import com.github.barteksc.pdfviewer.spotAt
import kotlin.math.hypot

/** A highlight to draw: its lines are fractions of the whole page. */
class PdfMark(val id: String, val page: Int, val colour: Int, val underline: Boolean, val lines: List<RectF>) {
    /** What's coloured: a line's words, or only below them (B7.3). */
    val drawn = if (underline) lines.map { RectF(it.left, it.bottom - it.height() * 0.1f, it.right, it.bottom) } else lines
}

/**
 * Selecting text in a PDF (backlog B6.6): a long press picks a word, dragging
 * on picks more, and the two handles change it, with the same menu as in an
 * EPUB. It sits in front of the PDF view's own touches and lets through what
 * it doesn't use. What's found and drawn is in fractions of the whole page, so
 * cropping, zooming and turning don't move it.
 */
class PdfSelection(
    private val view: PDFView,
    /** The view's own touches. */
    private val own: View.OnTouchListener,
    private val text: PdfText?,
    private val shownPart: (Int) -> RectF,
    private val actions: List<Pair<String, String>>,
    private val chosen: (action: String, selected: SelectedText) -> Unit,
) : View.OnTouchListener {
    var selected: SelectedText? = null
        private set
    var marks: List<PdfMark> = emptyList()
        set(value) {
            field = value
            view.invalidate()
        }

    private class Spot(val page: Int, val x: Float, val y: Float)

    private var from: Spot? = null
    private var to: Spot? = null
    private var dragging = false

    /** Dragging on from a long press takes whole words; a handle takes letters. */
    private var words = true
    private var menu: ActionMode? = null
    private val density = Resources.getSystem().displayMetrics.density
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG)

    private val presses = GestureDetector(view.context, object : GestureDetector.SimpleOnGestureListener() {
        override fun onLongPress(event: MotionEvent) {
            val spot = whole(view.spotAt(event.x, event.y)) ?: return
            clear()
            from = spot
            to = spot
            words = true
            if (!pick()) return
            dragging = true
            view.performHapticFeedback(HapticFeedbackConstants.LONG_PRESS)
            // The view starts no drag of its own from here.
            val cancel = MotionEvent.obtain(event).apply { action = MotionEvent.ACTION_CANCEL }
            own.onTouch(view, cancel)
            cancel.recycle()
        }
    })

    @SuppressLint("ClickableViewAccessibility")
    override fun onTouch(touched: View, event: MotionEvent): Boolean {
        if (text != null) {
            if (event.actionMasked == MotionEvent.ACTION_DOWN && selected != null && grab(event.x, event.y)) {
                dragging = true
                menu?.finish()
            }
            if (dragging) return drag(event)
            presses.onTouchEvent(event)
            if (dragging) return true
        }
        return own.onTouch(touched, event)
    }

    private fun drag(event: MotionEvent): Boolean {
        when (event.actionMasked) {
            MotionEvent.ACTION_MOVE -> {
                val spot = whole(view.spotAt(event.x, event.y))
                // A selection stays on its page.
                if (spot != null && spot.page == from?.page) {
                    to = spot
                    pick()
                }
            }
            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                dragging = false
                showMenu()
            }
        }
        return true
    }

    /**
     * A pencil dragged over the text (B7.5): whole words from where it came
     * down, handed to the app when it's lifted. False when it isn't on text.
     */
    fun pencil(step: String, x: Float, y: Float): Boolean {
        val spot = whole(view.spotAt(x, y))
        when (step) {
            "start" -> {
                clear()
                if (spot == null) return false
                from = spot
                to = spot
                words = true
                return pick()
            }
            "move", "end" -> {
                if (spot != null && spot.page == from?.page) {
                    to = spot
                    pick()
                }
                if (step == "move") return true
                val picked = selected
                clear()
                if (picked == null) return false
                chosen("pencil", picked)
                return true
            }
            else -> {
                clear()
                return false
            }
        }
    }

    /** A place on the shown part of a page, as a place on the whole page. */
    private fun whole(spot: PageSpot?): Spot? {
        if (spot == null || spot.x !in 0f..1f || spot.y !in 0f..1f) return null
        val part = shownPart(spot.page)
        return Spot(spot.page, part.left + spot.x * part.width(), part.top + spot.y * part.height())
    }

    private fun pick(): Boolean {
        val a = from ?: return false
        val b = to ?: return false
        val found = try {
            text?.select(a.page, a.x, a.y, b.x, b.y, words && a !== b)
        } catch (_: Exception) {
            null // A page Android's library can't read has no text to pick.
        }
        if (found != null) selected = found
        view.invalidate()
        return found != null
    }

    /** Takes hold of a handle: the other end stays. */
    private fun grab(x: Float, y: Float): Boolean {
        val now = selected ?: return false
        val first = place(now.page, now.lines.firstOrNull() ?: return false) ?: return false
        val last = place(now.page, now.lines.last()) ?: return false
        val near = 28 * density
        val start = hypot(x - first.left, y - first.bottom) < near
        val end = hypot(x - last.right, y - last.bottom) < near
        if (!start && !end) return false
        val stay = if (end) now.lines.first() else now.lines.last()
        val other = if (end) stay.left + 0.0005f else stay.right - 0.0005f
        from = Spot(now.page, other, stay.centerY())
        to = from
        words = false
        return true
    }

    /** Where a line of a page is in the view. */
    private fun place(page: Int, line: RectF): RectF? {
        val box = view.boxOf(page) ?: return null
        return inside(box.width(), box.height(), page, line).apply { offset(box.left, box.top) }
    }

    /** A line within the shown part of its page. */
    private fun inside(width: Float, height: Float, page: Int, line: RectF): RectF {
        val part = shownPart(page)
        return RectF(
            (line.left - part.left) / part.width() * width, (line.top - part.top) / part.height() * height,
            (line.right - part.left) / part.width() * width, (line.bottom - part.top) / part.height() * height,
        )
    }

    /** Draws a page's highlights and selection over it; the canvas starts at the page's corner. */
    fun draw(canvas: Canvas, width: Float, height: Float, page: Int) {
        canvas.save()
        canvas.clipRect(0f, 0f, width, height)
        // The text stays as dark as it is under them.
        paint.xfermode = PorterDuffXfermode(PorterDuff.Mode.MULTIPLY)
        for (mark in marks) {
            if (mark.page != page) continue
            paint.color = mark.colour
            for (line in mark.drawn) canvas.drawRect(inside(width, height, page, line), paint)
        }
        paint.xfermode = null
        canvas.restore()
        val now = selected ?: return
        if (now.page != page || now.lines.isEmpty()) return
        paint.color = SELECTION
        for (line in now.lines) canvas.drawRect(inside(width, height, page, line), paint)
        paint.color = HANDLE
        val first = inside(width, height, page, now.lines.first())
        val last = inside(width, height, page, now.lines.last())
        val radius = 8 * density
        canvas.drawCircle(first.left - radius * 0.7f, first.bottom + radius * 0.7f, radius, paint)
        canvas.drawCircle(last.right + radius * 0.7f, last.bottom + radius * 0.7f, radius, paint)
    }

    /** The highlight under a point of the view, the smallest when they overlap. */
    fun markAt(x: Float, y: Float): PdfMark? {
        val spot = whole(view.spotAt(x, y)) ?: return null
        return marks.filter { mark -> mark.page == spot.page && mark.lines.any { it.touched(spot) } }
            .minByOrNull { mark -> mark.lines.sumOf { (it.width() * it.height()).toDouble() } }
    }

    /** The gap between two lines is part of a highlight too. */
    private fun RectF.touched(spot: Spot) =
        spot.x in left..right && spot.y in top - height() * 0.3f..bottom + height() * 0.3f

    fun clear() {
        selected = null
        menu?.finish()
        menu = null
        view.invalidate()
    }

    private fun showMenu() {
        if (selected == null) return
        menu?.finish()
        menu = view.startActionMode(object : ActionMode.Callback2() {
            override fun onCreateActionMode(mode: ActionMode, items: Menu): Boolean {
                actions.forEachIndexed { i, (_, title) -> items.add(Menu.NONE, i, i, title) }
                return true
            }

            override fun onPrepareActionMode(mode: ActionMode, items: Menu) = false

            override fun onActionItemClicked(mode: ActionMode, item: MenuItem): Boolean {
                val picked = selected ?: return true
                chosen(actions[item.itemId].first, picked)
                clear()
                return true
            }

            override fun onDestroyActionMode(mode: ActionMode) {
                if (menu === mode) menu = null
            }

            override fun onGetContentRect(mode: ActionMode, on: View, out: Rect) {
                val now = selected ?: return
                val all = RectF()
                now.lines.forEach { line -> place(now.page, line)?.let(all::union) }
                all.roundOut(out)
            }
        }, ActionMode.TYPE_FLOATING)
    }

    private companion object {
        /** Drawn on the light page, before it's darkened, like the highlights. */
        const val SELECTION = 0x552278E9
        const val HANDLE = 0xFF2278E9.toInt()
    }
}
