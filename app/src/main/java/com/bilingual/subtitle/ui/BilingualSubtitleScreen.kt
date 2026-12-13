package com.bilingual.subtitle.ui

import android.Manifest
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.pm.PackageManager
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ArrowDownward
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.ContentCopy
import androidx.compose.material.icons.filled.DeleteOutline
import androidx.compose.material.icons.filled.FileDownload
import androidx.compose.material.icons.filled.FolderOpen
import androidx.compose.material.icons.filled.Memory
import androidx.compose.material.icons.filled.Mic
import androidx.compose.material.icons.filled.Stop
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.FilterChip
import androidx.compose.material3.FilterChipDefaults
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.SnackbarHost
import androidx.compose.material3.SnackbarHostState
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.ContextCompat
import com.bilingual.subtitle.model.SubtitleEntry
import com.bilingual.subtitle.model.TranslationDirection
import com.bilingual.subtitle.model.TranslationMode
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

private val DraftSourceColor = Color(0xFF9AA4B2)
private val FinalSourceColor = Color(0xFFFFFFFF)
private val TranslationZhColor = Color(0xFF7DD3FC)
private val TranslationEnColor = Color(0xFF86EFAC)
private val CardSurfaceColor = Color(0xFF151A24)
private val SubtleDividerColor = Color(0xFF232A38)

