package com.bilingual.subtitle.asr

import android.os.SystemClock
import android.util.Log
import com.bilingual.subtitle.audio.AudioCaptureManager
import com.bilingual.subtitle.model.AsrBackend
import com.bilingual.subtitle.model.TranslationDirection
import com.bilingual.subtitle.model.TranslationMode
import com.k2fsa.sherpa.onnx.FeatureConfig
import com.k2fsa.sherpa.onnx.OfflineModelConfig
import com.k2fsa.sherpa.onnx.OfflineMoonshineModelConfig
import com.k2fsa.sherpa.onnx.OfflineRecognizer
import com.k2fsa.sherpa.onnx.OfflineRecognizerConfig
import com.k2fsa.sherpa.onnx.OfflineSenseVoiceModelConfig
import com.k2fsa.sherpa.onnx.SileroVadModelConfig
import com.k2fsa.sherpa.onnx.Vad
import com.k2fsa.sherpa.onnx.VadModelConfig
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.Closeable

/**
 * 第一階段 ASR 單句定稿結果（含自動偵測或鎖定的翻譯方向）
 */
data class AsrFinalResult(
    val text: String,
    val direction: TranslationDirection
)

/**
 * 第一階段 ASR 引擎：Sherpa-ONNX（Silero VAD + 雙模型切換：Moonshine-Medium-EN / SenseVoice-Small）
 *
 * 行為規格：
 * - CPU 4 執行緒 INT8 模式，同一時間僅常駐當前所選 ASR 模型以節省記憶體
 * - 每 0.2 秒刷新一次上排即時原文草稿（淺灰斜體）
 * - Silero VAD 偵測約 0.45 秒無聲停頓後輸出定稿（白色正體），並判定本句翻譯方向
 */
class SherpaAsrEngine : Closeable {

    companion object {
        private const val TAG = "SherpaAsrEngine"
        private const val SAMPLE_RATE = AudioCaptureManager.SAMPLE_RATE // 16000 Hz

        private const val DRAFT_INTERVAL_MS = 200L
        private const val MIN_DRAFT_SAMPLES = (SAMPLE_RATE * 0.35f).toInt()
        private const val MIN_DECODE_SAMPLES = (SAMPLE_RATE * 0.15f).toInt()
        private const val PRE_ROLL_SAMPLES = (SAMPLE_RATE * 0.25f).toInt()
        private const val MAX_DRAFT_SAMPLES = SAMPLE_RATE * 16
        private const val SILENCE_ABORT_DRAFT_MS = 650L

        private val SPECIAL_TAG_REGEX = Regex("<\\|[^|]+\\|>")
        private val MULTI_SPACE_REGEX = Regex("\\s+")
    }

    private val lock = Any()

    private var vad: Vad? = null
    private var recognizer: OfflineRecognizer? = null
    private var currentMode: TranslationMode = TranslationMode.EN_TO_ZH_PRO

    private val preRollBuffer = FloatRingBuffer(PRE_ROLL_SAMPLES)
    private val activeSpeechBuffer = FloatSampleBuffer(SAMPLE_RATE * 4)

    private var inSpeech = false
    private var silenceStartMs = 0L
    private var lastDraftDecodeMs = 0L
    private var lastDraftSampleCount = 0
    private var lastDraftText = ""

    @Volatile
    var isInitialized: Boolean = false
        private set

