package com.bilingual.subtitle.ui.theme

import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color

private val SubtitleDarkColorScheme = darkColorScheme(
    primary = Color(0xFF4FC3F7),
    onPrimary = Color(0xFF00202E),
    secondary = Color(0xFF81C784),
    background = Color(0xFF0D0F14),
    surface = Color(0xFF151922),
    onBackground = Color(0xFFFFFFFF),
    onSurface = Color(0xFFE6EAF0)
)

@Composable
fun OfflineBilingualSubtitleTheme(
    content: @Composable () -> Unit
) {
    MaterialTheme(
        colorScheme = SubtitleDarkColorScheme,
        content = content
    )
}
