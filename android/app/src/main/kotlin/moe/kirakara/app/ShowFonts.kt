package moe.kirakara.app

import android.content.Context
import io.flutter.FlutterInjector
import java.io.File
import java.util.zip.ZipFile

// Skia opens real files. Use the APK's CRC to reuse unchanged files even after an upgrade.
internal fun prepareShowFonts(context: Context): String? {
    val folder = File(context.noBackupFilesDir, "show-fonts")
    if (!folder.isDirectory && !folder.mkdirs()) return null
    val key = FlutterInjector.instance().flutterLoader().getLookupKeyForAsset("assets/fonts/")
    val prefix = "assets/$key"
    val current = mutableSetOf<String>()
    ZipFile(context.applicationInfo.sourceDir).use { apk ->
        for (entry in apk.entries()) {
            if (!entry.name.startsWith(prefix)) continue
            val name = entry.name.removePrefix(prefix)
            if ('/' in name || entry.size <= 0) continue
            val ext = name.substringAfterLast('.').lowercase()
            if (ext != "ttf" && ext != "otf") continue
            val font = File(folder, "${name.substringBeforeLast('.')}.${entry.crc}.$ext")
            current.add(font.name)
            if (font.length() == entry.size) continue
            val temp = File.createTempFile("font", ".tmp", folder)
            try {
                apk.getInputStream(entry).use { input ->
                    temp.outputStream().use { input.copyTo(it, 64 * 1024) }
                }
                if (temp.length() != entry.size || !temp.renameTo(font)) return null
            } finally {
                temp.delete()
            }
        }
    }
    if (current.isEmpty()) return null
    folder.listFiles()?.filter { it.extension in setOf("ttf", "otf") && it.name !in current }
        ?.forEach { it.delete() }
    return folder.absolutePath
}
