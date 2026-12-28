package org.filetrans.filetrans

internal fun availableName(label: String, directory: Boolean, existing: Set<String>): String {
    if (label.lowercase() !in existing) return label
    val i = label.lastIndexOf('.')
    val ext = if (directory || i <= 0) "" else label.substring(i)
    val stem = label.dropLast(ext.length)
    for (index in 1..9999) {
        val suffix = " ($index)$ext"
        var end = stem.length
        while (end > 0 && (stem.substring(0, end) + suffix).toByteArray().size > 255) {
            end = stem.offsetByCodePoints(end, -1)
        }
        require(end > 0) { "文件名过长，请改名后重试" }
        val name = stem.substring(0, end) + suffix
        if (name.lowercase() !in existing) return name
    }
    error("目标目录重名过多")
}