    /**
     * 依據指定模式載入 Silero VAD 與對應的 ASR 辨識器（Moonshine 或 SenseVoice）
     */
    suspend fun initialize(
        paths: AsrModelPaths,
        mode: TranslationMode
    ): Result<Unit> = withContext(Dispatchers.IO) {
        runCatching {
            synchronized(lock) {
                // 釋放舊 Recognizer；VAD 可於首次建立後重複使用，降低模式切換耗時
                releaseRecognizerLocked()

                if (vad == null) {
                    val vadConfig = VadModelConfig(
                        sileroVadModelConfig = SileroVadModelConfig(
                            model = paths.sileroVadPath,
                            threshold = 0.35f,
                            minSilenceDuration = 0.45f,
                            minSpeechDuration = 0.20f,
                            windowSize = 512,
                            maxSpeechDuration = 15.0f
                        ),
                        sampleRate = SAMPLE_RATE,
                        numThreads = 1,
                        provider = "cpu",
                        debug = false
                    )
                    vad = Vad(assetManager = null, config = vadConfig)
                } else {
                    vad?.reset()
                }

                val modelConfig = when (mode.backend) {
                    AsrBackend.MOONSHINE_EN -> {
                        val ms = requireNotNull(paths.moonshine) {
                            "找不到 Moonshine-Medium-EN 模型，請確認 assets/asr/moonshine/ 檔案完整"
                        }
                        OfflineModelConfig(
                            moonshine = OfflineMoonshineModelConfig(
                                preprocessor = ms.preprocessorPath,
                                encoder = ms.encoderPath,
                                uncachedDecoder = ms.uncachedDecoderPath,
                                cachedDecoder = ms.cachedDecoderPath
                            ),
                            tokens = ms.tokensPath,
                            numThreads = 4,
                            debug = false,
                            provider = "cpu"
                        )
                    }

                    AsrBackend.SENSE_VOICE -> {
                        val sv = requireNotNull(paths.senseVoice) {
                            "尚未放入 SenseVoice-Small 模型（assets/asr/sensevoice/model.int8.onnx 與 tokens.txt）"
                        }
                        OfflineModelConfig(
                            senseVoice = OfflineSenseVoiceModelConfig(
                                model = sv.modelPath,
                                language = mode.senseVoiceLanguage,
                                useInverseTextNormalization = true
                            ),
                            tokens = sv.tokensPath,
                            numThreads = 4,
                            debug = false,
                            provider = "cpu"
                        )
                    }
                }

                val recognizerConfig = OfflineRecognizerConfig(
                    featConfig = FeatureConfig(
                        sampleRate = SAMPLE_RATE,
                        featureDim = 80
                    ),
                    modelConfig = modelConfig,
                    decodingMethod = "greedy_search"
                )

                recognizer = OfflineRecognizer(assetManager = null, config = recognizerConfig)
                currentMode = mode
                resetStateLocked()
                isInitialized = true
                Log.i(TAG, "Sherpa-ONNX initialized for mode=${mode.name} (backend=${mode.backend}, 4T CPU)")
            }
            Unit
        }
    }

    /**
     * 批次餵入錄音塊：更新 VAD、優先輸出已達 0.45 秒停頓的定稿句子，並每 0.2 秒刷新即時草稿
     */
    fun processAudioChunks(
        chunks: List<FloatArray>,
        onSpeechStateChanged: (Boolean) -> Unit = {},
        onDraftUpdated: (String) -> Unit,
        onSentenceFinalized: (AsrFinalResult) -> Unit
    ) {
        synchronized(lock) {
            val activeVad = vad ?: return
            if (chunks.isEmpty()) return

            val nowMs = SystemClock.elapsedRealtime()
            var latestSpeechDetected = inSpeech

            for (chunk in chunks) {
                if (chunk.isEmpty()) continue
                activeVad.acceptWaveform(chunk)
                val speechDetected = activeVad.isSpeechDetected()
                latestSpeechDetected = speechDetected

                if (speechDetected) {
                    if (!inSpeech) {
                        inSpeech = true
                        silenceStartMs = 0L
                        activeSpeechBuffer.clear()
                        val preRoll = preRollBuffer.snapshot()
                        if (preRoll.isNotEmpty()) {
                            activeSpeechBuffer.append(preRoll)
                        }
                        Log.d(TAG, "VAD speech started")
                    }
                    silenceStartMs = 0L
                    if (activeSpeechBuffer.size + chunk.size <= MAX_DRAFT_SAMPLES) {
                        activeSpeechBuffer.append(chunk)
                    }
                } else {
                    if (inSpeech) {
                        if (activeSpeechBuffer.size + chunk.size <= MAX_DRAFT_SAMPLES) {
                            activeSpeechBuffer.append(chunk)
                        }
                        if (silenceStartMs == 0L) {
                            silenceStartMs = nowMs
                        }
                    } else {
                        preRollBuffer.append(chunk)
                    }
                }
            }

            onSpeechStateChanged(latestSpeechDetected)

            // 1. 優先處理所有已偵測到 0.45 秒無聲停頓的完整定稿語音段
            var emittedFinal = false
            while (!activeVad.empty()) {
                val segment = activeVad.front()
                activeVad.pop()

                val decoded = decodeSamplesLocked(segment.samples)
                clearDraftStateLocked()
                onSpeechStateChanged(false)
                emittedFinal = true

                if (decoded != null) {
                    Log.i(TAG, "ASR finalized [${decoded.direction}]: ${decoded.text}")
                    onSentenceFinalized(decoded)
                } else {
                    onDraftUpdated("")
                }
            }

            if (emittedFinal) {
                return
            }

            if (inSpeech && silenceStartMs > 0L && nowMs - silenceStartMs >= SILENCE_ABORT_DRAFT_MS) {
                clearDraftStateLocked()
                onDraftUpdated("")
                return
            }

            // 2. 每 0.2 秒更新上排即時原文草稿
            if (inSpeech &&
                activeSpeechBuffer.size >= MIN_DRAFT_SAMPLES &&
                activeSpeechBuffer.size > lastDraftSampleCount &&
                nowMs - lastDraftDecodeMs >= DRAFT_INTERVAL_MS
            ) {
                val snapshot = activeSpeechBuffer.toFloatArray()
                val decoded = decodeSamplesLocked(snapshot)
                lastDraftDecodeMs = SystemClock.elapsedRealtime()
                lastDraftSampleCount = activeSpeechBuffer.size

                val draftText = decoded?.text.orEmpty()
                if (draftText.isNotEmpty() && draftText != lastDraftText) {
                    lastDraftText = draftText
                    onDraftUpdated(draftText)
                }
            }
        }
    }

