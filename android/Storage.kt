package org.filetrans.filetrans

import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract as Docs
import android.provider.DocumentsContract.Document as Doc
import android.provider.MediaStore
import android.provider.MediaStore.MediaColumns as Media
import android.provider.OpenableColumns
import android.system.Os
import android.system.OsConstants
import android.util.Base64
import android.webkit.MimeTypeMap
import org.json.JSONArray
import org.json.JSONObject
import java.io.FileNotFoundException

// This singleton holds the application context only. Handles stay local.
class Storage(private val app: Context) {
    private val resolver = app.contentResolver
    private val db by lazy {
        app.openOrCreateDatabase("documents.db", Context.MODE_PRIVATE, null).apply {
            execSQL("""CREATE TABLE IF NOT EXISTS nodes(
                stage TEXT NOT NULL, path TEXT NOT NULL, uri TEXT NOT NULL,
                name TEXT NOT NULL, dir INTEGER NOT NULL, dest TEXT, label TEXT,
                PRIMARY KEY(stage,path), UNIQUE(stage,uri))""")
        }
    }
    private val flags = Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING
    private fun encode(uri: Uri) = Base64.encodeToString(uri.toString().toByteArray(), flags)
    private fun decode(token: String): Uri {
        val uri = Uri.parse(String(Base64.decode(token, flags), Charsets.UTF_8))
        require(uri.scheme == "content")
        return uri
    }

