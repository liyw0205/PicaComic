package com.github.pacalini.pica_comic

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Build
import android.util.Log
import android.widget.RemoteViews
import android.widget.RemoteViewsService
import java.io.File

class HistoryWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        update(context, manager, ids)
    }

    companion object {
        fun directory(context: Context): File = HistoryWidgetSnapshot.directory(context.filesDir)

        fun refresh(context: Context): Boolean {
            val manager = AppWidgetManager.getInstance(context)
            return update(context, manager, manager.getAppWidgetIds(ComponentName(context, HistoryWidget::class.java)))
        }

        @Suppress("DEPRECATION")
        private fun update(context: Context, manager: AppWidgetManager, ids: IntArray): Boolean {
            if (ids.isEmpty()) return true
            return try {
                // Validate before replacing views so a broken file preserves the last display.
                HistoryWidgetSnapshot.read(directory(context))
                for (id in ids) {
                    val views = RemoteViews(context.packageName, R.layout.history_widget)
                    val service = Intent(context, HistoryWidgetService::class.java)
                        .putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id)
                        .setData(Uri.parse("pica-widget://list/$id"))
                    views.setRemoteAdapter(R.id.history_widget_list, service)
                    views.setEmptyView(R.id.history_widget_list, R.id.history_widget_empty)
                    val open = Intent().setClassName(context, "${context.packageName}.MainActivity")
                        .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                    views.setOnClickPendingIntent(R.id.history_widget_header,
                        PendingIntent.getActivity(context, 0, open,
                            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE))
                    val launch = Intent(HistoryWidgetLaunchProtocol.ACTION)
                        .setClassName(context, "${context.packageName}.MainActivity")
                        .setData(Uri.parse("pica-widget://open/$id"))
                        .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                    val mutable = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0
                    views.setPendingIntentTemplate(R.id.history_widget_list,
                        PendingIntent.getActivity(context, id, launch, PendingIntent.FLAG_UPDATE_CURRENT or mutable))
                    manager.updateAppWidget(id, views)
                }
                manager.notifyAppWidgetViewDataChanged(ids, R.id.history_widget_list)
                true
            } catch (_: Exception) {
                Log.w("HistoryWidget", "Could not read or publish history widget snapshot")
                false
            }
        }
    }
}

class HistoryWidgetService : RemoteViewsService() {
    override fun onGetViewFactory(intent: Intent): RemoteViewsFactory = HistoryWidgetFactory(applicationContext)
}

private class HistoryWidgetFactory(private val context: Context) : RemoteViewsService.RemoteViewsFactory {
    @Volatile
    private var entries = emptyList<HistoryWidgetEntry>()
    override fun onCreate() = onDataSetChanged()

    override fun onDataSetChanged() {
        try {
            entries = HistoryWidgetSnapshot.read(HistoryWidget.directory(context)).entries
        } catch (_: Exception) {
            Log.w("HistoryWidget", "Could not refresh history widget list")
        }
    }

    override fun onDestroy() { entries = emptyList() }
    override fun getCount(): Int = entries.size
    override fun getViewTypeCount(): Int = 1
    override fun hasStableIds(): Boolean = false
    override fun getItemId(position: Int): Long = position.toLong()
    override fun getLoadingView(): RemoteViews = RemoteViews(context.packageName, R.layout.history_widget_item)

    override fun getViewAt(position: Int): RemoteViews? {
        val entry = entries.getOrNull(position) ?: return null
        return RemoteViews(context.packageName, R.layout.history_widget_item).apply {
            setOnClickFillInIntent(R.id.history_widget_item, Intent().putExtra(
                HistoryWidgetLaunchProtocol.EXTRA_IDENTITY, HistoryWidgetLaunchProtocol.encodeIdentity(entry.identity)))
            setTextViewText(R.id.history_widget_title, entry.title)
            setTextViewText(R.id.history_widget_source, entry.sourceName)
            setContentDescription(R.id.history_widget_cover, entry.title)
            val bitmap = thumbnail(entry.thumbnail)
            if (bitmap != null) setImageViewBitmap(R.id.history_widget_cover, bitmap)
            else setImageViewResource(R.id.history_widget_cover, R.mipmap.ic_launcher)
        }
    }

    private fun thumbnail(name: String?): Bitmap? {
        if (name == null) return null
        return try {
            val bytes = HistoryWidgetSnapshot.readThumbnail(HistoryWidget.directory(context), name)
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
            if (bounds.outWidth !in 1..HistoryWidgetSnapshot.MAX_THUMBNAIL_WIDTH ||
                bounds.outHeight !in 1..HistoryWidgetSnapshot.MAX_THUMBNAIL_HEIGHT ||
                bounds.outMimeType != "image/png") return null
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
        } catch (_: Exception) {
            null
        }
    }
}
