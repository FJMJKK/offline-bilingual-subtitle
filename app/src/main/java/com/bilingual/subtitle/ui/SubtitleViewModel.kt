package com.bilingual.subtitle.ui

import android.app.Application
import android.net.Uri
import android.provider.OpenableColumns
import android.util.Log
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import com.bilingual.subtitle.asr.AsrFinalResult
import com.bilingual.subtitle.asr.AsrModelPaths
import com.bilingual.subtitle.asr.AssetExtractor
import com.bilingual.subtitle.asr.SherpaAsrEngine
import com.bilingual.subtitle.audio.ActiveAudioSource
import com.bilingual.subtitle.audio.AudioCaptureManager
import com.bilingual.subtitle.audio.AudioMeterState
import com.bilingual.subtitle.llm.LlamaConfig
import com.bilingual.subtitle.llm.LlamaTranslator
import com.bilingual.subtitle.model.AsrBackend
import com.bilingual.subtitle.model.ContextPair
import com.bilingual.subtitle.model.SubtitleEntry
import com.bilingual.subtitle.model.TranslationDirection
import com.bilingual.subtitle.model.TranslationMode
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.io.FileOutputStream
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.atomic.AtomicLong

sealed interface EngineLoadState {
    data object Idle : EngineLoadState
    data class Loading(val message: String, val progress: Float? = null) : EngineLoadState
    data class Ready(val detail: String) : EngineLoadState
    data class MissingModel(val message: String) : EngineLoadState
    data class Error(val message: String) : EngineLoadState
}

data class SubtitleUiState(
    val activeMode: TranslationMode = TranslationMode.EN_TO_ZH_PRO,
    val hasMoonshineModel: Boolean = false,
    val hasSenseVoiceModel: Boolean = false,
    val asrState: EngineLoadState = EngineLoadState.Idle,
    val llmState: EngineLoadState = EngineLoadState.Idle,
    val availableLlmModels: List<File> = emptyList(),
    val activeLlmModelName: String? = null,
    val isListening: Boolean = false,
    val activeAudioSource: ActiveAudioSource? = null,
    val audioMeter: AudioMeterState = AudioMeterState(),
    val isSpeechDetected: Boolean = false,
    /** 目前正在講話中的即時原文草稿（淺灰色斜體） */
    val currentDraftText: String = "",
    /** 已定稿的雙語字幕列表（原文白色正體 + 目標語言串流翻譯） */
    val entries: List<SubtitleEntry> = emptyList(),
    val errorBanner: String? = null
) {
    val canStartListening: Boolean
        get() = asrState is EngineLoadState.Ready

    val hasTranscript: Boolean
        get() = entries.isNotEmpty()

    fun isModeModelAvailable(mode: TranslationMode): Boolean = when (mode.backend) {
        AsrBackend.MOONSHINE_EN -> hasMoonshineModel
        AsrBackend.SENSE_VOICE -> hasSenseVoiceModel
    }
}

private data class TranslationRequest(
    val entryId: Long,
    val sourceText: String,
    val direction: TranslationDirection
)

class SubtitleViewModel(application: Application) : AndroidViewModel(application) {

    companion object {
        private const val TAG = "SubtitleViewModel"
        private const val AUDIO_CHANNEL_CAPACITY = 96
        private const val COPY_BUFFER_SIZE = 128 * 1024
    }

    private val appContext = application.applicationContext
    private val audioCaptureManager = AudioCaptureManager()
    private val asrEngine = SherpaAsrEngine().apply {
        // 除錯：開啟 SherpaAsrEngine.DEBUG_DUMP_SEGMENTS 後，定稿片段存至 filesDir/asr_debug/*.wav
        if (SherpaAsrEngine.DEBUG_DUMP_SEGMENTS) {
            debugDumpDir = File(appContext.filesDir, SherpaAsrEngine.DEBUG_DUMP_DIR_NAME)
        }
    }
    private val llamaTranslator = LlamaTranslator()

