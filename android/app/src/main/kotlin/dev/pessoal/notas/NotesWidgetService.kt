package dev.pessoal.notas

import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.Intent
import android.graphics.Typeface
import android.text.SpannableStringBuilder
import android.text.Spanned
import android.text.style.ForegroundColorSpan
import android.text.style.StrikethroughSpan
import android.text.style.StyleSpan
import android.text.style.UnderlineSpan
import android.util.TypedValue
import android.widget.RemoteViews
import android.widget.RemoteViewsService
import org.json.JSONObject

class NotesWidgetService : RemoteViewsService() {
    override fun onGetViewFactory(intent: Intent): RemoteViewsFactory =
        Factory(applicationContext, intent.getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, 0))
}

private class Factory(val ctx: Context, val widgetId: Int) : RemoteViewsService.RemoteViewsFactory {
    private var rows: List<JSONObject> = emptyList()
    private var note: String = ""
    private var textColor: Int = 0xFF1C1C1E.toInt()

    override fun onCreate() {}
    override fun onDestroy() { rows = emptyList() }

    override fun onDataSetChanged() {
        val cfg = WidgetStore.config(ctx, widgetId)
        note = cfg?.optString("note") ?: ""
        textColor = cfg?.optInt("text", textColor) ?: textColor
        val snap = if (note.isEmpty()) null else WidgetStore.readSnapshot(ctx, note)
        val arr = snap?.optJSONArray("rows")
        rows = if (arr == null) emptyList() else (0 until arr.length()).map { arr.getJSONObject(it) }
    }

    override fun getCount() = rows.size
    override fun getLoadingView(): RemoteViews? = null
    override fun getViewTypeCount() = 1
    override fun getItemId(position: Int) = rows.getOrNull(position)?.optString("id")?.hashCode()?.toLong() ?: position.toLong()
    override fun hasStableIds() = true

    override fun getViewAt(position: Int): RemoteViews {
        val rv = RemoteViews(ctx.packageName, R.layout.widget_row)
        val r = rows.getOrNull(position) ?: return rv
        val kind = r.optString("k")
        val checked = r.optBoolean("c")
        val depth = r.optInt("d")
        val density = ctx.resources.displayMetrics.density
        rv.setViewPadding(R.id.row, (depth * 18 * density).toInt(), (3 * density).toInt(), 0, (3 * density).toInt())

        val color = if (checked) (textColor and 0x00FFFFFF) or 0x73000000 else textColor
        val marker = when (kind) {
            "todo" -> if (checked) "☑" else "☐"
            "bullet" -> arrayOf("•", "◦", "▪")[depth % 3]
            "numbered" -> "${r.optInt("n")}."
            "toggle" -> if (r.optBoolean("o")) "▾" else "▸"
            else -> ""
        }
        rv.setTextViewText(R.id.marker, marker)
        rv.setTextColor(R.id.marker, color)
        rv.setViewVisibility(R.id.marker, if (marker.isEmpty()) android.view.View.GONE else android.view.View.VISIBLE)

        val sb = SpannableStringBuilder()
        val runs = r.optJSONArray("r")
        if (runs != null) for (i in 0 until runs.length()) {
            val run = runs.getJSONObject(i)
            val start = sb.length
            sb.append(run.optString("x"))
            val a = run.optJSONObject("a") ?: continue
            val end = sb.length
            val flags = Spanned.SPAN_EXCLUSIVE_EXCLUSIVE
            val bold = a.optBoolean("b")
            val italic = a.optBoolean("i")
            if (bold || italic) {
                val style = if (bold && italic) Typeface.BOLD_ITALIC else if (bold) Typeface.BOLD else Typeface.ITALIC
                sb.setSpan(StyleSpan(style), start, end, flags)
            }
            if (a.optBoolean("u")) sb.setSpan(UnderlineSpan(), start, end, flags)
            if (a.optBoolean("s")) sb.setSpan(StrikethroughSpan(), start, end, flags)
            if (a.has("c") && !checked) sb.setSpan(ForegroundColorSpan(a.optInt("c")), start, end, flags)
        }
        if (checked) sb.setSpan(StrikethroughSpan(), 0, sb.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
        if (kind == "h1" || kind == "h2" || kind == "h3") {
            sb.setSpan(StyleSpan(Typeface.BOLD), 0, sb.length, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
        }
        rv.setTextViewText(R.id.text, sb)
        rv.setTextColor(R.id.text, color)
        val size = when (kind) { "h1" -> 20f; "h2" -> 18f; "h3" -> 16f; else -> 15f }
        rv.setTextViewTextSize(R.id.text, TypedValue.COMPLEX_UNIT_SP, size)

        val id = r.optString("id")
        if (kind == "todo") {
            rv.setOnClickFillInIntent(R.id.marker, Intent().putExtra("action", "toggle")
                .putExtra("note", note).putExtra("block", id))
        } else {
            rv.setOnClickFillInIntent(R.id.marker, Intent().putExtra("action", "edit").putExtra("note", note))
        }
        rv.setOnClickFillInIntent(R.id.text, Intent().putExtra("action", "edit").putExtra("note", note))
        return rv
    }
}
