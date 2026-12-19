package com.md3music.md3music

import android.content.ContentValues
import android.content.Context
import android.content.pm.PackageManager
import android.media.MediaScannerConnection
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import androidx.core.content.ContextCompat
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream

/**
 * VIP 高品质音频落盘插件：MethodChannel "com.md3music.md3music/vip_audio_saver"。
 *
 * Dart 侧先校验 VIP 权益并把原始音频下载到应用临时目录，再调 saveAudio(path, fileName, ...)：
 * - API 29+（分区存储）：写入 MediaStore.Audio，RELATIVE_PATH = Music/MD3Music，
 *   不需要运行时权限；先 IS_PENDING=1，写完置 0，第三方播放器/系统音乐库即可扫描到。
 * - API < 29：写入公共 Music/MD3Music 并触发 MediaScannerConnection。
 *
 * 原生侧不取流、不校验/绕过任何 VIP 权限，只负责把 Dart 已下载的普通音频文件复制到
 * 公共音乐目录并写入标题/歌手/专辑元数据。复制在子线程执行，结果回主线程回调 Flutter。
 */
class VipAudioSaverPlugin(private val context: Context) {

    companion object {
        private const val CHANNEL_NAME = "com.md3music.md3music/vip_audio_saver"
        private const val ALBUM_NAME = "MD3Music"
        private const val MAX_NAME_LENGTH = 120

        /** 去掉路径分隔符、控制字符和 Windows/Android 非法文件名字符。 */
        internal fun sanitizeFileName(raw: String, fallbackExt: String = "flac"): String {
            var cleaned = raw
                .map { ch ->
                    if (ch.code < 32 || ch in "/\\:*?\"<>|") '_' else ch
                }
                .joinToString("")
                .trim()
                .trim('.', ' ')
            if (cleaned.isEmpty()) cleaned = "audio.$fallbackExt"
            if (cleaned.length <= MAX_NAME_LENGTH) return cleaned
            val dot = cleaned.lastIndexOf('.')
            if (dot <= 0) return cleaned.substring(0, MAX_NAME_LENGTH)
            val ext = cleaned.substring(dot)
            val stem = cleaned.substring(0, dot)
            return stem.take((MAX_NAME_LENGTH - ext.length).coerceAtLeast(1)) + ext
        }

        internal fun dedupeFileName(base: String, exists: (String) -> Boolean): String {
            if (!exists(base)) return base
            val dot = base.lastIndexOf('.')
            val stem = if (dot > 0) base.substring(0, dot) else base
            val ext = if (dot > 0) base.substring(dot) else ""
            var i = 2
            while (exists("$stem ($i)$ext")) i++
            return "$stem ($i)$ext"
        }

        internal fun mimeOf(fileName: String, provided: String?): String {
            if (!provided.isNullOrBlank() && provided.startsWith("audio/")) {
                return provided
            }
            return when (fileName.substringAfterLast('.', "").lowercase()) {
                "flac" -> "audio/flac"
                "mp3" -> "audio/mpeg"
                "ogg" -> "audio/ogg"
                "opus" -> "audio/opus"
                "m4a", "mp4" -> "audio/mp4"
                "aac" -> "audio/aac"
                "wav" -> "audio/wav"
                "ape" -> "audio/x-ape"
                "wv" -> "audio/x-wavpack"
                "dsf" -> "audio/dsd"
                "aiff", "aif" -> "audio/aiff"
                else -> "audio/flac"
            }
        }
    }

    private val mainHandler = Handler(Looper.getMainLooper())