    private val entryIdGenerator = AtomicLong(1L)
    private val translationQueue = Channel<TranslationRequest>(Channel.UNLIMITED)

    /** 僅在 LLMThread 存取的近期已翻譯雙語語境（固定保留前 1~2 句，支援雙向對話連貫） */
    private val recentContextHistory = ArrayDeque<ContextPair>()

    private val _uiState = MutableStateFlow(SubtitleUiState())
    val uiState: StateFlow<SubtitleUiState> = _uiState.asStateFlow()

    private var cachedAsrPaths: AsrModelPaths? = null

    private var audioProducerJob: Job? = null
    private var asrConsumerJob: Job? = null
    private var llmWorkerJob: Job? = null
    private var modeSwitchJob: Job? = null

    init {
        startLlmWorker()
        initializeEngines()
    }

    /**
     * 啟動初始化：
     * 1. 解壓 `assets/asr/`（Silero VAD + Moonshine-Medium-EN + 選用 SenseVoice-Small）至 `filesDir/asr/`
     * 2. 載入目前模式對應的 ASR 引擎
     * 3. 同步於獨立 LLMThread 掃描並載入本地 GGUF 翻譯模型
     */
    fun initializeEngines() {
        viewModelScope.launch {
            _uiState.update {
                it.copy(
                    asrState = EngineLoadState.Loading("正在檢查並解壓 ASR 語音模型…"),
                    errorBanner = null
                )
            }

            val extractResult = AssetExtractor.ensureAsrModelsExtracted(appContext) { file, done, total ->
                val progress = if (total > 0) done.toFloat() / total else null
                _uiState.update {
                    it.copy(
                        asrState = EngineLoadState.Loading(
                            message = "解壓 ASR 模型 ($done/$total)：$file",
                            progress = progress
                        )
                    )
                }
            }

            extractResult.fold(
                onSuccess = { paths ->
                    cachedAsrPaths = paths
                    val initialMode = when {
                        paths.hasMoonshine -> TranslationMode.EN_TO_ZH_PRO
                        paths.hasSenseVoice -> TranslationMode.AUTO_BIDIRECTIONAL
                        else -> TranslationMode.EN_TO_ZH_PRO
                    }
                    _uiState.update {
                        it.copy(
                            activeMode = initialMode,
                            hasMoonshineModel = paths.hasMoonshine,
                            hasSenseVoiceModel = paths.hasSenseVoice
                        )
                    }
                    loadAsrForMode(paths, initialMode, resumeListening = false)
                },
                onFailure = { err ->
                    Log.e(TAG, "ASR extract failed", err)
                    _uiState.update {
                        it.copy(asrState = EngineLoadState.Error("ASR 模型解壓失敗：${err.message}"))
                    }
                }
            )
        }

        viewModelScope.launch {
            scanAndLoadDefaultLlmModel()
        }
    }

    /**
     * 切換四種口譯模式（英→繁中 專業 / 英→繁中 極速 / 中→英 / 中英自動）
     * 若當下正在收音，會自動暫停、切換對應 ASR 引擎（約 0.5~1 秒）並無縫恢復收音。
     */
    fun selectTranslationMode(targetMode: TranslationMode) {
        val currentState = _uiState.value
        if (targetMode == currentState.activeMode && currentState.asrState is EngineLoadState.Ready) {
            return
        }

        val paths = cachedAsrPaths
        if (paths == null) {
            _uiState.update { it.copy(errorBanner = "ASR 模型尚未解壓完成，請稍候再切換") }
            return
        }

        if (!currentState.isModeModelAvailable(targetMode)) {
            val hint = when (targetMode.backend) {
                AsrBackend.SENSE_VOICE ->
                    "此模式需要 SenseVoice-Small 模型：請將 model.int8.onnx 與 tokens.txt 放入 app/src/main/assets/asr/sensevoice/ 後重新安裝 APK"
                AsrBackend.MOONSHINE_EN ->
                    "找不到 Moonshine-Medium-EN 模型，請確認 assets/asr/moonshine/ 檔案完整"
            }
            _uiState.update { it.copy(errorBanner = hint) }
            return
        }

        val wasListening = currentState.isListening
        modeSwitchJob?.cancel()
        modeSwitchJob = viewModelScope.launch {
            if (wasListening) {
                stopListeningAndAwait()
            }
            _uiState.update { it.copy(activeMode = targetMode, errorBanner = null) }
            loadAsrForMode(paths, targetMode, resumeListening = wasListening)
        }
    }