    /**
     * 停止收音時刷新 VAD 緩衝區，將最後一句尚未停頓完畢的語音定稿輸出
     */
    fun flushRemaining(
        onDraftCleared: () -> Unit,
        onSentenceFinalized: (AsrFinalResult) -> Unit
    ) {
        synchronized(lock) {
            val activeVad = vad ?: return
            activeVad.flush()

            var emittedFinal = false
            while (!activeVad.empty()) {
                val segment = activeVad.front()
                activeVad.pop()

                val decoded = decodeSamplesLocked(segment.samples)
                if (decoded != null) {
                    emittedFinal = true
                    onSentenceFinalized(decoded)
                }
            }

            if (!emittedFinal && activeSpeechBuffer.size >= MIN_DRAFT_SAMPLES) {
                val fallback = decodeSamplesLocked(activeSpeechBuffer.toFloatArray())
                if (fallback != null) {
                    onSentenceFinalized(fallback)
                }
            }

            activeVad.reset()
            resetStateLocked()
            onDraftCleared()
        }
    }

    fun resetSession() {
        synchronized(lock) {
            vad?.reset()
            resetStateLocked()
        }
    }

    override fun close() {
        synchronized(lock) {
            releaseAllLocked()
        }
    }

    private fun decodeSamplesLocked(samples: FloatArray): AsrFinalResult? {
        val activeRecognizer = recognizer ?: return null
        if (samples.size < MIN_DECODE_SAMPLES) {
            return null
        }
        val stream = activeRecognizer.createStream()
        return try {
            stream.acceptWaveform(samples, SAMPLE_RATE)
            activeRecognizer.decode(stream)
            val result = activeRecognizer.getResult(stream)
            val cleaned = cleanTranscript(result.text)
            if (cleaned.isEmpty()) {
                null
            } else {
                val direction = resolveDirection(currentMode, cleaned, result.lang)
                AsrFinalResult(text = cleaned, direction = direction)
            }
        } catch (e: Throwable) {
            Log.e(TAG, "ASR decode failed (mode=${currentMode.name})", e)
            null
        } finally {
            stream.release()
        }
    }

