package life.kancy.wingbell

import kotlin.test.Test
import kotlin.test.assertEquals

class LanguageTest {
    @Test fun resolvesScriptsBeforeRegions() {
        for (tag in listOf("zh", "zh-CN", "zh_SG", "zh-hans-TW", "zh-Hans-HK"))
            assertEquals(AppLanguage.Simplified, AppLanguage.fromSystem(tag), tag)
        for (tag in listOf("zh-TW", "zh_HK", "zh-MO", "zh-Hant-CN", "ZH-hAnt"))
            assertEquals(AppLanguage.Traditional, AppLanguage.fromSystem(tag), tag)
        for (tag in listOf("en", "en-HK", "de-DE", "und", ""))
            assertEquals(AppLanguage.English, AppLanguage.fromSystem(tag), tag)
    }
}