@Composable
fun BilingualSubtitleScreen(
    viewModel: SubtitleViewModel
) {
    val uiState by viewModel.uiState.collectAsState()
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val snackbarHostState = remember { SnackbarHostState() }
    val listState = rememberLazyListState()

    var showModelDialog by remember { mutableStateOf(false) }
    var autoScrollEnabled by remember { mutableStateOf(true) }

    val micPermissionLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.RequestPermission()
    ) { granted ->
        if (granted) {
            viewModel.startListening()
        } else {
            scope.launch {
                snackbarHostState.showSnackbar("需要麥克風權限才能進行離線即時字幕辨識")
            }
        }
    }

    val importModelLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenDocument()
    ) { uri ->
        if (uri != null) {
            viewModel.importLlmModelFromUri(uri)
        }
    }

    val exportTranscriptLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.CreateDocument("text/plain")
    ) { uri ->
        if (uri != null) {
            val content = viewModel.buildFormattedTranscript()
            scope.launch {
                val ok = withContext(Dispatchers.IO) {
                    runCatching {
                        context.contentResolver.openOutputStream(uri)?.use { out ->
                            out.write(content.toByteArray(Charsets.UTF_8))
                            out.flush()
                        } ?: error("無法開啟輸出檔案")
                    }.isSuccess
                }
                snackbarHostState.showSnackbar(
                    if (ok) "已匯出雙語逐字稿 (.txt)" else "匯出逐字稿失敗"
                )
            }
        }
    }

    val totalListItems = uiState.entries.size + if (uiState.currentDraftText.isNotBlank()) 1 else 0

    val isAtBottom by remember {
        derivedStateOf {
            val layoutInfo = listState.layoutInfo
            val totalCount = layoutInfo.totalItemsCount
            if (totalCount == 0) {
                true
            } else {
                val lastVisible = layoutInfo.visibleItemsInfo.lastOrNull()
                lastVisible != null && lastVisible.index >= totalCount - 1
            }
        }
    }

    LaunchedEffect(listState.isScrollInProgress, isAtBottom) {
        if (listState.isScrollInProgress) {
            autoScrollEnabled = isAtBottom
        } else if (isAtBottom) {
            autoScrollEnabled = true
        }
    }

    val lastEntryTranslatedLen = uiState.entries.lastOrNull()?.translatedText?.length ?: 0
    LaunchedEffect(totalListItems, lastEntryTranslatedLen, uiState.currentDraftText) {
        if (autoScrollEnabled && totalListItems > 0) {
            listState.scrollToItem(index = totalListItems - 1, scrollOffset = Int.MAX_VALUE / 2)
        }
    }

    Scaffold(
        modifier = Modifier
            .fillMaxSize()
            .statusBarsPadding()
            .navigationBarsPadding(),
        containerColor = MaterialTheme.colorScheme.background,
        snackbarHost = { SnackbarHost(hostState = snackbarHostState) },
        topBar = {
            Column {
                SubtitleTopBar(
                    uiState = uiState,
                    onOpenModelManager = { showModelDialog = true },
                    onCopyTranscript = {
                        val transcript = viewModel.buildFormattedTranscript()
                        if (transcript.isNotBlank()) {
                            val clipboard = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
                            clipboard.setPrimaryClip(ClipData.newPlainText("Bilingual Transcript", transcript))
                            scope.launch { snackbarHostState.showSnackbar("已複製完整雙語逐字稿") }
                        }
                    },
                    onExportTranscript = {
                        val timestamp = SimpleDateFormat("yyyyMMdd_HHmmss", Locale.US).format(Date())
                        exportTranscriptLauncher.launch("bilingual_subtitle_$timestamp.txt")
                    },
                    onClearSubtitles = {
                        viewModel.clearSubtitles()
                        autoScrollEnabled = true
                    }
                )
                ModeSelectorBar(
                    uiState = uiState,
                    onSelectMode = { mode -> viewModel.selectTranslationMode(mode) }
                )
            }
        },
        bottomBar = {
            BottomControlBar(
                uiState = uiState,
                onToggleListening = {
                    if (uiState.isListening) {
                        viewModel.stopListening()
                    } else {
                        val granted = ContextCompat.checkSelfPermission(
                            context,
                            Manifest.permission.RECORD_AUDIO
                        ) == PackageManager.PERMISSION_GRANTED
                        if (granted) {
                            viewModel.startListening()
                        } else {
                            micPermissionLauncher.launch(Manifest.permission.RECORD_AUDIO)
                        }
                    }
                }
            )
        }
    ) { innerPadding ->
        Box(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding)
        ) {
            Column(modifier = Modifier.fillMaxSize()) {
                EngineStatusBanner(
                    uiState = uiState,
                    onImportModelClick = { importModelLauncher.launch(arrayOf("*/*")) },
                    onRetryInit = { viewModel.initializeEngines() },
                    onDismissError = { viewModel.dismissErrorBanner() }
                )

                if (totalListItems == 0) {
                    EmptySubtitlePlaceholder(
                        activeMode = uiState.activeMode,
                        isListening = uiState.isListening,
                        asrReady = uiState.asrState is EngineLoadState.Ready,
                        llmReady = uiState.llmState is EngineLoadState.Ready
                    )
                } else {
                    LazyColumn(
                        state = listState,
                        modifier = Modifier
                            .fillMaxWidth()
                            .weight(1f),
                        contentPadding = PaddingValues(
                            start = 16.dp,
                            end = 16.dp,
                            top = 12.dp,
                            bottom = 84.dp
                        ),
                        verticalArrangement = Arrangement.spacedBy(12.dp)
                    ) {
                        items(
                            items = uiState.entries,
                            key = { it.id }
                        ) { entry ->
                            FinalizedSubtitleItem(
                                entry = entry,
                                showDirectionBadge = uiState.activeMode == TranslationMode.AUTO_BIDIRECTIONAL
                            )
                        }

                        if (uiState.currentDraftText.isNotBlank()) {
                            item(key = "live_draft_source") {
                                LiveDraftSubtitleItem(draftText = uiState.currentDraftText)
                            }
                        }
                    }
                }
            }

            // 手動向上滑動查看歷史記錄時顯示「回到底部」按鈕
            AnimatedVisibility(
                visible = !autoScrollEnabled && totalListItems > 0,
                enter = fadeIn() + slideInVertically { it / 2 },
                exit = fadeOut() + slideOutVertically { it / 2 },
                modifier = Modifier
                    .align(Alignment.BottomEnd)
                    .padding(end = 16.dp, bottom = 16.dp)
            ) {
                Surface(
                    onClick = {
                        autoScrollEnabled = true
                        scope.launch {
                            if (totalListItems > 0) {
                                listState.animateScrollToItem(totalListItems - 1)
                            }
                        }
                    },
                    shape = RoundedCornerShape(24.dp),
                    color = MaterialTheme.colorScheme.primary,
                    tonalElevation = 6.dp,
                    shadowElevation = 6.dp
                ) {
                    Row(
                        modifier = Modifier.padding(horizontal = 14.dp, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Icon(
                            imageVector = Icons.Default.ArrowDownward,
                            contentDescription = "回到底部",
                            tint = MaterialTheme.colorScheme.onPrimary,
                            modifier = Modifier.size(18.dp)
                        )
                        Spacer(modifier = Modifier.width(6.dp))
                        Text(
                            text = "回到底部",
                            color = MaterialTheme.colorScheme.onPrimary,
                            fontSize = 13.sp,
                            fontWeight = FontWeight.SemiBold
                        )
                    }
                }
            }
        }
    }

    if (showModelDialog) {
        ModelManagerDialog(
            uiState = uiState,
            onDismiss = { showModelDialog = false },
            onSelectLlmModel = { file ->
                showModelDialog = false
                viewModel.loadLlmModel(file)
            },
            onImportNewModel = {
                showModelDialog = false
                importModelLauncher.launch(arrayOf("*/*"))
            }
        )
    }
}