    /**
     * 判斷單句實際翻譯方向：
     * - 鎖定模式直接沿用指定方向
     * - AUTO_BIDIRECTIONAL 結合中文字元數（支援台灣中英夾雜）與 SenseVoice lang 標籤，避免誤跳日韓文
     */
    private fun resolveDirection(
        mode: TranslationMode,
        text: String,
        detectedLang: String
    ): TranslationDirection = when (mode) {
        TranslationMode.EN_TO_ZH_PRO,
        TranslationMode.EN_TO_ZH_FAST -> TranslationDirection.EN_TO_ZH

        TranslationMode.ZH_TO_EN -> TranslationDirection.ZH_TO_EN

        TranslationMode.AUTO_BIDIRECTIONAL -> {
            var cjkCount = 0
            var latinCount = 0
            for (ch in text) {
                when {
                    ch in '\u4E00'..'\u9FFF' -> cjkCount++
                    ch in 'A'..'Z' || ch in 'a'..'z' -> latinCount++
                }
            }
            when {
                // 含 2 個以上中文字，或中文字占比高（涵蓋「這個 API 很慢」等中英混講）→ 翻英文
                cjkCount >= 2 || (cjkCount >= 1 && cjkCount * 2 >= latinCount) -> TranslationDirection.ZH_TO_EN
                latinCount > 0 -> TranslationDirection.EN_TO_ZH
                else -> {
                    val normLang = detectedLang.lowercase()
                    if (normLang.contains("zh") || normLang.contains("yue")) {
                        TranslationDirection.ZH_TO_EN
                    } else {
                        TranslationDirection.EN_TO_ZH
                    }
                }
            }
        }
    }

    private fun cleanTranscript(raw: String): String {
        return raw
            .replace(SPECIAL_TAG_REGEX, " ")
            .replace(MULTI_SPACE_REGEX, " ")
            .trim()
    }

    private fun clearDraftStateLocked() {
        inSpeech = false
        silenceStartMs = 0L
        lastDraftSampleCount = 0
        lastDraftText = ""
        activeSpeechBuffer.clear()
    }

    private fun resetStateLocked() {
        clearDraftStateLocked()
        lastDraftDecodeMs = 0L
        preRollBuffer.clear()
    }

    private fun releaseRecognizerLocked() {
        isInitialized = false
        try {
            recognizer?.release()
        } catch (e: Throwable) {
            Log.w(TAG, "Error releasing OfflineRecognizer", e)
        }
        recognizer = null
    }

    private fun releaseAllLocked() {
        releaseRecognizerLocked()
        try {
            vad?.release()
        } catch (e: Throwable) {
            Log.w(TAG, "Error releasing VAD", e)
        }
        vad = null
        resetStateLocked()
    }
}

private class FloatSampleBuffer(initialCapacity: Int) {
    private var data = FloatArray(initialCapacity.coerceAtLeast(1024))
    var size: Int = 0
        private set

    fun append(samples: FloatArray) {
        if (samples.isEmpty()) return
        val required = size + samples.size
        if (required > data.size) {
            var newCapacity = data.size
            while (newCapacity < required) {
                newCapacity *= 2
            }
            data = data.copyOf(newCapacity)
        }
        System.arraycopy(samples, 0, data, size, samples.size)
        size = required
    }

    fun toFloatArray(): FloatArray = data.copyOf(size)

    fun clear() {
        size = 0
    }
}

private class FloatRingBuffer(private val capacity: Int) {
    private val buffer = FloatArray(capacity)
    private var writeIndex = 0
    private var count = 0

    fun append(samples: FloatArray) {
        if (samples.isEmpty() || capacity <= 0) return
        if (samples.size >= capacity) {
            System.arraycopy(samples, samples.size - capacity, buffer, 0, capacity)
            writeIndex = 0
            count = capacity
            return
        }
        val firstPart = minOf(samples.size, capacity - writeIndex)
        System.arraycopy(samples, 0, buffer, writeIndex, firstPart)
        val remaining = samples.size - firstPart
        if (remaining > 0) {
            System.arraycopy(samples, firstPart, buffer, 0, remaining)
        }
        writeIndex = (writeIndex + samples.size) % capacity
        count = minOf(capacity, count + samples.size)
    }

    fun snapshot(): FloatArray {
        if (count == 0) return FloatArray(0)
        val out = FloatArray(count)
        val start = (writeIndex - count + capacity) % capacity
        val firstPart = minOf(count, capacity - start)
        System.arraycopy(buffer, start, out, 0, firstPart)
        val remaining = count - firstPart
        if (remaining > 0) {
            System.arraycopy(buffer, 0, out, firstPart, remaining)
        }
        return out
    }

    fun clear() {
        writeIndex = 0
        count = 0
    }
}