    fun register(engine: FlutterEngine) {
        MethodChannel(engine.dartExecutor.binaryMessenger, CHANNEL_NAME)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "saveAudio" -> handleSaveAudio(call, result)
                    else -> result.notImplemented()
                }
            }
    }

    private fun handleSaveAudio(call: MethodCall, result: MethodChannel.Result) {
        val path = call.argument<String>("path")
        if (path.isNullOrEmpty()) {
            result.error("INVALID_ARGUMENT", "path is required", null)
            return
        }
        val src = File(path)
        if (!src.isFile) {
            result.error("FILE_NOT_FOUND", "源文件不存在: $path", null)
            return
        }
        val rawName = call.argument<String>("fileName") ?: src.name
        val fileName = sanitizeFileName(rawName)
        val title = call.argument<String>("title")
            ?.takeIf { it.isNotBlank() }
            ?: fileName.substringBeforeLast('.')
        val artist = call.argument<String>("artist") ?: ""
        val album = call.argument<String>("album") ?: ""
        val mime = mimeOf(fileName, call.argument<String>("mimeType"))
        Thread {
            try {
                val saved = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    saveViaMediaStore(src, fileName, title, artist, album, mime)
                } else {
                    saveViaPublicDir(src, fileName, mime)
                }
                android.util.Log.i("VipAudioSaver", "saved=$saved fileName=$fileName mime=$mime")
                mainHandler.post { result.success(saved) }
            } catch (e: SecurityException) {
                android.util.Log.e("VipAudioSaver", "PERMISSION_DENIED", e)
                mainHandler.post {
                    result.error("PERMISSION_DENIED", "缺少存储写入权限", null)
                }
            } catch (e: Exception) {
                android.util.Log.e("VipAudioSaver", "SAVE_FAILED", e)
                mainHandler.post {
                    result.error(
                        "SAVE_FAILED",
                        "${e.javaClass.simpleName}: ${e.message}",
                        null,
                    )
                }
            }
        }.start()
    }

    /** API 29+：MediaStore 分区存储，写入公共音乐库，免运行时权限。 */
    private fun saveViaMediaStore(
        src: File,
        fileName: String,
        title: String,
        artist: String,
        album: String,
        mime: String,
    ): String {
        val resolver = context.contentResolver
        val relativePath = Environment.DIRECTORY_MUSIC + "/" + ALBUM_NAME
        val values = ContentValues().apply {
            put(MediaStore.Audio.Media.DISPLAY_NAME, fileName)
            put(MediaStore.Audio.Media.TITLE, title)
            put(MediaStore.Audio.Media.ARTIST, artist)
            put(MediaStore.Audio.Media.ALBUM, album)
            put(MediaStore.Audio.Media.MIME_TYPE, mime)
            put(MediaStore.Audio.Media.RELATIVE_PATH, relativePath)
            put(MediaStore.Audio.Media.IS_PENDING, 1)
        }
        val collection = MediaStore.Audio.Media.getContentUri(
            MediaStore.VOLUME_EXTERNAL_PRIMARY,
        )
        val uri = resolver.insert(collection, values)
            ?: throw IllegalStateException("MediaStore insert 返回 null")
        try {
            val out = resolver.openOutputStream(uri)
                ?: throw IllegalStateException("openOutputStream 返回 null")
            out.use { output ->
                FileInputStream(src).use { input -> input.copyTo(output) }
            }
        } catch (e: Exception) {
            // 写失败必须删掉占位行，否则音乐库里会留一个 0 字节/半截坏文件。
            runCatching { resolver.delete(uri, null, null) }
            throw e
        }
        val done = ContentValues().apply {
            put(MediaStore.Audio.Media.IS_PENDING, 0)
        }
        resolver.update(uri, done, null, null)
        return uri.toString()
    }

    /** API < 29：公共 Music/MD3Music 目录，并通知媒体库扫描。 */
    private fun saveViaPublicDir(src: File, fileName: String, mime: String): String {
        val granted = ContextCompat.checkSelfPermission(
            context,
            android.Manifest.permission.WRITE_EXTERNAL_STORAGE,
        ) == PackageManager.PERMISSION_GRANTED
        if (!granted) throw SecurityException("WRITE_EXTERNAL_STORAGE 未授予")

        @Suppress("DEPRECATION")
        val baseDir = Environment.getExternalStoragePublicDirectory(
            Environment.DIRECTORY_MUSIC,
        )
        val dir = File(baseDir, ALBUM_NAME)
        if (!dir.isDirectory && !dir.mkdirs()) {
            throw IllegalStateException("创建目录失败: $dir")
        }
        val target = File(dir, dedupeFileName(fileName) { File(dir, it).exists() })
        try {
            FileInputStream(src).use { input ->
                target.outputStream().use { output -> input.copyTo(output) }
            }
        } catch (e: Exception) {
            runCatching { target.delete() }
            throw e
        }
        MediaScannerConnection.scanFile(
            context,
            arrayOf(target.absolutePath),
            arrayOf(mime),
            null,
        )
        return target.absolutePath
    }
}