    private fun name(uri: Uri): String = resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME),
        null, null, null)?.use {
        if (it.moveToFirst()) validName(it.getString(0)) else null
    } ?: throw FileNotFoundException("文件已移动或删除，请重新选择")

    private fun validName(value: String): String {
        require(value.isNotBlank() && value != "." && value != ".." &&
            value.none { it == '/' || it == '\\' || it == ':' || it.isISOControl() } &&
            value.toByteArray().size <= 255) { "不支持的文件名，请改名后重试" }
        return value
    }

    private fun document(tree: Uri) = Docs.buildDocumentUriUsingTree(tree, Docs.getTreeDocumentId(tree))

    fun select(uri: Uri, folder: Boolean, offered: Int): String {
        require(uri.scheme == "content") { "请在系统文件选择器中重新选择" }
        if (offered and Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION != 0) {
            try {
                resolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
            } catch (_: SecurityException) { /* temporary share */ }
        }
        val durable = resolver.persistedUriPermissions.any { it.uri == uri && it.isReadPermission }
        val doc = if (folder) document(uri) else uri
        val kind = when {
            folder -> "d"
            durable -> "f"
            else -> "t"
        }
        return "ftsrc:$kind/" + encode(doc) + "/" + name(doc)
    }

    private val treeAccess = Intent.FLAG_GRANT_READ_URI_PERMISSION or
        Intent.FLAG_GRANT_WRITE_URI_PERMISSION

    private fun durable(tree: Uri) = resolver.persistedUriPermissions.any {
        it.uri == tree && it.isReadPermission && it.isWritePermission
    }

    private fun checkTree(tree: Uri) {
        require(tree.scheme == "content" && Docs.isTreeUri(tree)) { "请使用系统选择器选择本机文件夹" }
        check(durable(tree) || app.checkUriPermission(tree, android.os.Process.myPid(),
            android.os.Process.myUid(), treeAccess) == android.content.pm.PackageManager.PERMISSION_GRANTED) {
            "文件夹读写授权不可用，请重新选择原文件夹"
        }
    }

    fun chooseTree(tree: Uri, offered: Int): Map<String, Any> {
        require(tree.scheme == "content" && Docs.isTreeUri(tree)) { "没有获得有效的文件夹" }
        if (offered and Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION != 0 &&
            offered and treeAccess == treeAccess) {
            try {
                resolver.takePersistableUriPermission(tree, treeAccess)
            } catch (_: SecurityException) { /* check the actual grant below */ }
        }
        checkTree(tree)
        require(hasFlag(document(tree), Doc.FLAG_DIR_SUPPORTS_CREATE)) {
            "目录不可写，请选择本机可写的子目录或改用应用内接收"
        }
        return mapOf("dest" to ("fttree:" + encode(tree) + "/" + treeLabel(tree)),
            "persistent" to durable(tree))
    }

    private fun treeLabel(tree: Uri): String {
        if (tree.authority != "com.android.externalstorage.documents") return name(document(tree))
        val id = Docs.getTreeDocumentId(tree)
        val volume = id.substringBefore(':')
        val folder = id.substringAfter(':', "").ifEmpty { name(document(tree)) }
        return if (volume == "primary") folder else "$volume/$folder"
    }

    fun exported(tree: Uri, doc: Uri): String {
        resolver.takePersistableUriPermission(tree, Intent.FLAG_GRANT_READ_URI_PERMISSION)
        return "ftopen:d/" + encode(doc) + "/" + treeLabel(tree) + "/" + name(doc)
    }

    private fun parent(dest: String): Uri {
        require(dest.startsWith("fttree:"))
        val tree = decode(dest.substringAfter(':').substringBefore('/'))
        checkTree(tree)
        return document(tree)
    }

    fun checkDestination(dest: String) {
        if (dest.startsWith("fttree:")) {
            check(hasFlag(parent(dest), Doc.FLAG_DIR_SUPPORTS_CREATE)) { "目录不可写，请重新选择原文件夹" }
        }
    }

    fun view(handle: String): Intent {
        val parts = handle.split('/', limit = 3)
        require(parts[0] in listOf("ftopen:f","ftopen:d"))
        val uri = decode(parts[1])
        val mime = if (parts[0] == "ftopen:d") Doc.MIME_TYPE_DIR else
            resolver.getType(uri) ?: "application/octet-stream"
        return Intent(Intent.ACTION_VIEW).setDataAndType(uri, mime)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    }

    fun source(handle: String): Uri {
        val parts = handle.split('/', limit = 3)
        require(parts.size == 3 && parts[0] in listOf("ftsrc:f","ftsrc:t","ftsrc:d"))
        return decode(parts[1])
    }

    private fun hasFlag(uri: Uri, flag: Int) =
        resolver.query(uri, arrayOf(Doc.COLUMN_FLAGS), null, null, null)?.use {
            it.moveToFirst() && it.getInt(0) and flag != 0
        } == true

    private fun children(dir: Uri, action: (Uri, String, Boolean) -> Unit) {
        val query = Docs.buildChildDocumentsUriUsingTree(dir, Docs.getDocumentId(dir))
        val cols = arrayOf(Doc.COLUMN_DOCUMENT_ID, Doc.COLUMN_DISPLAY_NAME, Doc.COLUMN_MIME_TYPE)
        val cursor = resolver.query(query, cols, null, null, null) ?: error("无法读取文件夹")
        cursor.use {
            check(!it.extras.getBoolean(Docs.EXTRA_LOADING)) { "文件列表仍在加载，请稍后重试" }
            while (it.moveToNext()) {
                action(Docs.buildDocumentUriUsingTree(dir, it.getString(0)),
                    it.getString(1), it.getString(2) == Doc.MIME_TYPE_DIR)
            }
        }
    }

    private fun list(uri: Uri): JSONObject {
        val items = JSONArray()
        var bytes = 0L
        children(uri) { child, childName, dir ->
            val key = (if (dir) "ftsrc:d/" else "ftsrc:f/") + encode(child) + "/" + validName(childName)
            bytes += key.toByteArray().size
            require(items.length() < 100000 && bytes <= 32L * 1024 * 1024) { "目录过大，请分批发送" }
            items.put(key)
        }
        return JSONObject().put("items", items)
    }

    // Open without truncation. Rust owns the descriptor after detachFd().
    private fun open(uri: Uri, write: Boolean): JSONObject {
        val pfd = resolver.openFileDescriptor(uri, if (write) "rw" else "r")
            ?: error("文件暂时不可用，请重试")
        pfd.use {
            val random = try {
                OsConstants.S_ISREG(Os.fstat(it.fileDescriptor).st_mode) &&
                    Os.lseek(it.fileDescriptor, 0, OsConstants.SEEK_CUR) >= 0L
            } catch (_: Exception) { false }
            check(random) {
                if (write) "该位置不支持随机写入，请改用应用内接收"
                else "此来源无法随机读取，请在历史记录选择兼容发送"
            }
            if (!write) {
                val reported = resolver.query(uri, arrayOf(OpenableColumns.SIZE), null, null, null)?.use { row ->
                    if (row.moveToFirst() && !row.isNull(0)) row.getLong(0) else null
                }
                check(reported == null || reported < 0 || reported == it.statSize) {
                    "来源返回的文件大小不一致，请重新选择或使用兼容发送"
                }
            }
            return JSONObject().put("fd", it.detachFd())
        }
    }

    private data class Node(val uri: Uri, val name: String, val dir: Boolean,
                            val dest: String? = null, val label: String? = null)
    private fun node(id: String, path: String): Node? = db.rawQuery(
        "SELECT uri,name,dir,dest,label FROM nodes WHERE stage=? AND path=?", arrayOf(id,path)).use {
        if (!it.moveToFirst()) null else Node(Uri.parse(it.getString(0)),it.getString(1),
            it.getInt(2) != 0,it.getString(3),it.getString(4))
    }

    private fun record(id: String, path: String, n: Node) {
        db.execSQL("INSERT INTO nodes VALUES (?,?,?,?,?,?,?)", arrayOf<Any?>(
            id, path, n.uri.toString(), n.name, if (n.dir) 1 else 0, n.dest, n.label))
    }

    fun mime(label: String) = MimeTypeMap.getSingleton().getMimeTypeFromExtension(
        label.substringAfterLast('.', "").lowercase()) ?: "application/octet-stream"

    private fun create(parent: Uri, label: String, dir: Boolean): Uri {
        val type = if (dir) Doc.MIME_TYPE_DIR else mime(label)
        return Docs.createDocument(resolver, parent, type, validName(label))
            ?: error("无法在所选目录创建临时文件，请改用其他位置")
    }

    private fun requirePending(n: Node) {
        if (n.dest == "ftdownloads") {
            val pending = resolver.query(n.uri, arrayOf(Media.IS_PENDING, Media.OWNER_PACKAGE_NAME),
                null, null, null)?.use {
                it.moveToFirst() && it.getInt(0) == 1 && it.getString(1) == app.packageName
            } ?: false
            check(pending) { "下载临时文件已过期或已发布，请检查下载目录并清理旧进度" }
        } else {
            check(name(n.uri) == n.name) { "临时文件已改名，请检查原接收目录" }
        }
    }

    private fun begin(id: String, dest: String, label: String, dir: Boolean) {
        checkDestination(dest)
        val old = node(id, "")
        if (old != null) {
            check(old.dest == dest && old.label == label && old.dir == dir)
            requirePending(old)
            if (dest != "ftdownloads") {
                check(old.name == "FileTrans-$id.part" && hasFlag(old.uri, Doc.FLAG_SUPPORTS_RENAME)) {
                    "接收目录不支持安全发布，请改用其他位置"
                }
            }
            return
        }
        validName(label)
        val downloads = dest == "ftdownloads"
        val temp = "FileTrans-$id.part"
        val uri = if (downloads) {
            require(!dir)
            val values = ContentValues().apply {
                put(Media.RELATIVE_PATH, "Download/FileTrans/")
                put(Media.DISPLAY_NAME, label)
                put(Media.MIME_TYPE, mime(label))
                put(Media.IS_PENDING, 1)
            }
            resolver.insert(MediaStore.Downloads.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY), values)
                ?: error("无法创建下载文件，请选择其他目录")
        } else create(parent(dest), temp, dir)
        val actual = name(uri)
        record(id, "", Node(uri, actual, dir, dest, label))
        if (!downloads) {
            check(actual == temp && hasFlag(uri, Doc.FLAG_SUPPORTS_RENAME)) {
                "所选目录不支持重命名，请清理本次进度并改用其他位置"
            }
        }
    }

    private fun checkChildren(id: String, dir: Uri) {
        children(dir) { uri, _, _ ->
            db.rawQuery("SELECT 1 FROM nodes WHERE stage=? AND uri=?", arrayOf(id, uri.toString())).use {
                check(it.moveToFirst()) { "临时目录中含有额外文件，请移出后再续传" }
            }
        }
    }

    private fun entry(id: String, path: String, dir: Boolean, allowCreate: Boolean): JSONObject {
        var n = node(id, path)
        if (n == null) {
            require(allowCreate && path.isNotEmpty())
            val folder = node(id, path.substringBeforeLast('/', "")) ?: error("临时目录不可用")
            require(folder.dir)
            val label = validName(path.substringAfterLast('/'))
            val uri = create(folder.uri, label, dir)
            n = Node(uri, name(uri), dir)
            record(id, path, n)
        }
        check(n.dir == dir && (path.isEmpty() || n.name == path.substringAfterLast('/'))) {
            "目标不支持该文件名或存在重名，请改用其他位置"
        }
        requirePending(n)
        if (dir && !allowCreate) checkChildren(id, n.uri)
        return if (dir) JSONObject() else open(n.uri, true)
    }

    private fun publish(id: String): JSONObject {
        val n = node(id, "") ?: error("临时文件不存在")
        val dest = n.dest!!
        requirePending(n)
        val uri = if (dest == "ftdownloads") {
            val update = ContentValues().apply { put(Media.IS_PENDING, 0) }
            check(resolver.update(n.uri, update, null, null) == 1) { "发布下载文件失败" }
            n.uri
        } else {
            if (n.dir) checkChildren(id, n.uri)
            val used = HashSet<String>()
            children(parent(dest)) { _, child, _ -> used.add(child.lowercase()) }
            val target = availableName(n.label!!, n.dir, used)
            Docs.renameDocument(resolver, n.uri, target) ?: error("重命名失败，进度已保留")
        }
        val prefix = if (dest == "ftdownloads") "Download/FileTrans" else dest.substringAfter('/')
        val handle = (if (n.dir) "ftopen:d/" else "ftopen:f/") + encode(uri) + "/" +
            prefix + "/" + (runCatching { name(uri) }.getOrNull() ?: n.label)
        db.delete("nodes", "stage=?", arrayOf(id))
        return JSONObject().put("result", handle)
    }

    private fun discard(id: String, dest: String) {
        val root = node(id, "") ?: return
        require(root.dest == dest)
        if (dest == "ftdownloads") {
            val deleted = resolver.delete(root.uri, "is_pending=? AND owner_package_name=?", arrayOf("1", app.packageName))
            if (deleted == 0) {
                val pending = resolver.query(root.uri, arrayOf(Media.IS_PENDING), null, null, null)?.use {
                    it.moveToFirst() && it.getInt(0) == 1
                }
                check(pending == false) { "清理下载临时文件失败" }
            }
        } else {
            checkDestination(dest)
            // Never recursively delete an unknown child placed here by a user.
            val paths = db.rawQuery("SELECT path FROM nodes WHERE stage=? ORDER BY length(path) DESC",
                arrayOf(id)).use { rows -> buildList { while (rows.moveToNext()) add(rows.getString(0)) } }
            for (path in paths) {
                val n = node(id, path) ?: continue
                try {
                    requirePending(n)
                    if (n.dir) children(n.uri) { _, _, _ -> error("临时目录含其他文件，请先移出") }
                    check(Docs.deleteDocument(resolver, n.uri)) { "删除临时文件失败" }
                } catch (_: FileNotFoundException) { /* already removed */ }
                db.delete("nodes","stage=? AND path=?", arrayOf(id,path))
            }
        }
        db.delete("nodes","stage=?", arrayOf(id))
    }

    @Synchronized
    fun dispatch(request: ByteArray): ByteArray {
        val result = try {
            val r = JSONObject(String(request, Charsets.UTF_8))
            val id = r.optString("id")
            if (r.has("id")) require(id.matches(Regex("[a-f0-9]{32}")))
            when (r.getString("op")) {
                "list" -> list(source(r.getString("source")))
                "read" -> open(source(r.getString("source")), false)
                "begin" -> {
                    begin(id, r.getString("dest"), r.getString("label"), r.getBoolean("dir"))
                    JSONObject()
                }
                "entry" -> entry(id,r.getString("path"),r.getBoolean("dir"),r.getBoolean("create"))
                "publish" -> publish(id)
                "discard" -> { discard(id,r.getString("dest")); JSONObject() }
                else -> error("无效存储操作")
            }
        } catch (_: SecurityException) {
            JSONObject().put("error","授权已失效，请重新选择原文件或原接收文件夹")
        } catch (_: FileNotFoundException) {
            JSONObject().put("error","文件已移动、删除或授权已过期，请重新选择")
        } catch (e: Exception) {
            JSONObject().put("error", e.message ?: "无法访问此存储位置")
        }
        return result.toString().toByteArray()
    }
}