@Composable
private fun ModeSelectorBar(
    uiState: SubtitleUiState,
    onSelectMode: (TranslationMode) -> Unit
) {
    Surface(color = Color(0xFF0F131C)) {
        Column {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .horizontalScroll(rememberScrollState())
                    .padding(horizontal = 12.dp, vertical = 8.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                TranslationMode.entries.forEach { mode ->
                    val selected = uiState.activeMode == mode
                    val available = uiState.isModeModelAvailable(mode)
                    FilterChip(
                        selected = selected,
                        onClick = { onSelectMode(mode) },
                        label = {
                            Text(
                                text = if (available) mode.shortLabel else "${mode.shortLabel} (缺模型)",
                                fontSize = 12.sp,
                                fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Normal
                            )
                        },
                        colors = FilterChipDefaults.filterChipColors(
                            selectedContainerColor = MaterialTheme.colorScheme.primary.copy(alpha = 0.22f),
                            selectedLabelColor = Color(0xFF7DD3FC),
                            containerColor = Color(0xFF171D29),
                            labelColor = if (available) Color(0xFFB6C2D2) else Color(0xFF64748B)
                        )
                    )
                }
            }
            HorizontalDivider(color = SubtleDividerColor)
        }
    }
}

@Composable
private fun SubtitleTopBar(
    uiState: SubtitleUiState,
    onOpenModelManager: () -> Unit,
    onCopyTranscript: () -> Unit,
    onExportTranscript: () -> Unit,
    onClearSubtitles: () -> Unit
) {
    Surface(
        color = Color(0xFF11151E),
        tonalElevation = 2.dp
    ) {
        Column {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 16.dp, vertical = 10.dp),
                verticalAlignment = Alignment.CenterVertically
            ) {
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = "離線即時雙語字幕",
                        color = Color.White,
                        fontSize = 18.sp,
                        fontWeight = FontWeight.Bold
                    )
                    val subtitleInfo = buildString {
                        append(
                            when (val llm = uiState.llmState) {
                                is EngineLoadState.Ready -> llm.detail
                                is EngineLoadState.Loading -> "LLM 載入中"
                                is EngineLoadState.MissingModel -> "尚未匯入 LLM 模型"
                                is EngineLoadState.Error -> "LLM 錯誤"
                                EngineLoadState.Idle -> "準備中"
                            }
                        )
                        uiState.activeAudioSource?.let { src ->
                            append(" · ")
                            append(src.name)
                        }
                    }
                    Text(
                        text = subtitleInfo,
                        color = Color(0xFF8C97A8),
                        fontSize = 12.sp,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis
                    )
                }

                IconButton(onClick = onOpenModelManager) {
                    Icon(
                        imageVector = Icons.Default.Memory,
                        contentDescription = "模型管理",
                        tint = Color(0xFFCBD5E1)
                    )
                }
                IconButton(
                    onClick = onCopyTranscript,
                    enabled = uiState.hasTranscript
                ) {
                    Icon(
                        imageVector = Icons.Default.ContentCopy,
                        contentDescription = "一鍵複製逐字稿",
                        tint = if (uiState.hasTranscript) Color(0xFFCBD5E1) else Color(0xFF475569)
                    )
                }
                IconButton(
                    onClick = onExportTranscript,
                    enabled = uiState.hasTranscript
                ) {
                    Icon(
                        imageVector = Icons.Default.FileDownload,
                        contentDescription = "匯出逐字稿",
                        tint = if (uiState.hasTranscript) Color(0xFFCBD5E1) else Color(0xFF475569)
                    )
                }
                IconButton(
                    onClick = onClearSubtitles,
                    enabled = uiState.hasTranscript || uiState.currentDraftText.isNotBlank()
                ) {
                    Icon(
                        imageVector = Icons.Default.DeleteOutline,
                        contentDescription = "清空字幕",
                        tint = if (uiState.hasTranscript) Color(0xFFCBD5E1) else Color(0xFF475569)
                    )
                }
            }
            HorizontalDivider(color = SubtleDividerColor)
        }
    }
}

