package dev.pessoal.notas

import android.appwidget.AppWidgetManager
import android.content.ComponentName
import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Dados do widget. O conteúdo das notas (snapshots e fila de marcações) é
 * cifrado com AES-256-GCM usando uma chave não exportável do Android Keystore.
 * As configurações (id da nota, cores) ficam em SharedPreferences e não
 * contêm texto de notas.
 */
object WidgetStore {
    private const val KEY_ALIAS = "notas_widget_key"
    private const val PREFS = "notas_widgets"

    private fun key(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getKey(KEY_ALIAS, null) as? SecretKey)?.let { return it }
        val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        gen.init(
            KeyGenParameterSpec.Builder(KEY_ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build()
        )
        return gen.generateKey()
    }

    private fun encrypt(plain: ByteArray): ByteArray {
        val c = Cipher.getInstance("AES/GCM/NoPadding")
        c.init(Cipher.ENCRYPT_MODE, key())
        return c.iv + c.doFinal(plain)
    }

    private fun decrypt(data: ByteArray): ByteArray {
        val c = Cipher.getInstance("AES/GCM/NoPadding")
        c.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, data, 0, 12))
        return c.doFinal(data, 12, data.size - 12)
    }

    private fun dir(ctx: Context) = File(ctx.noBackupFilesDir, "widget").apply { mkdirs() }

    private fun safe(note: String) = note.replace(Regex("[^A-Za-z0-9_-]"), "_")

    private fun writeEncrypted(file: File, text: String) {
        val tmp = File(file.path + ".tmp")
        tmp.writeBytes(encrypt(text.toByteArray(Charsets.UTF_8)))
        tmp.renameTo(file)
    }

    private fun readEncrypted(file: File): String? = try {
        if (file.exists()) String(decrypt(file.readBytes()), Charsets.UTF_8) else null
    } catch (e: Exception) {
        null
    }

    // ---------- Snapshots ----------

    fun writeSnapshot(ctx: Context, note: String, json: String) =
        writeEncrypted(File(dir(ctx), "${safe(note)}.snap"), json)

    fun readSnapshot(ctx: Context, note: String): JSONObject? =
        readEncrypted(File(dir(ctx), "${safe(note)}.snap"))?.let { JSONObject(it) }

    // ---------- Configurações ----------

    fun configs(ctx: Context): JSONArray {
        val prefs = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val arr = JSONArray()
        val ids = AppWidgetManager.getInstance(ctx)
            .getAppWidgetIds(ComponentName(ctx, NotesWidgetProvider::class.java)).toSet()
        for ((k, v) in prefs.all) {
            if (!k.startsWith("w_")) continue
            val o = JSONObject(v as String)
            if (ids.contains(o.getInt("widgetId"))) arr.put(o)
        }
        return arr
    }

    fun config(ctx: Context, widgetId: Int): JSONObject? =
        ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString("w_$widgetId", null)?.let { JSONObject(it) }

    fun saveConfig(ctx: Context, json: String) {
        val o = JSONObject(json)
        ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
            .putString("w_${o.getInt("widgetId")}", json).apply()
    }

    fun removeConfig(ctx: Context, widgetId: Int) {
        ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().remove("w_$widgetId").apply()
    }

    // ---------- Fila de marcações feitas no widget ----------

    @Synchronized
    fun takeQueue(ctx: Context): String {
        val f = File(dir(ctx), "queue.enc")
        val q = readEncrypted(f) ?: "[]"
        f.delete()
        return q
    }

    @Synchronized
    private fun enqueue(ctx: Context, item: JSONObject) {
        val f = File(dir(ctx), "queue.enc")
        val arr = JSONArray(readEncrypted(f) ?: "[]")
        arr.put(item)
        writeEncrypted(f, arr.toString())
    }

    /**
     * Marca/desmarca um to-do direto no widget, aplicando a mesma regra do app:
     * dentro de cada sequência de to-dos irmãos, os marcados vão para o fim.
     * A alteração entra numa fila cifrada que o app aplica ao abrir.
     */
    fun toggle(ctx: Context, note: String, block: String) {
        val snap = readSnapshot(ctx, note) ?: return
        val rows = snap.getJSONArray("rows")
        val list = (0 until rows.length()).map { rows.getJSONObject(it) }
        val target = list.firstOrNull { it.getString("id") == block } ?: return
        val checked = !target.optBoolean("c")
        target.put("c", checked)
        enqueue(ctx, JSONObject().put("note", note).put("block", block).put("checked", checked))
        snap.put("rows", JSONArray(reorder(list)))
        writeSnapshot(ctx, note, snap.toString())
    }

    private class Node(val row: JSONObject) { val children = mutableListOf<Node>() }

    private fun reorder(rows: List<JSONObject>): List<JSONObject> {
        val root = Node(JSONObject())
        val stack = ArrayDeque<Pair<Int, Node>>().apply { addLast(-1 to root) }
        for (r in rows) {
            val d = r.optInt("d")
            while (stack.last().first >= d) stack.removeLast()
            val n = Node(r)
            stack.last().second.children.add(n)
            stack.addLast(d to n)
        }
        fun sort(n: Node) {
            val out = mutableListOf<Node>()
            var run = mutableListOf<Node>()
            fun flush() {
                out.addAll(run.filter { !it.row.optBoolean("c") })
                out.addAll(run.filter { it.row.optBoolean("c") })
                run = mutableListOf()
            }
            for (c in n.children) {
                if (c.row.optString("k") == "todo") run.add(c) else { flush(); out.add(c) }
            }
            flush()
            n.children.clear()
            n.children.addAll(out)
            n.children.forEach { sort(it) }
        }
        sort(root)
        val flat = mutableListOf<JSONObject>()
        fun walk(n: Node) { n.children.forEach { flat.add(it.row); walk(it) } }
        walk(root)
        return flat
    }

    fun refreshAll(ctx: Context) {
        val mgr = AppWidgetManager.getInstance(ctx)
        val ids = mgr.getAppWidgetIds(ComponentName(ctx, NotesWidgetProvider::class.java))
        for (id in ids) NotesWidgetProvider.updateWidget(ctx, mgr, id)
        mgr.notifyAppWidgetViewDataChanged(ids, R.id.list)
    }
}