    private suspend fun loadAsrForMode(
        paths: AsrModelPaths,
        mode: TranslationMode,
        resumeListening: Boolean
    ) {
        val engineLabel = when (mode.backend) {
            AsrBackend.MOONSHINE_EN -> "Moonshine-Medium-EN"
            AsrBackend.SENSE_VOICE -> "SenseVoice-Small (${mode.senseVoiceLanguage})"
        }
        _uiState.update {
            it.copy(
                asrState = EngineLoadState.Loading("正在載入 $engineLabel (4 執行緒 INT8)…"),
                currentDraftText = ""
            )
        }

        asrEngine.initialize(paths, mode).fold(
            onSuccess = {
                _uiState.update {
                    it.copy(
                        activeMode = mode,
                        asrState = EngineLoadState.Ready("$engineLabel + Silero VAD")
                    )
                }
                if (resumeListening) {
                    startListening()
                }
            },
            onFailure = { err ->
                Log.e(TAG, "ASR init failed for mode=${mode.name}", err)
                _uiState.update {
                    it.copy(asrState = EngineLoadState.Error("ASR 載入失敗：${err.message}"))
                }
            }
        )
    }

    fun scanAndLoadDefaultLlmModel() {
        viewModelScope.launch {
            val models = listLocalLlmModels()
            _uiState.update { it.copy(availableLlmModels = models) }

            val preferred = models.firstOrNull {
                it.name.equals(LlamaTranslator.DEFAULT_MODEL_FILENAME, ignoreCase = true)
            } ?: models.firstOrNull()

            if (preferred == null) {
                val llmDir = File(appContext.filesDir, LlamaTranslator.DEFAULT_MODEL_DIR)
                _uiState.update {
                    it.copy(
                        llmState = EngineLoadState.MissingModel(
                            "尚未在 ${llmDir.name}/ 找到 .gguf 模型，請點擊匯入 Qwen3-1.7B-Instruct-Q4_K_M.gguf"
                        ),
                        activeLlmModelName = null
                    )
                }
            } else {
                loadLlmModel(preferred)
            }
        }
    }

    fun loadLlmModel(modelFile: File) {
        viewModelScope.launch {
            llamaTranslator.cancelCurrentTranslation()
            _uiState.update {
                it.copy(
                    llmState = EngineLoadState.Loading("正在載入 ${modelFile.name} (4 執行緒 CPU)…"),
                    errorBanner = null
                )
            }

            val result = llamaTranslator.loadModel(modelFile, LlamaConfig(threads = 4))
            result.fold(
                onSuccess = {
                    val models = listLocalLlmModels()
                    _uiState.update {
                        it.copy(
                            availableLlmModels = models,
                            activeLlmModelName = modelFile.name,
                            llmState = EngineLoadState.Ready(modelFile.name)
                        )
                    }
                },
                onFailure = { err ->
                    Log.e(TAG, "LLM load failed", err)
                    _uiState.update {
                        it.copy(
                            llmState = EngineLoadState.Error("LLM 載入失敗：${err.message}"),
                            activeLlmModelName = null
                        )
                    }
                }
            )
        }
    }

