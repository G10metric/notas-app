package dev.pessoal.notas

import android.app.Activity
import android.appwidget.AppWidgetManager
import android.content.Intent
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.android.FlutterActivityLaunchConfigs.BackgroundMode
import io.flutter.embedding.engine.FlutterEngine
import org.json.JSONObject

/** Recebe toques no widget: marca to-dos (sem abrir UI) ou abre a edição rápida. */
class WidgetActionActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val note = intent.getStringExtra("note") ?: ""
        when (intent.getStringExtra("action")) {
            "toggle" -> {
                val block = intent.getStringExtra("block")
                if (block != null) WidgetStore.toggle(this, note, block)
                WidgetStore.refreshAll(this)
            }
            "edit" -> startActivity(Intent(this, QuickEditActivity::class.java).apply {
                putExtra("note", note)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)
            })
        }
        finish()
        overridePendingTransition(0, 0)
    }
}

/** Janela Flutter transparente com o editor da nota (entrypoint quickEditMain). */
class QuickEditActivity : FlutterActivity() {
    override fun getDartEntrypointFunctionName() = "quickEditMain"
    override fun getBackgroundMode() = BackgroundMode.transparent
    override fun shouldAttachEngineToActivity() = true

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        WidgetChannel.register(flutterEngine, this) {
            JSONObject().put("mode", "edit").put("note", intent.getStringExtra("note") ?: "")
        }
    }
}

/** Configuração do widget (entrypoint widgetConfigMain). */
class WidgetConfigActivity : FlutterActivity() {
    val widgetId by lazy {
        intent.getIntExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, AppWidgetManager.INVALID_APPWIDGET_ID)
    }

    override fun getDartEntrypointFunctionName() = "widgetConfigMain"
    override fun getBackgroundMode() = BackgroundMode.transparent

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setResult(RESULT_CANCELED, Intent().putExtra(AppWidgetManager.EXTRA_APPWIDGET_ID, widgetId))
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        WidgetChannel.register(flutterEngine, this) {
            JSONObject().put("mode", "config").put("widgetId", widgetId)
        }
    }
}
