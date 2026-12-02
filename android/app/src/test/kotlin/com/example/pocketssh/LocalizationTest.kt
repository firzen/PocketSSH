package com.example.pocketssh

import java.util.Locale
import org.junit.Assert.assertEquals
import org.junit.Test

class LocalizationTest {
    @Test fun followsSystemLanguageAndFallsBackToEnglish() {
        val original = Locale.getDefault()
        try {
            for (tag in listOf("zh-CN", "zh-Hant-TW", "en-US", "fr-FR")) {
                Locale.setDefault(Locale.forLanguageTag(tag))
                assertEquals(if (tag.startsWith("zh")) "设置" else "Settings", L("设置"))
            }
        } finally { Locale.setDefault(original) }
    }

    @Test fun manualChoiceOverridesSystemAndCanReturnToSystem() {
        val originalLocale = Locale.getDefault()
        val originalLanguage = Localization.language
        try {
            Locale.setDefault(Locale.ENGLISH)
            Localization.language = "zh"
            assertEquals("设置", L("设置"))
            Localization.language = "en"
            Locale.setDefault(Locale.CHINESE)
            assertEquals("Settings", L("设置"))
            Localization.language = "system"
            assertEquals("设置", L("设置"))
            assertEquals("同步成功", Localization.message("Sync successful"))
        } finally {
            Locale.setDefault(originalLocale)
            Localization.language = originalLanguage
        }
    }

    @Test fun interpolationPreservesPathsAndLiteralPlaceholders() {
        val path = "/中文/{1}/server \$HOME"
        assertEquals("Uploading $path (2/3)", Localization.format("上传 {0}（{1}/{2}）", listOf(path, 2, 3), Locale.ENGLISH))
        assertEquals("上传 $path（2/3）", Localization.format("上传 {0}（{1}/{2}）", listOf(path, 2, 3), Locale.CHINESE))
        assertEquals("custom production host", Localization.text("custom production host", Locale.ENGLISH))
    }

    @Test fun coreDiagnosticsKeepTheirVariableDetails() {
        assertEquals("SSH handshake timed out (retried once)", Localization.message("SSH 握手超时（已重试一次）", Locale.ENGLISH))
        assertEquals("OneDrive request failed (HTTP 503)", Localization.message("OneDrive 请求失败（HTTP 503）", Locale.ENGLISH))
        assertEquals("Unable to read file: /中文/{0}", Localization.message("无法读取文件：/中文/{0}", Locale.ENGLISH))
        assertEquals("无法读取文件：/中文/{0}", Localization.message("无法读取文件：/中文/{0}", Locale.CHINESE))
    }
}
