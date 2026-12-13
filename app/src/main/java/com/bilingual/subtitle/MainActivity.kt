package com.bilingual.subtitle

import android.os.Bundle
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.viewModels
import com.bilingual.subtitle.ui.BilingualSubtitleScreen
import com.bilingual.subtitle.ui.SubtitleViewModel
import com.bilingual.subtitle.ui.theme.OfflineBilingualSubtitleTheme

class MainActivity : ComponentActivity() {

    private val subtitleViewModel: SubtitleViewModel by viewModels()

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()

        // 啟用螢幕常亮，避免即時字幕期間熄屏
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)

        setContent {
            OfflineBilingualSubtitleTheme {
                BilingualSubtitleScreen(viewModel = subtitleViewModel)
            }
        }
    }
}
