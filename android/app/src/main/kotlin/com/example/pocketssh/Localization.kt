package com.example.pocketssh

import java.util.Locale

/** Presentation text only; never translate protocol values or persisted host data. */
internal object Localization {
    @Volatile var language: String = "system"
    val preferredLocale: Locale get() = when(language) {
        "en" -> Locale.ENGLISH
        "zh" -> Locale.SIMPLIFIED_CHINESE
        else -> Locale.getDefault()
    }
    private val englishSources = englishCatalog.entries.sortedBy { it.key }.associateBy({ it.value }, { it.key })
    fun usesChinese(locale: Locale) = locale.language == "zh"
    fun text(source: String, locale: Locale = preferredLocale): String {
        val canonical = englishSources[source] ?: source
        return if (usesChinese(locale)) canonical else englishCatalog[canonical] ?: source
    }
    fun format(source: String, arguments: List<Any?>, locale: Locale = preferredLocale): String =
        Regex("\\{([0-9]+)\\}").replace(text(source, locale)) { match ->
            arguments.getOrNull(match.groupValues[1].toInt())?.toString() ?: match.value
        }
    fun message(source: String, locale: Locale = preferredLocale): String {
        if (source.startsWith("ZMODEM：")) return (if (usesChinese(locale)) "ZMODEM：" else "ZMODEM: ") + message(source.removePrefix("ZMODEM："), locale)
        val retry = "（已重试一次）"
        if (source.endsWith(retry)) return message(source.removeSuffix(retry), locale) +
            if (usesChinese(locale)) retry else " (retried once)"
        // Formatted core diagnostics; variable details such as paths are not translated.
        val diagnostics = listOf(
            listOf("OneDrive 请求失败（HTTP ", "）", "OneDrive 请求失败（HTTP {code}）", "{code}"),
            listOf("S3 请求失败（HTTP ", "），请检查地址、Region 和权限", "S3 请求失败（HTTP {}），请检查地址、Region 和权限", "{}"),
            listOf("SFTP 初始化失败：", "", "SFTP 初始化失败：{e}", "{e}"),
            listOf("无法读取文件：", "", "无法读取文件：{e}", "{e}")
        )
        for ((prefix, suffix, key, token) in diagnostics) {
            if (source.startsWith(prefix) && source.endsWith(suffix) && source.length >= prefix.length + suffix.length) {
                val detail = source.substring(prefix.length, source.length - suffix.length)
                return text(key, locale).replace(token, detail)
            }
        }
        return text(source, locale)
    }
}
internal fun L(source: String, vararg arguments: Any?): String = Localization.format(source, arguments.toList())
