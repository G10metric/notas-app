package dev.pessoal.notas

import android.app.Activity
import android.appwidget.AppWidgetManager
import android.content.Intent
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject

/** Canal entre o Dart e o widget nativo. */
object WidgetChannel {
    fun register(engine: FlutterEngine, activity: Activity, launchArgs: () -> JSONObject) {
        MethodChannel(engine.dartExecutor.binaryMessenger, "notas/widget").setMethodCallHandler { call, result ->
            val ctx = activity.applicationContext
            try {
                when (call.method) {
                    "configs" -> result.success(WidgetStore.configs(ctx).toString())
                    "saveConfig" -> {
                        WidgetStore.saveConfig(ctx, call.arguments as String)
                        result.success(null)
                    }
                    "writeSnapshot" -> {
                        WidgetStore.writeSnapshot(ctx, call.argument<String>("note")!!, call.argument<String>("json")!!)
                        result.success(null)
                    }
                    "refresh" -> {
                        WidgetStore.refreshAll(ctx)
                        result.success(null)
                    }
                    "takeQueue" -> result.success(WidgetStore.takeQueue(ctx))
                    "launchArgs" -> result.success(launchArgs().toString())
                    "finish" -> {
                        val ok = call.arguments as? Boolean ?: true
                        if (activity is WidgetConfigActivity && ok) {
                            WidgetStore.refreshAll(ctx)
                            activity.setResult(Activity.RESULT_OK,
                                Intent().putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, activity.widgetId))
                        }
                        result.success(null)
                        if (activity !is MainActivity) activity.finish()
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                result.error("widget", e.message, null)
            }
        }
    }
}