@Composable
private fun EngineStatusBanner(
    uiState: SubtitleUiState,
    onImportModelClick: () -> Unit,
    onRetryInit: () -> Unit,
    onDismissError: () -> Unit
) {
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        if (uiState.asrState is EngineLoadState.Loading) {
            StatusProgressCard(
                title = "第一階段 ASR 準備中",
                message = uiState.asrState.message,
                progress = uiState.asrState.progress
            )
        } else if (uiState.asrState is EngineLoadState.Error) {
            ErrorActionCard(
                message = uiState.asrState.message,
                actionLabel = "重試",
                onAction = onRetryInit
            )
        }

        when (val llm = uiState.llmState) {
            is EngineLoadState.Loading -> {
                StatusProgressCard(
                    title = "第二階段 LLM 翻譯引擎準備中",
                    message = llm.message,
                    progress = llm.progress
                )
            }
            is EngineLoadState.MissingModel -> {
                Card(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(top = 8.dp),
                    colors = CardDefaults.cardColors(containerColor = Color(0xFF1E2433)),
                    shape = RoundedCornerShape(12.dp)
                ) {
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(12.dp),
                        verticalAlignment = Alignment.CenterVertically
                    ) {
                        Column(modifier = Modifier.weight(1f)) {
                            Text(
                                text = "尚未載入本地翻譯模型 (.gguf)",
                                color = Color(0xFFFBBF24),
                                fontWeight = FontWeight.SemiBold,
                                fontSize = 14.sp
                            )
                            Text(
                                text = "請從手機匯入 Qwen3-1.7B-Instruct-Q4_K_M.gguf，或透過 adb 放入 files/llm/",
                                color = Color(0xFFB6C2D2),
                                fontSize = 12.sp
                            )
                        }
                        Spacer(modifier = Modifier.width(8.dp))
                        Button(
                            onClick = onImportModelClick,
                            contentPadding = PaddingValues(horizontal = 12.dp, vertical = 6.dp)
                        ) {
                            Icon(
                                imageVector = Icons.Default.FolderOpen,
                                contentDescription = null,
                                modifier = Modifier.size(16.dp)
                            )
                            Spacer(modifier = Modifier.width(6.dp))
                            Text("匯入", fontSize = 13.sp)
                        }
                    }
                }
            }
            is EngineLoadState.Error -> {
                ErrorActionCard(
                    message = llm.message,
                    actionLabel = "匯入模型",
                    onAction = onImportModelClick
                )
            }
            else -> Unit
        }

        uiState.errorBanner?.let { banner ->
            ErrorActionCard(
                message = banner,
                actionLabel = "關閉",
                onAction = onDismissError
            )
        }
    }
}

@Composable
private fun StatusProgressCard(
    title: String,
    message: String,
    progress: Float?
) {
    Card(
        modifier = Modifier
            .fillMaxWidth()
            .padding(top = 8.dp),
        colors = CardDefaults.cardColors(containerColor = CardSurfaceColor),
        shape = RoundedCornerShape(12.dp)
    ) {
        Column(modifier = Modifier.padding(12.dp)) {
            Text(
                text = title,
                color = Color.White,
                fontSize = 13.sp,
                fontWeight = FontWeight.SemiBold
            )
            Spacer(modifier = Modifier.height(4.dp))
            Text(
                text = message,
                color = Color(0xFF9AA4B2),
                fontSize = 12.sp
            )
            Spacer(modifier = Modifier.height(8.dp))
            if (progress != null) {
                LinearProgressIndicator(
                    progress = { progress.coerceIn(0f, 1f) },
                    modifier = Modifier.fillMaxWidth()
                )
            } else {
                LinearProgressIndicator(modifier = Modifier.fillMaxWidth())
            }
        }
    }
}

