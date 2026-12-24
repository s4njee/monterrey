package dev.monterrey.monterrey

import android.annotation.SuppressLint
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.Point
import android.graphics.RectF
import android.graphics.pdf.PdfRenderer
import android.graphics.pdf.PdfRendererPreV
import android.graphics.pdf.content.PdfPageTextContent
import android.graphics.pdf.models.selection.PageSelection
import android.graphics.pdf.models.selection.SelectionBoundary
import android.os.Build
import android.os.ParcelFileDescriptor
import android.os.ext.SdkExtensions
import java.io.Closeable
import java.io.File
import java.nio.ByteBuffer
import kotlin.math.hypot
import kotlin.math.roundToInt

/** Text selected on a page: its lines' boxes are fractions of the whole page. */
class SelectedText(
    val page: Int, val text: String, val before: String, val after: String, val lines: List<RectF>,
)

/**
 * A PDF's text, from Android's own PDF library (backlog B6.6, B6.7): the PDF
 * view's one has none. Android 15 has it, and Android 12 to 14 with a system
 * update since; [available] is false on others.
 */
@SuppressLint("NewApi", "InlinedApi") // Guarded by [available].
class PdfText(path: String) : Closeable {
    private val file = ParcelFileDescriptor.open(File(path), ParcelFileDescriptor.MODE_READ_ONLY)
    private val new = if (Build.VERSION.SDK_INT >= 35) PdfRenderer(file) else null
    private val old = if (new == null) PdfRendererPreV(file) else null

    /** The text between two places on a page, as [words] or as letters. The word there when they're one place. */
    fun select(page: Int, fromX: Float, fromY: Float, toX: Float, toY: Float, words: Boolean): SelectedText? {
        fun pick(width: Int, height: Int, select: (SelectionBoundary, SelectionBoundary) -> PageSelection?,
            text: List<PdfPageTextContent>): SelectedText? {
            fun at(x: Float, y: Float) = SelectionBoundary(
                Point((x * width).roundToInt().coerceIn(0, width), (y * height).roundToInt().coerceIn(0, height)),
            )
            fun words(at: PageSelection) = at.selectedTextContents.joinToString("") { it.text }
            fun PageSelection.lines() = selectedTextContents.flatMap { it.bounds }
            fun edge(x: Float, line: RectF) = SelectionBoundary(Point(x.roundToInt(), line.centerY().roundToInt()))
            // The gap between two lines has no word of its own: one just above or below will do.
            fun word(x: Float, y: Float) = listOf(0f, -GAP, GAP).firstNotNullOfOrNull { by ->
                val place = at(x, y + by / height)
                select(place, place)?.takeIf { it.lines().isNotEmpty() }
            }
            var picked = (if (fromX == toX && fromY == toY) word(fromX, fromY) else select(at(fromX, fromY), at(toX, toY)))
                ?: return null
            val rough = picked.lines()
            if (words && rough.isNotEmpty()) {
                // The word at each end, then from the first one's start to the last one's end. Boundaries have no
                // character numbers, so a drag backwards is told by which end of the text it began nearer to.
                fun far(x: Float, y: Float, toX: Float, line: RectF) = hypot(x * width - toX, y * height - line.centerY())
                val top = rough.first()
                val bottom = rough.last()
                val backwards = far(toX, toY, top.left, top) + far(fromX, fromY, bottom.right, bottom) <
                    far(fromX, fromY, top.left, top) + far(toX, toY, bottom.right, bottom)
                val from = word(fromX, fromY)
                val to = word(toX, toY)
                val first = (if (backwards) to else from)?.lines()?.first() ?: top
                val last = (if (backwards) from else to)?.lines()?.last() ?: bottom
                picked = select(edge(first.left, first), edge(last.right, last)) ?: picked
            }
            val chosen = words(picked)
            if (chosen.isBlank()) return null
            // The same words can be on the page twice: these come after all that's selected from its start to here.
            val all = text.joinToString("") { it.text }
            val near = picked.lines().firstOrNull()
                ?.let { select(SelectionBoundary(0), edge(it.left, it)) }?.let { words(it).length } ?: 0
            val start = generateSequence(all.indexOf(chosen)) { all.indexOf(chosen, it + 1) }
                .takeWhile { it >= 0 }.minByOrNull { kotlin.math.abs(it - near) }
            return SelectedText(
                page, joinLines(chosen),
                if (start == null) "" else joinLines(all.substring(maxOf(0, start - AROUND), start)),
                if (start == null) "" else joinLines(all.substring(start + chosen.length, minOf(all.length, start + chosen.length + AROUND))),
                picked.lines().map {
                    RectF(it.left / width, it.top / height, it.right / width, it.bottom / height)
                },
            )
        }
        return new?.openPage(page - 1)?.use { pick(it.width, it.height, it::selectContent, it.textContents) }
            ?: old?.openPage(page - 1)?.use { pick(it.width, it.height, it::selectContent, it.textContents) }
    }

