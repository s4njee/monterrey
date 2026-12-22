// In the viewer's own package: where its pages lie is only visible from here.
package com.github.barteksc.pdfviewer

import android.graphics.RectF

/** A place on a page: its number in the file, from 1, and how far across and down the page as shown. */
data class PageSpot(val page: Int, val x: Float, val y: Float)

/** The page under a point of the view, or the nearest one. */
fun PDFView.spotAt(x: Float, y: Float): PageSpot? {
    val file = pdfFile ?: return null
    if (isRecycled || file.pagesCount == 0) return null
    val along = if (isSwipeVertical) y - currentYOffset else x - currentXOffset
    val at = file.getPageAtOffset(along, zoom)
    val box = pageBox(at) ?: return null
    return PageSpot(file.documentPage(at) + 1, (x - box.left) / box.width(), (y - box.top) / box.height())
}

/** Where a page of the file is in the view, or null when it isn't in it. */
fun PDFView.boxOf(page: Int): RectF? {
    val file = pdfFile ?: return null
    if (isRecycled) return null
    return (0 until file.pagesCount).firstOrNull { file.documentPage(it) == page - 1 }?.let(::pageBox)
}

/** The number in the file, from 1, of a page as the view counts them. */
fun PDFView.numberOf(at: Int): Int = (pdfFile?.documentPage(at) ?: at) + 1

private fun PDFView.pageBox(at: Int): RectF? {
    val file = pdfFile ?: return null
    val size = file.getScaledPageSize(at, zoom)
    val along = file.getPageOffset(at, zoom)
    val across = file.getSecondaryPageOffset(at, zoom)
    val left = currentXOffset + if (isSwipeVertical) across else along
    val top = currentYOffset + if (isSwipeVertical) along else across
    return RectF(left, top, left + size.width, top + size.height)
}