@Composable
private fun ErrorActionCard(
    message: String,
    actionLabel: String,
    onAction: () -> Unit
) {
    Card(
        modifier = Modifier
            .fillMaxWidth()
            .padding(top = 8.dp),
        colors = CardDefaults.cardColors(containerColor = Color(0xFF2B161B)),
        shape = RoundedCornerShape(12.dp)
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 12.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Text(
                text = message,
                color = Color(0xFFFCA5A5),
                fontSize = 12.sp,
                modifier = Modifier.weight(1f)
            )
            TextButton(onClick = onAction) {
                Text(actionLabel, color = Color(0xFFFECACA))
            }
        }
    }
}

/**
 * 已定稿雙語字幕卡片：
 * - 上排：白色正體定稿原文
 * - 下排：目標語言打字機串流翻譯（繁中為天藍色，英文為柔綠色）
 */
@Composable
private fun FinalizedSubtitleItem(
    entry: SubtitleEntry,
    showDirectionBadge: Boolean
) {
    val translationColor = when (entry.direction) {
        TranslationDirection.EN_TO_ZH -> TranslationZhColor
        TranslationDirection.ZH_TO_EN -> TranslationEnColor
    }

    Card(
        modifier = Modifier.fillMaxWidth(),
        colors = CardDefaults.cardColors(containerColor = CardSurfaceColor),
        shape = RoundedCornerShape(14.dp)
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp, vertical = 14.dp)
        ) {
            if (showDirectionBadge) {
                Surface(
                    shape = RoundedCornerShape(6.dp),
                    color = translationColor.copy(alpha = 0.14f)
                ) {
                    Text(
                        text = entry.direction.badge,
                        color = translationColor,
                        fontSize = 11.sp,
                        fontWeight = FontWeight.SemiBold,
                        modifier = Modifier.padding(horizontal = 8.dp, vertical = 2.dp)
                    )
                }
                Spacer(modifier = Modifier.height(6.dp))
            }

            // 上排：原文定稿（白色正體）
            Text(
                text = entry.sourceText,
                color = FinalSourceColor,
                fontSize = 19.sp,
                lineHeight = 26.sp,
                fontStyle = FontStyle.Normal,
                fontWeight = FontWeight.Normal
            )

            Spacer(modifier = Modifier.height(8.dp))
            HorizontalDivider(color = SubtleDividerColor)
            Spacer(modifier = Modifier.height(8.dp))

            // 下排：串流翻譯（打字機逐字浮現）
            when {
                entry.translatedText.isNotEmpty() -> {
                    val displayText = if (entry.isTranslating) "${entry.translatedText} ▍" else entry.translatedText
                    Text(
                        text = displayText,
                        color = translationColor,
                        fontSize = 21.sp,
                        lineHeight = 30.sp,
                        fontWeight = FontWeight.Medium
                    )
                }
                entry.isTranslating -> {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        CircularProgressIndicator(
                            modifier = Modifier.size(14.dp),
                            strokeWidth = 2.dp,
                            color = translationColor
                        )
                        Spacer(modifier = Modifier.width(8.dp))
                        Text(
                            text = "口譯翻譯中…",
                            color = Color(0xFF7D93AC),
                            fontSize = 15.sp,
                            fontStyle = FontStyle.Italic
                        )
                    }
                }
                else -> {
                    Text(
                        text = "（請匯入本地 GGUF 模型以啟用翻譯）",
                        color = Color(0xFF64748B),
                        fontSize = 14.sp
                    )
                }
            }
        }
    }
}

/**
 * 講話中的即時原文草稿（淺灰色斜體，每 0.2 秒刷新，未定稿前不觸發翻譯）
 */
@Composable
private fun LiveDraftSubtitleItem(draftText: String) {
    Card(
        modifier = Modifier.fillMaxWidth(),
        colors = CardDefaults.cardColors(containerColor = Color(0xFF121620)),
        shape = RoundedCornerShape(14.dp)
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp, vertical = 14.dp)
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Box(
                    modifier = Modifier
                        .size(8.dp)
                        .clip(CircleShape)
                        .background(Color(0xFF38BDF8))
                )
                Spacer(modifier = Modifier.width(8.dp))
                Text(
                    text = "即時語音草稿",
                    color = Color(0xFF7B8798),
                    fontSize = 12.sp
                )
            }
            Spacer(modifier = Modifier.height(6.dp))
            Text(
                text = draftText,
                color = DraftSourceColor,
                fontSize = 19.sp,
                lineHeight = 26.sp,
                fontStyle = FontStyle.Italic
            )
        }
    }
}

