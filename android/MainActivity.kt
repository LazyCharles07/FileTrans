package org.filetrans.filetrans

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Build
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private lateinit var bridge: MethodChannel
    private lateinit var storage: Storage
    private var verified: File? = null
    private lateinit var home: File
    private val io = Executors.newSingleThreadExecutor()
    private var pending: MethodChannel.Result? = null
    private var export: File? = null
    private var lock: WifiManager.MulticastLock? = null

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        bridge = MethodChannel(engine.dartExecutor.binaryMessenger, "org.filetrans/native")
        bridge.setMethodCallHandler { call, reply ->
            try {
                when (call.method) {
                    "name" -> reply.success(Build.MODEL)
                    "configure" -> {
                        storage = Transfer.configureStorage(this)
                        home = File(call.argument<String>("home")!!).canonicalFile
                        reply.success(null)
                        shared(intent)
                    }
                    "active" -> { Transfer.start(this); reply.success(null) }
                    "release" -> { releaseLock(); reply.success(null) }
                    "permission" -> {
                        val permissions = mutableListOf<String>()
                        if (Build.VERSION.SDK_INT >= 33) permissions.add("android.permission.POST_NOTIFICATIONS")
                        if (Build.VERSION.SDK_INT >= 37 && applicationInfo.targetSdkVersion >= 37)
                            permissions.add("android.permission.ACCESS_LOCAL_NETWORK")
                        val missing = permissions.filter { checkSelfPermission(it) != PackageManager.PERMISSION_GRANTED }
                        if (missing.isEmpty()) { acquireLock(); reply.success(null) }
                        else if (pending == null) {
                            pending = reply
                            requestPermissions(missing.toTypedArray(), 55)
                        } else reply.error("busy","正在选择文件",null)
                    }
                    "checkDestination" -> work(reply) {
                        storage.checkDestination(call.argument<String>("dest")!!)
                        null
                    }
                    "view" -> {
                        val handle = call.argument<String>("path")!!
                        try {
                            startActivity(storage.view(handle))
                            reply.success(null)
                        } catch (_: Exception) {
                            reply.error("view","无法直接打开，请在系统文件管理器中查看",null)
                        }
                    }
                    "usage" -> work(reply) { usage() }
                    "removePrivate" -> work(reply) {
                        val dir = File(call.argument<String>("path")!!).canonicalFile
                        require(dir.parentFile == home && dir.isDirectory)
                        check(Transfer.progress() == -1) { "请先暂停传输" }
                        require(dir == verified || temporary(dir) || imported(dir)) { "请先导出并校验" }
                        verified = null
                        check(dir.deleteRecursively()) { "未能完全清理" }
                        null
                    }
                    "cache" -> work(reply) {
                        compatibilityCopy(call.argument<List<String>>("paths")!!)
                    }
                    "files", "folder", "export", "chooseTree" -> {
                        check(pending == null) { "系统选择器正在使用中" }
                        val code = when (call.method) { "files" -> 10; "folder" -> 11; "export" -> 12; else -> 13 }
                        if (code == 12) {
                            export = File(call.argument<String>("path")!!).canonicalFile
                            require(export!!.parentFile == home && export!!.isDirectory)
                        }
                        val picker = if (code == 10) Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                            type = "*/*"
                            addCategory(Intent.CATEGORY_OPENABLE)
                            putExtra(Intent.EXTRA_ALLOW_MULTIPLE,true)
                        } else Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
                        picker.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or
                            Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
                        if (code == 13) picker.putExtra(Intent.EXTRA_LOCAL_ONLY, true)
                        if (code >= 12) picker.addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
                        pending = reply
                        startActivityForResult(picker, code)
                    }
                    else -> reply.notImplemented()
                }
            } catch (e: Exception) {
                if (pending === reply) pending = null
                reply.error("android",e.message,null)
            }
        }
    }

    private fun releaseLock() {
        lock?.let { if (it.isHeld) it.release() }
        lock = null
    }

    private fun acquireLock() {
        if (lock != null) return
        val wifi = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
        lock = wifi.createMulticastLock("FileTrans").apply {
            setReferenceCounted(false)
            acquire()
        }
    }

    override fun onStart() {
        super.onStart()
        Transfer.visible = true
    }

    override fun onStop() {
        Transfer.visible = false
        super.onStop()
    }

    override fun onDestroy() {
        releaseLock()
        io.shutdown()
        super.onDestroy()
    }

    override fun onRequestPermissionsResult(code: Int, permissions: Array<out String>, results: IntArray) {
        super.onRequestPermissionsResult(code, permissions, results)
        if (code != 55) return
        val r = pending ?: return
        pending = null
        if (permissions.indices.any { permissions[it].endsWith("LOCAL_NETWORK") &&
              results.getOrNull(it) != PackageManager.PERMISSION_GRANTED }) {
            r.error("network","需要局域网访问权限",null)
        } else try {
            acquireLock()
            r.success(null)
        } catch (e: Exception) { r.error("wifi",e.message,null) }
    }

    override fun onNewIntent(newIntent: Intent) {
        super.onNewIntent(newIntent)
        setIntent(newIntent)
        if (::home.isInitialized) shared(newIntent)
    }

    @Suppress("DEPRECATION")
    private fun shared(source: Intent) {
        val uris = when(source.action) {
            Intent.ACTION_SEND -> listOfNotNull(source.getParcelableExtra<Uri>(Intent.EXTRA_STREAM))
            Intent.ACTION_SEND_MULTIPLE -> source.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM) ?: return
            else -> return
        }
        source.action = Intent.ACTION_MAIN
        select(uris, false, source.flags, null)
    }

    @Deprecated("Android activity result")
    override fun onActivityResult(code: Int, resultCode: Int, data: Intent?) {
        if (code !in 10..13) { super.onActivityResult(code,resultCode,data); return }
        val r = pending ?: return
        pending = null
        if (resultCode != Activity.RESULT_OK || data == null) {
            if (code >= 12) r.success(null) else r.success(emptyList<String>())
            return
        }
        val clips = data.clipData
        val uris = buildList {
            data.data?.let { add(it) }
            if (clips != null) {
                for (i in 0 until clips.itemCount) clips.getItemAt(i).uri?.let { add(it) }
            }
        }.distinct()
        if (uris.isEmpty() || (code != 10 && uris.size != 1)) {
            r.error("storage", "未获得有效的选择结果，请重新选择", null)
            return
        }
        if (code == 13) {
            work(r) { storage.chooseTree(uris.single(), data.flags) }
        } else if (code == 12) {
            val from = export
            export = null
            work(r) {
                checkNotNull(from) { "导出请求已失效" }
                val tree = uris.single()
                val parent = DocumentsContract.buildDocumentUriUsingTree(tree, DocumentsContract.getTreeDocumentId(tree))
                verified = null
                val doc = write(from, parent)
                val handle = storage.exported(tree, doc)
                verified = from
                handle
            }
        } else {
            select(uris, code == 11, data.flags, r)
        }
    }

    private fun work(reply: MethodChannel.Result, operation: () -> Any?) {
        io.execute {
            try {
                val result = operation()
                runOnUiThread { reply.success(result) }
            } catch (e: Exception) {
                runOnUiThread { reply.error("storage", e.message ?: "无法访问存储", null) }
            }
        }
    }

    private fun select(uris: List<Uri>, folder: Boolean, flags: Int, reply: MethodChannel.Result?) {
        io.execute {
            try {
                val paths = uris.distinct().map { storage.select(it, folder, flags) }
                runOnUiThread {
                    if (reply != null) reply.success(paths) else bridge.invokeMethod("shared", paths)
                }
            } catch (e: Exception) {
                runOnUiThread {
                    if (reply != null) reply.error("selection",e.message,null)
                    else bridge.invokeMethod("failure",e.message)
                }
            }
        }
    }

    private fun temporary(file: File) = file.name.matches(Regex("[.]send-[0-9a-f-]{36}"))
    private fun imported(file: File) = file.name.matches(Regex("导入-[0-9a-f]{8}"))

    private fun usage(): List<Map<String,Any>> = home.listFiles().orEmpty().filter {
        it.isDirectory && it.canonicalFile == it.absoluteFile && (!it.name.startsWith(".") || temporary(it))
    }.map { dir ->
        val type = when {
            temporary(dir) -> "cache"
            imported(dir) -> "import"
            else -> "received"
        }
        val bytes = dir.walkTopDown().filter { it.isFile }.sumOf { it.length() }
        mapOf("path" to dir.path, "kind" to type, "bytes" to bytes)
    }

    // Only entered from the explicit compatibility confirmation. Ordinary
    // selections and shared intents never create a private copy.
    private fun compatibilityCopy(paths: List<String>): List<String> {
        val temp = File(home,".send-" + UUID.randomUUID())
        check(temp.mkdir())
        try {
            val count = intArrayOf(0)
            return paths.map { path ->
                if (path.startsWith("ftsrc:")) {
                    val name = copy(storage.source(path), temp, path.startsWith("ftsrc:d/"), 0, count)
                    File(temp, name).absolutePath
                } else path
            }
        } catch (e: Exception) {
            temp.deleteRecursively()
            throw e
        }
    }

    private fun copy(uri: Uri, parent: File, folder: Boolean, depth: Int, count: IntArray): String {
        count[0]++
        require(depth < 64 && count[0] <= 100000)
        val name = contentResolver.query(uri,arrayOf(OpenableColumns.DISPLAY_NAME),null,null,null)!!.use {
            check(it.moveToFirst())
            it.getString(0)
        }
        require(name.isNotBlank() && name != "." && name != ".." && '/' !in name && '\\' !in name)
        val dst = File(parent,name)
        if (!folder) {
            check(dst.createNewFile()) { "重名文件 $name" }
            contentResolver.openInputStream(uri)!!.use { input ->
                dst.outputStream().use { input.copyTo(it,256*1024) }
            }
        } else {
            check(dst.mkdir())
            val children = DocumentsContract.buildChildDocumentsUriUsingTree(uri, DocumentsContract.getDocumentId(uri))
            val cols = arrayOf(DocumentsContract.Document.COLUMN_DOCUMENT_ID, DocumentsContract.Document.COLUMN_MIME_TYPE)
            contentResolver.query(children,cols,null,null,null)!!.use { cursor ->
                while (cursor.moveToNext()) {
                    val child = DocumentsContract.buildDocumentUriUsingTree(uri,cursor.getString(0))
                    copy(child,dst,cursor.getString(1)==DocumentsContract.Document.MIME_TYPE_DIR,depth+1,count)
                }
            }
        }
        return name
    }

    private fun write(file: File, parent: Uri): Uri {
        require(file.canonicalFile == file.absoluteFile)
        val mime = if (file.isDirectory) DocumentsContract.Document.MIME_TYPE_DIR else storage.mime(file.name)
        val doc = DocumentsContract.createDocument(contentResolver,parent,mime,file.name)!!
        if (file.isDirectory) {
            for (child in file.listFiles() ?: error("无法读取文件夹")) write(child,doc)
        } else {
            file.inputStream().use { input ->
                contentResolver.openOutputStream(doc)!!.use { input.copyTo(it,256*1024) }
            }
            val expected = file.inputStream().use { digest(it) }
            val actual = contentResolver.openInputStream(doc)!!.use { digest(it) }
            check(expected.contentEquals(actual)) { "导出校验失败，应用内文件仍保留" }
        }
        return doc
    }

    private fun digest(input: java.io.InputStream): ByteArray {
        val hash = MessageDigest.getInstance("SHA-256")
        val buffer = ByteArray(256*1024)
        while (true) {
            val n = input.read(buffer)
            if (n < 0) break
            hash.update(buffer, 0, n)
        }
        return hash.digest()
    }
}