    fun importLlmModelFromUri(uri: Uri) {
        viewModelScope.launch {
            val llmDir = File(appContext.filesDir, LlamaTranslator.DEFAULT_MODEL_DIR).apply { mkdirs() }
            val (displayName, totalBytes) = withContext(Dispatchers.IO) { queryUriMetadata(uri) }
            val safeName = displayName.takeIf { it.endsWith(".gguf", ignoreCase = true) }
                ?: if (displayName.isNotBlank()) "$displayName.gguf" else LlamaTranslator.DEFAULT_MODEL_FILENAME

            val destFile = File(llmDir, safeName)
            val tempFile = File(llmDir, "$safeName.importing")

            _uiState.update {
                it.copy(
                    llmState = EngineLoadState.Loading("正在匯入 $safeName…", progress = 0f),
                    errorBanner = null
                )
            }

            val copyResult = withContext(Dispatchers.IO) {
                runCatching {
                    appContext.contentResolver.openInputStream(uri)?.use { input ->
                        FileOutputStream(tempFile).use { output ->
                            val buf = ByteArray(COPY_BUFFER_SIZE)
                            var copied = 0L
                            var lastReportedPercent = -1
                            while (true) {
                                val read = input.read(buf)
                                if (read <= 0) break
                                output.write(buf, 0, read)
                                copied += read
                                if (totalBytes > 0L) {
                                    val percent = ((copied * 100) / totalBytes).toInt().coerceIn(0, 100)
                                    if (percent != lastReportedPercent) {
                                        lastReportedPercent = percent
                                        _uiState.update {
                                            it.copy(
                                                llmState = EngineLoadState.Loading(
                                                    message = "匯入模型中 ($percent%)：$safeName",
                                                    progress = percent / 100f
                                                )
                                            )
                                        }
                                    }
                                }
                            }
                            output.flush()
                        }
                    } ?: error("無法開啟選取的檔案")

                    if (destFile.exists()) destFile.delete()
                    check(tempFile.renameTo(destFile)) { "無法儲存匯入的模型檔案" }
                    destFile
                }.onFailure {
                    tempFile.delete()
                }
            }

            copyResult.fold(
                onSuccess = { savedFile -> loadLlmModel(savedFile) },
                onFailure = { err ->
                    Log.e(TAG, "Import GGUF failed", err)
                    _uiState.update {
                        it.copy(llmState = EngineLoadState.Error("模型匯入失敗：${err.message}"))
                    }
                }
            )
        }
    }

    fun startListening() {
        if (_uiState.value.isListening) return
        if (!asrEngine.isInitialized) {
            _uiState.update { it.copy(errorBanner = "ASR 引擎尚未準備完成，請稍候") }
            return
        }

        asrEngine.resetSession()
        _uiState.update {
            it.copy(
                isListening = true,
                currentDraftText = "",
                errorBanner = null
            )
        }

        val audioChannel = Channel<FloatArray>(AUDIO_CHANNEL_CAPACITY)

        audioProducerJob = viewModelScope.launch(Dispatchers.IO) {
            try {
                audioCaptureManager.captureAudioFlow(
                    onAudioSourceSelected = { source ->
                        _uiState.update { it.copy(activeAudioSource = source) }
                    },
                    onMeterUpdated = { meter ->
                        _uiState.update { it.copy(audioMeter = meter) }
                    }
                ).collect { chunk ->
                    audioChannel.trySend(chunk)
                }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Throwable) {
                Log.e(TAG, "Audio capture error", e)
                _uiState.update {
                    it.copy(
                        isListening = false,
                        isSpeechDetected = false,
                        audioMeter = AudioMeterState(),
                        errorBanner = "錄音錯誤：${e.message}"
                    )
                }
            } finally {
                audioChannel.close()
            }
        }

        asrConsumerJob = viewModelScope.launch(Dispatchers.IO) {
            val batch = ArrayList<FloatArray>(16)
            try {
                for (firstChunk in audioChannel) {
                    batch.clear()
                    batch.add(firstChunk)
                    while (true) {
                        val next = audioChannel.tryReceive().getOrNull() ?: break
                        batch.add(next)
                    }

                    asrEngine.processAudioChunks(
                        chunks = batch,
                        onSpeechStateChanged = { speaking ->
                            if (_uiState.value.isSpeechDetected != speaking) {
                                _uiState.update { it.copy(isSpeechDetected = speaking) }
                            }
                        },
                        onDraftUpdated = { draft ->
                            _uiState.update { it.copy(currentDraftText = draft) }
                        },
                        onSentenceFinalized = { finalResult ->
                            handleFinalizedSentence(finalResult)
                        }
                    )
                }

                asrEngine.flushRemaining(
                    onDraftCleared = {
                        _uiState.update { it.copy(currentDraftText = "") }
                    },
                    onSentenceFinalized = { finalResult ->
                        handleFinalizedSentence(finalResult)
                    }
                )
            } catch (e: CancellationException) {
                throw e
            } catch (e: Throwable) {
                Log.e(TAG, "ASR processing error", e)
                _uiState.update {
                    it.copy(errorBanner = "語音辨識發生錯誤：${e.message}")
                }
            } finally {
                _uiState.update {
                    it.copy(
                        isListening = false,
                        isSpeechDetected = false,
                        audioMeter = AudioMeterState(),
                        currentDraftText = ""
                    )
                }
            }
        }
    }

