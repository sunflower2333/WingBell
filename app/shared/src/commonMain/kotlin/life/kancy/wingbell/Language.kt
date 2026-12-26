package life.kancy.wingbell

import androidx.compose.foundation.layout.*
import androidx.compose.foundation.selection.selectable
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Check
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.unit.dp

enum class AppLanguage(val tag: String, val displayName: String) {
    English("en", "English"),
    Simplified("zh-Hans", "简体中文"),
    Traditional("zh-Hant", "繁體中文");

    companion object {
        const val preferenceKey = "language"
        private var system by mutableStateOf(English)
        var selection by mutableStateOf<AppLanguage?>(null)
            private set
        val current: AppLanguage get() = selection ?: system

        fun fromSystem(systemTag: String): AppLanguage {
            val parts = systemTag.lowercase().split('-', '_')
            if (parts.first() != "zh") return English
            return when {
                "hant" in parts -> Traditional
                "hans" in parts -> Simplified
                parts.any { it == "tw" || it == "hk" || it == "mo" } -> Traditional
                else -> Simplified
            }
        }

        // Called before restoring the mailbox, including a background-only process start.
        fun restore(device: Device, systemTag: String) {
            system = fromSystem(systemTag)
            val saved = device.preference(preferenceKey)
            selection = entries.find { it.tag == saved }
        }

        fun choose(device: Device, language: AppLanguage?) {
            device.setPreference(preferenceKey, language?.tag ?: "system")
            selection = language
            device.languageChanged()
        }
    }
}

@Composable
internal fun LanguagePage(device: Device, back: () -> Unit) {
    Page(UiText.chooseLanguage, back, background = pageColor) {
        SettingsRows(listOf(null) + AppLanguage.entries, Modifier.selectableGroup()) { option ->
            val selected = option == AppLanguage.selection
            Row(
                Modifier.fillMaxWidth().selectable(selected, role = Role.RadioButton) {
                    if (!selected) AppLanguage.choose(device, option)
                    back()
                }.heightIn(min = 56.dp).padding(horizontal = 16.dp, vertical = 12.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                // Keep native names readable even after an accidental switch.
                Text(option?.displayName ?: UiText.systemLanguage, Modifier.weight(1f),
                    style = MaterialTheme.typography.bodyLarge,
                    color = if (selected) palette.primary else palette.onSurface)
                if (selected) Icon(Icons.Default.Check, null, tint = palette.primary)
            }
        }
    }
}