@Composable
private fun EmptySubtitlePlaceholder(
    activeMode: TranslationMode,
    isListening: Boolean,
    asrReady: Boolean,
    llmReady: Boolean
) {
    Box(
        modifier = Modifier
            .fillMaxSize()
            .padding(32.dp),
        contentAlignment = Alignment.Center
    ) {
        Column(horizontalAlignment = Alignment.CenterHorizontally) {
            Text(
                text = when {
                    isListening -> "正在聆聽（${activeMode.shortLabel}）…"
                    asrReady && llmReady -> "離線引擎已就緒"
                    asrReady -> "ASR 已就緒（待載入翻譯模型）"
                    else -> "正在初始化本地模型…"
                },
                color = Color.White,
                fontSize = 20.sp,
                fontWeight = FontWeight.SemiBold
            )
            Spacer(modifier = Modifier.height(10.dp))
            Text(
                text = activeMode.description,
                color = Color(0xFF7DD3FC),
                fontSize = 13.sp
            )
            Spacer(modifier = Modifier.height(8.dp))
            Text(
                text = if (isListening) {
                    "上排將即時顯示淺灰斜體草稿，語氣停頓約 0.45 秒定稿後，下排即逐字串流翻譯結果。"
                } else {
                    "點擊下方「開始即時字幕」即可 100% 離線收音並同步雙語口譯。"
                },
                color = Color(0xFF8C97A8),
                fontSize = 14.sp,
                lineHeight = 21.sp
            )
        }
    }
}

@Composable
private fun BottomControlBar(
    uiState: SubtitleUiState,
    onToggleListening: () -> Unit
) {
    Surface(
        color = Color(0xFF11151E),
        tonalElevation = 4.dp
    ) {
        Column {
            HorizontalDivider(color = SubtleDividerColor)

            // 錄音中即時顯示麥克風音量條、VAD 人聲狀態與全靜音診斷提示
            if (uiState.isListening) {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(start = 20.dp, end = 20.dp, top = 10.dp)
                ) {
                    Row(
                        modifier = Modifier.fillMaxWidth(),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.SpaceBetween
                    ) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            val dotColor = when {
                                uiState.audioMeter.isDeadSilent -> Color(0xFFF59E0B)
                                uiState.isSpeechDetected -> Color(0xFF4ADE80)
                                else -> Color(0xFF38BDF8)
                            }
                            Box(
                                modifier = Modifier
                                    .size(8.dp)
                                    .clip(CircleShape)
                                    .background(dotColor)
                            )
                            Spacer(modifier = Modifier.width(8.dp))
                            Text(
                                text = when {
                                    uiState.audioMeter.isDeadSilent -> "麥克風無輸入訊號（全靜音）"
                                    uiState.isSpeechDetected -> "偵測到人聲，辨識中…"
                                    else -> "收音中（等待說話）"
                                },
                                color = when {
                                    uiState.audioMeter.isDeadSilent -> Color(0xFFFBBF24)
                                    uiState.isSpeechDetected -> Color(0xFF86EFAC)
                                    else -> Color(0xFF9AA4B2)
                                },
                                fontSize = 12.sp,
                                fontWeight = FontWeight.Medium
                            )
                        }

                        Text(
                            text = "${uiState.activeAudioSource?.label ?: ""} ${uiState.audioMeter.db.toInt()} dB",
                            color = Color(0xFF7B8798),
                            fontSize = 11.sp
                        )
                    }

                    Spacer(modifier = Modifier.height(6.dp))
                    LinearProgressIndicator(
                        progress = { uiState.audioMeter.level.coerceIn(0f, 1f) },
                        modifier = Modifier
                            .fillMaxWidth()
                            .height(6.dp)
                            .clip(RoundedCornerShape(3.dp)),
                        color = if (uiState.isSpeechDetected) Color(0xFF4ADE80) else Color(0xFF38BDF8),
                        trackColor = Color(0xFF1F2736)
                    )

                    if (uiState.audioMeter.isDeadSilent) {
                        Spacer(modifier = Modifier.height(6.dp))
                        Text(
                            text = "提示：若在 Android 模擬器測試，請點擊右側「...」→ Microphone → 開啟「Virtual microphone uses host audio input」。",
                            color = Color(0xFFFCD34D),
                            fontSize = 11.sp,
                            lineHeight = 16.sp
                        )
                    }
                }
            }

            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(horizontal = 20.dp, vertical = 14.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.Center
            ) {
                Button(
                    onClick = onToggleListening,
                    enabled = uiState.canStartListening || uiState.isListening,
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(54.dp),
                    shape = RoundedCornerShape(28.dp),
                    colors = ButtonDefaults.buttonColors(
                        containerColor = if (uiState.isListening) Color(0xFFDC2626) else MaterialTheme.colorScheme.primary,
                        contentColor = if (uiState.isListening) Color.White else MaterialTheme.colorScheme.onPrimary
                    )
                ) {
                    Icon(
                        imageVector = if (uiState.isListening) Icons.Default.Stop else Icons.Default.Mic,
                        contentDescription = null,
                        modifier = Modifier.size(22.dp)
                    )
                    Spacer(modifier = Modifier.width(10.dp))
                    Text(
                        text = if (uiState.isListening) "停止收音" else "開始即時字幕",
                        fontSize = 16.sp,
                        fontWeight = FontWeight.Bold
                    )
                }
            }
        }
    }
}