    fun stopListening() {
        if (!_uiState.value.isListening && audioProducerJob == null) return
        audioProducerJob?.cancel()
        audioProducerJob = null
        _uiState.update { it.copy(isListening = false) }
    }

    private suspend fun stopListeningAndAwait() {
        audioProducerJob?.cancel()
        audioProducerJob = null
        asrConsumerJob?.join()
        asrConsumerJob = null
        _uiState.update { it.copy(isListening = false, currentDraftText = "") }
    }

    fun clearSubtitles() {
        llamaTranslator.cancelCurrentTranslation()
        while (translationQueue.tryReceive().isSuccess) {
            // 排空尚未開始的翻譯請求
        }
        viewModelScope.launch(llamaTranslator.llmDispatcher) {
            recentContextHistory.clear()
        }
        asrEngine.resetSession()
        _uiState.update {
            it.copy(
                currentDraftText = "",
                entries = emptyList(),
                errorBanner = null
            )
        }
    }

    fun dismissErrorBanner() {
        _uiState.update { it.copy(errorBanner = null) }
    }

    fun buildFormattedTranscript(): String {
        val formatter = SimpleDateFormat("HH:mm:ss", Locale.getDefault())
        return buildString {
            _uiState.value.entries.forEachIndexed { idx, entry ->
                if (idx > 0) append("\n\n")
                val timeStr = formatter.format(Date(entry.timestampMs))
                append("[").append(timeStr).append("] (").append(entry.direction.badge).append(")\n")
                when (entry.direction) {
                    TranslationDirection.EN_TO_ZH -> {
                        append("EN: ").append(entry.sourceText).append("\n")
                        append("ZH: ").append(entry.translatedText.ifBlank { "（尚未翻譯）" })
                    }
                    TranslationDirection.ZH_TO_EN -> {
                        append("ZH: ").append(entry.sourceText).append("\n")
                        append("EN: ").append(entry.translatedText.ifBlank { "(Not translated)" })
                    }
                }
            }
        }
    }

    private fun handleFinalizedSentence(result: AsrFinalResult) {
        val cleaned = result.text.trim()
        if (cleaned.isEmpty()) return

        val id = entryIdGenerator.getAndIncrement()
        val shouldTranslate = llamaTranslator.isModelLoaded
        val newEntry = SubtitleEntry(
            id = id,
            sourceText = cleaned,
            translatedText = "",
            direction = result.direction,
            isFinalized = true,
            isTranslating = shouldTranslate
        )

        _uiState.update { state ->
            state.copy(
                currentDraftText = "",
                entries = state.entries + newEntry
            )
        }

        if (shouldTranslate) {
            translationQueue.trySend(
                TranslationRequest(
                    entryId = id,
                    sourceText = cleaned,
                    direction = result.direction
                )
            )
        }
    }

