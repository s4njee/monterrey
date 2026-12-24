package dev.monterrey.monterrey

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.view.View
import android.widget.RemoteViews

/** The book to go on with, on the home screen (B12.7). lib/data/home_widget.dart says which. */
class ContinueWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        manager.updateAppWidget(ids, views(context))
    }

    companion object {
        /** MainActivity opens the book in [BOOK], or just Cafe without one. */
        const val READ = "dev.monterrey.READ"
        const val BOOK = "book"

        private fun kept(context: Context) =
            context.getSharedPreferences("continue_widget", Context.MODE_PRIVATE)

        /** Keeps [book] for the widgets, null for none, and draws them again. */
        fun show(context: Context, book: Map<String, Any?>?) {
            kept(context).edit().clear().apply {
                if (book != null) {
                    for (name in listOf(BOOK, "title", "author", "cover")) {
                        putString(name, book[name] as? String)
                    }
                    putInt("percent", (book["percent"] as? Number)?.toInt() ?: 0)
                }
            }.apply()
            val manager = AppWidgetManager.getInstance(context) ?: return // a device without widgets
            manager.updateAppWidget(ComponentName(context, ContinueWidget::class.java), views(context))
        }

        private fun views(context: Context): RemoteViews {
            val kept = kept(context)
            val book = kept.getString(BOOK, null)
            val views = RemoteViews(context.packageName, R.layout.continue_widget)
            val open = Intent(context, MainActivity::class.java)
                .setAction(READ)
                .putExtra(BOOK, book)
            // Two intents that differ only in what they carry count as one.
            if (book != null) open.data = Uri.fromParts("cafe", book, null)
            views.setOnClickPendingIntent(
                R.id.continue_widget,
                PendingIntent.getActivity(
                    context,
                    0,
                    open,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
                ),
            )
            val reading = if (book == null) View.GONE else View.VISIBLE
            views.setViewVisibility(R.id.continue_place, reading)
            if (book == null) {
                views.setTextViewText(R.id.continue_title, context.getString(R.string.continue_nothing))
                views.setViewVisibility(R.id.continue_author, View.GONE)
                views.setViewVisibility(R.id.continue_cover, View.GONE)
                return views
            }
            val percent = kept.getInt("percent", 0)
            val author = kept.getString("author", null)
            views.setTextViewText(R.id.continue_title, kept.getString("title", null))
            views.setTextViewText(R.id.continue_author, author)
            views.setViewVisibility(
                R.id.continue_author,
                if (author.isNullOrEmpty()) View.GONE else View.VISIBLE,
            )
            views.setProgressBar(R.id.continue_progress, 100, percent, false)
            views.setTextViewText(R.id.continue_percent, "$percent%")
            val cover = kept.getString("cover", null)?.let(::small)
            views.setViewVisibility(R.id.continue_cover, if (cover == null) View.GONE else View.VISIBLE)
            if (cover != null) views.setImageViewBitmap(R.id.continue_cover, cover)
            return views
        }

        /** A cover at about 400 pixels high: a widget may only hold so much picture. */
        private fun small(path: String): Bitmap? {
            val size = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeFile(path, size)
            if (size.outHeight <= 0 || size.outWidth <= 0) return null
            var sample = 1
            while (size.outHeight / (sample * 2) >= 400) sample *= 2
            val read = BitmapFactory.decodeFile(
                path,
                BitmapFactory.Options().apply { inSampleSize = sample },
            ) ?: return null
            if (read.height <= 400) return read
            val width = (read.width * 400 / read.height).coerceAtLeast(1)
            return Bitmap.createScaledBitmap(read, width, 400, true)
        }
    }
}