@Composable
private fun ModelManagerDialog(
    uiState: SubtitleUiState,
    onDismiss: () -> Unit,
    onSelectLlmModel: (File) -> Unit,
    onImportNewModel: () -> Unit
) {
    AlertDialog(
        onDismissRequest = onDismiss,
        containerColor = Color(0xFF171C26),
        titleContentColor = Color.White,
        textContentColor = Color(0xFFD0D7E2),
        title = { Text("本地模型管理 (100% 離線)") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Text(
                    text = "目前模式：${uiState.activeMode.shortLabel}",
                    fontSize = 13.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = Color(0xFF7DD3FC)
                )
                Text(
                    text = "• Moonshine-Medium-EN：${if (uiState.hasMoonshineModel) "已就緒" else "未放置"}",
                    fontSize = 12.sp
                )
                Text(
                    text = "• SenseVoice-Small：${if (uiState.hasSenseVoiceModel) "已就緒" else "未放置 (assets/asr/sensevoice/)"}",
                    fontSize = 12.sp
                )
                HorizontalDivider(color = SubtleDividerColor)
                Text(
                    text = "第二階段 LLM (files/llm/*.gguf)：",
                    fontSize = 13.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = Color.White
                )

                if (uiState.availableLlmModels.isEmpty()) {
                    Text(
                        text = "目前尚無本地 .gguf 檔案。點擊下方按鈕從手機檔案匯入 Qwen3-1.7B-Instruct-Q4_K_M.gguf 或 Qwen2.5-3B-Q4_K_M.gguf。",
                        fontSize = 12.sp,
                        color = Color(0xFF9AA4B2)
                    )
                } else {
                    uiState.availableLlmModels.forEach { file ->
                        val selected = file.name == uiState.activeLlmModelName
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(8.dp))
                                .clickable { onSelectLlmModel(file) }
                                .padding(vertical = 6.dp, horizontal = 4.dp),
                            verticalAlignment = Alignment.CenterVertically
                        ) {
                            RadioButton(
                                selected = selected,
                                onClick = { onSelectLlmModel(file) }
                            )
                            Spacer(modifier = Modifier.width(6.dp))
                            Column(modifier = Modifier.weight(1f)) {
                                Text(
                                    text = file.name,
                                    color = Color.White,
                                    fontSize = 13.sp,
                                    maxLines = 1,
                                    overflow = TextOverflow.Ellipsis
                                )
                                val sizeMb = file.length() / (1024 * 1024)
                                Text(
                                    text = "${sizeMb} MB",
                                    color = Color(0xFF8C97A8),
                                    fontSize = 11.sp
                                )
                            }
                            if (selected) {
                                Icon(
                                    imageVector = Icons.Default.CheckCircle,
                                    contentDescription = "已載入",
                                    tint = Color(0xFF4ADE80),
                                    modifier = Modifier.size(18.dp)
                                )
                            }
                        }
                    }
                }

                Spacer(modifier = Modifier.height(4.dp))
                OutlinedButton(
                    onClick = onImportNewModel,
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Icon(
                        imageVector = Icons.Default.FolderOpen,
                        contentDescription = null,
                        modifier = Modifier.size(18.dp)
                    )
                    Spacer(modifier = Modifier.width(8.dp))
                    Text("從手機匯入 .gguf 模型")
                }
            }
        },
        confirmButton = {
            TextButton(onClick = onDismiss) {
                Text("關閉")
            }
        }
    )
}
