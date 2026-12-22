package dev.monterrey.monterrey

import android.content.Context
import android.graphics.Bitmap
import android.graphics.RectF
import com.shockwave.pdfium.PdfDocument
import com.shockwave.pdfium.PdfiumCore
import com.shockwave.pdfium.util.Size
import kotlin.math.roundToInt

/** The part of each page that's shown (backlog B6.4), as fractions of the page. The app finds it: pdf_crop.dart. */
class PageCrop(private val odd: RectF, private val even: RectF, private val whole: Set<Int>) {
    /** What's shown of a page, counted from 1. */
    fun of(page: Int): RectF = when {
        page in whole -> ALL
        page % 2 == 1 -> odd
        else -> even
    }

    override fun equals(other: Any?) =
        other is PageCrop && other.odd == odd && other.even == even && other.whole == whole

    override fun hashCode() = odd.hashCode() * 31 + even.hashCode()

    companion object {
        val ALL = RectF(0f, 0f, 1f, 1f)

        fun parse(raw: Map<String, Any?>?): PageCrop? {
            fun box(name: String): RectF? {
                val sides = (raw?.get(name) as? List<*>)?.mapNotNull { (it as? Number)?.toFloat() }
                return if (sides?.size == 4) RectF(sides[0], sides[1], sides[2], sides[3]) else null
            }
            val whole = (raw?.get("whole") as? List<*>)?.mapNotNull { (it as? Number)?.toInt() } ?: emptyList()
            return PageCrop(box("odd") ?: return null, box("even") ?: return null, whole.toSet())
        }
    }
}

/**
 * Pdfium for the PDF view, with each page's margins left off: the view asks it
 * for the pages' sizes and pictures, so it fits, turns and zooms the part
 * that's shown as if that were the page. The file is only read.
 */
class CroppingCore(context: Context, private val crop: PageCrop) : PdfiumCore(context) {
    override fun getPageSize(document: PdfDocument, index: Int): Size {
        val size = super.getPageSize(document, index)
        val part = crop.of(index + 1)
        return Size(
            (size.width * part.width()).roundToInt().coerceAtLeast(1),
            (size.height * part.height()).roundToInt().coerceAtLeast(1),
        )
    }

    override fun renderPageBitmap(
        document: PdfDocument, bitmap: Bitmap, index: Int,
        startX: Int, startY: Int, width: Int, height: Int, annotations: Boolean,
    ) {
        val page = page(index, startX, startY, width, height)
        super.renderPageBitmap(document, bitmap, index, page[0], page[1], page[2], page[3], annotations)
    }

    override fun mapRectToDevice(
        document: PdfDocument, index: Int,
        startX: Int, startY: Int, width: Int, height: Int, rotate: Int, coords: RectF,
    ): RectF {
        val page = page(index, startX, startY, width, height)
        return super.mapRectToDevice(document, index, page[0], page[1], page[2], page[3], rotate, coords)
    }

    /** Where the whole page goes for its shown part to fill a box. */
    private fun page(index: Int, startX: Int, startY: Int, width: Int, height: Int): IntArray {
        val part = crop.of(index + 1)
        val across = width / part.width()
        val down = height / part.height()
        return intArrayOf(
            (startX - part.left * across).roundToInt(), (startY - part.top * down).roundToInt(),
            across.roundToInt(), down.roundToInt(),
        )
    }
}