    /** A page's text, line by line; empty for a scan. */
    fun page(page: Int): String =
        (new?.openPage(page - 1)?.use { it.textContents } ?: old?.openPage(page - 1)?.use { it.textContents })
            .orEmpty().joinToString("\n") { it.text }

    /** The boxes of a part of what [page] answers, as fractions of the whole page. */
    fun lines(page: Int, start: Int, end: Int): List<RectF> {
        fun find(width: Int, height: Int, text: List<PdfPageTextContent>,
            select: (SelectionBoundary, SelectionBoundary) -> PageSelection?): List<RectF> {
            // The line ends that [page] puts between the parts aren't in the page's own text.
            fun own(at: Int): Int {
                var from = 0
                var parts = 0
                for (part in text) {
                    from += part.text.length + 1
                    if (at < from) break
                    parts++
                }
                return at - parts
            }
            return select(SelectionBoundary(own(start)), SelectionBoundary(own(end)))
                ?.selectedTextContents?.flatMap { it.bounds }.orEmpty()
                .map { RectF(it.left / width, it.top / height, it.right / width, it.bottom / height) }
        }
        return new?.openPage(page - 1)?.use { find(it.width, it.height, it.textContents, it::selectContent) }
            ?: old?.openPage(page - 1)?.use { find(it.width, it.height, it.textContents, it::selectContent) }
            ?: emptyList()
    }

    override fun close() {
        new?.close()
        old?.close()
    }

    companion object {
        private const val AROUND = 100

        /** How far from a line, in points, a press still means it. */
        private const val GAP = 4f

        val available: Boolean
            get() = Build.VERSION.SDK_INT >= 35 ||
                (Build.VERSION.SDK_INT >= 31 && SdkExtensions.getExtensionVersion(Build.VERSION_CODES.S) >= 13)

        private fun joinLines(text: String) =
            text.replace(Regex("-[\\r\\n]+(?=\\p{Ll})"), "").replace(Regex("\\s*[\\r\\n]+\\s*"), " ")

        /** Pages drawn [width] pixels wide, as RGBA, for finding their text area and for previews. */
        fun draw(path: String, pages: List<Int>, width: Int): List<Map<String, Any>?> =
            ParcelFileDescriptor.open(File(path), ParcelFileDescriptor.MODE_READ_ONLY).use { file ->
                PdfRenderer(file).use { pdf ->
                    pages.map { number ->
                        if (number !in 1..pdf.pageCount) return@map null
                        pdf.openPage(number - 1).use { page ->
                            val height = (width.toLong() * page.height / page.width.coerceAtLeast(1)).toInt().coerceIn(1, 4096)
                            val picture = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
                            picture.eraseColor(Color.WHITE)
                            page.render(picture, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                            val pixels = ByteBuffer.allocate(picture.byteCount)
                            picture.copyPixelsToBuffer(pixels)
                            picture.recycle()
                            mapOf("width" to width, "height" to height, "pixels" to pixels.array())
                        }
                    }
                }
            }
    }
}