    private fun startLlmWorker() {
        llmWorkerJob = viewModelScope.launch(llamaTranslator.llmDispatcher) {
            for (req in translationQueue) {
                if (!llamaTranslator.isModelLoaded) {
                    updateEntryTranslation(req.entryId, translatedText = "", isTranslating = false)
                    continue
                }

                if (_uiState.value.entries.none { it.id == req.entryId }) {
                    continue
                }

                val historySnapshot = recentContextHistory.toList()
                val result = llamaTranslator.translateStreaming(
                    sourceText = req.sourceText,
                    direction = req.direction,
                    recentHistory = historySnapshot
                ) { _, accumulated ->
                    updateEntryTranslation(
                        entryId = req.entryId,
                        translatedText = accumulated,
                        isTranslating = true
                    )
                }

                result.fold(
                    onSuccess = { finalTranslation ->
                        updateEntryTranslation(
                            entryId = req.entryId,
                            translatedText = finalTranslation,
                            isTranslating = false
                        )
                        if (finalTranslation.isNotBlank()) {
                            recentContextHistory.addLast(
                                ContextPair(
                                    sourceText = req.sourceText,
                                    translatedText = finalTranslation,
                                    direction = req.direction
                                )
                            )
                            while (recentContextHistory.size > LlamaTranslator.MAX_CONTEXT_PAIRS) {
                                recentContextHistory.removeFirst()
                            }
                        }
                    },
                    onFailure = { err ->
                        if (err is CancellationException) {
                            updateEntryTranslation(
                                entryId = req.entryId,
                                translatedText = _uiState.value.entries
                                    .firstOrNull { it.id == req.entryId }?.translatedText.orEmpty(),
                                isTranslating = false
                            )
                        } else {
                            Log.e(TAG, "Translation failed for entry=${req.entryId}", err)
                            updateEntryTranslation(
                                entryId = req.entryId,
                                translatedText = "（翻譯失敗：${err.message}）",
                                isTranslating = false
                            )
                        }
                    }
                )
            }
        }
    }

    private fun updateEntryTranslation(
        entryId: Long,
        translatedText: String,
        isTranslating: Boolean
    ) {
        _uiState.update { state ->
            val idx = state.entries.indexOfLast { it.id == entryId }
            if (idx < 0) return@update state
            val updated = state.entries.toMutableList()
            updated[idx] = updated[idx].copy(
                translatedText = translatedText,
                isTranslating = isTranslating
            )
            state.copy(entries = updated)
        }
    }

    private fun listLocalLlmModels(): List<File> {
        val llmDir = File(appContext.filesDir, LlamaTranslator.DEFAULT_MODEL_DIR)
        if (!llmDir.exists()) return emptyList()
        return llmDir.listFiles()
            ?.filter { it.isFile && it.name.endsWith(".gguf", ignoreCase = true) && it.length() > 0L }
            ?.sortedBy { it.name.lowercase(Locale.US) }
            ?: emptyList()
    }

    private fun queryUriMetadata(uri: Uri): Pair<String, Long> {
        var name = ""
        var size = -1L
        appContext.contentResolver.query(
            uri,
            arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE),
            null,
            null,
            null
        )?.use { cursor ->
            if (cursor.moveToFirst()) {
                val nameIdx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                val sizeIdx = cursor.getColumnIndex(OpenableColumns.SIZE)
                if (nameIdx >= 0) name = cursor.getString(nameIdx).orEmpty()
                if (sizeIdx >= 0) size = cursor.getLong(sizeIdx)
            }
        }
        return name to size
    }

    override fun onCleared() {
        super.onCleared()
        modeSwitchJob?.cancel()
        audioProducerJob?.cancel()
        asrConsumerJob?.cancel()
        llmWorkerJob?.cancel()
        translationQueue.close()
        asrEngine.close()
        llamaTranslator.close()
    }
}
