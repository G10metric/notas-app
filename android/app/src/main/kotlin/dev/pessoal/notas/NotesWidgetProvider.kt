package dev.pessoal.notas

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.view.View
import android.widget.RemoteViews

class NotesWidgetProvider : AppWidgetProvider() {
    override fun onUpdate(ctx: Context, mgr: AppWidgetManager, ids: IntArray) {
        for (id in ids) updateWidget(ctx, mgr, id)
        mgr.notifyAppWidgetViewDataChanged(ids, R.id.list)
    }

    override fun onDeleted(ctx: Context, ids: IntArray) {
        for (id in ids) WidgetStore.removeConfig(ctx, id)
    }

    companion object {
        fun updateWidget(ctx: Context, mgr: AppWidgetManager, id: Int) {
            val views = RemoteViews(ctx.packageName, R.layout.notes_widget)
            val cfg = WidgetStore.config(ctx, id)
            val textColor = cfg?.optInt("text", 0xFF1C1C1E.toInt()) ?: 0xFF1C1C1E.toInt()
            val bg = cfg?.optInt("bg", 0xFFFFFFFF.toInt()) ?: 0xFFFFFFFF.toInt()
            val alpha = ((cfg?.optDouble("alpha", 1.0) ?: 1.0) * 255).toInt().coerceIn(0, 255)

            views.setInt(R.id.bg, "setColorFilter", bg or 0xFF000000.toInt())
            views.setInt(R.id.bg, "setImageAlpha", alpha)
            views.setTextColor(R.id.title, textColor)
            views.setTextColor(R.id.empty, textColor)

            val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            if (cfg == null) {
                val configure = Intent(ctx, WidgetConfigActivity::class.java).apply {
                    putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id)
                    data = Uri.parse("notas://config/$id")
                }
                views.setOnClickPendingIntent(R.id.root, PendingIntent.getActivity(ctx, id, configure, flags))
                views.setViewVisibility(R.id.list, View.GONE)
                views.setViewVisibility(R.id.empty, View.VISIBLE)
                views.setTextViewText(R.id.title, "Notas")
            } else {
                val note = cfg.getString("note")
                val snap = WidgetStore.readSnapshot(ctx, note)
                views.setTextViewText(R.id.title, snap?.optString("title") ?: "Abra o app para carregar")
                views.setViewVisibility(R.id.list, View.VISIBLE)
                views.setViewVisibility(R.id.empty, View.GONE)

                val svc = Intent(ctx, NotesWidgetService::class.java).apply {
                    putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, id)
                    data = Uri.parse("notas://widget/$id")
                }
                views.setRemoteAdapter(R.id.list, svc)

                val template = Intent(ctx, WidgetActionActivity::class.java).apply {
                    data = Uri.parse("notas://action/$id")
                }
                views.setPendingIntentTemplate(
                    R.id.list,
                    PendingIntent.getActivity(ctx, id, template,
                        PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE)
                )
                val edit = Intent(ctx, WidgetActionActivity::class.java).apply {
                    data = Uri.parse("notas://edit/$id")
                    putExtra("action", "edit")
                    putExtra("note", note)
                }
                views.setOnClickPendingIntent(R.id.title, PendingIntent.getActivity(ctx, id + 100000, edit, flags))
            }
            mgr.updateAppWidget(id, views)
        }
    }
}
