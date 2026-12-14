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
import java.io.File
import java.io.FileOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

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
 * - Silero VAD 偵測約 0.55 秒無聲停頓後輸出定稿（白色正體），並判定本句翻譯方向
 */
class SherpaAsrEngine : Closeable {

    companion object {
        private const val TAG = "SherpaAsrEngine"
        private const val SAMPLE_RATE = AudioCaptureManager.SAMPLE_RATE // 16000 Hz

        private const val DRAFT_INTERVAL_MS = 200L
        private const val MIN_DRAFT_SAMPLES = (SAMPLE_RATE * 0.35f).toInt()
        private const val MIN_DECODE_SAMPLES = (SAMPLE_RATE * 0.15f).toInt()
        /**
         * 草稿用前導緩衝 0.35 秒（每塊音訊都寫入，永遠是「觸發前最近 0.35 秒」，不會過期）。
         * 註：定稿不再補前導 —— Silero VAD 段落本身已往前包含約 min_speech + 2 個 window 的句首音訊，
         * 再補前導會造成句首重複（如 "The the…"）。
         */
        private const val PRE_ROLL_SAMPLES = (SAMPLE_RATE * 0.35f).toInt()
        /** 辨識前補 0.12 秒前後靜音，提升 Moonshine / SenseVoice 句首與句尾完整度 */
        private const val PAD_SILENCE_SAMPLES = (SAMPLE_RATE * 0.12f).toInt()
        private const val MAX_DRAFT_SAMPLES = SAMPLE_RATE * 16

        /**
         * 除錯開關（預設關閉）：設為 true 後，每個定稿片段（含 pad）會存成 WAV 至 filesDir/asr_debug/，
         * 可用 `adb pull` 取出檢查是否掐頭或句首重複。需由呼叫端設定 [debugDumpDir]。
         */
        const val DEBUG_DUMP_SEGMENTS = false
        const val DEBUG_DUMP_DIR_NAME = "asr_debug"
        private const val DEBUG_DUMP_MAX_FILES = 200

        private val SPECIAL_TAG_REGEX = Regex("<\\|[^|]+\\|>")
        private val MULTI_SPACE_REGEX = Regex("\\s+")
    }

    private val lock = Any()

    private var vad: Vad? = null
    private var recognizer: OfflineRecognizer? = null
    private var currentMode: TranslationMode = TranslationMode.EN_TO_ZH_PRO

    private val preRollBuffer = FloatRingBuffer(PRE_ROLL_SAMPLES)
    private val activeSpeechBuffer = FloatSampleBuffer(SAMPLE_RATE * 4)
    /** 本句觸發時的前導長度（僅供 log） */
    private var preRollSizeAtStart = 0

    /** 非 null 時將定稿片段存成 WAV（僅除錯；見 [DEBUG_DUMP_SEGMENTS]） */
    @Volatile
    var debugDumpDir: File? = null
    private var debugDumpCounter = 0

    private var inSpeech = false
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
                            threshold = 0.28f,
                            minSilenceDuration = 0.55f,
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
     * 批次餵入錄音塊：更新 VAD、優先輸出已達 0.55 秒停頓的定稿句子，並每 0.2 秒刷新即時草稿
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
            var emittedFinal = false

            // 逐塊處理並在每塊後立刻檢查 vad.empty()，避免把「下一句的開頭」和「上一句結尾」混在一起誤刪！
            for (chunk in chunks) {
                if (chunk.isEmpty()) continue
                activeVad.acceptWaveform(chunk)
                val speechDetected = activeVad.isSpeechDetected()
                latestSpeechDetected = speechDetected

                if (speechDetected && !inSpeech) {
                    inSpeech = true
                    activeSpeechBuffer.clear()
                    // 前導僅用於草稿顯示（定稿用 Silero 段落本身，已含句首）
                    val preRoll = preRollBuffer.snapshot()
                    preRollSizeAtStart = preRoll.size
                    if (preRoll.isNotEmpty()) {
                        activeSpeechBuffer.append(preRoll)
                    }
                    Log.d(TAG, "VAD speech started (preRoll=${preRoll.size} samples)")
                }
                if (inSpeech && activeSpeechBuffer.size + chunk.size <= MAX_DRAFT_SAMPLES) {
                    activeSpeechBuffer.append(chunk)
                }
                // 每塊都寫入前導環形緩衝（不論是否在說話），確保下次觸發時前導永遠是最新音訊
                preRollBuffer.append(chunk)

                // 立刻取出本 chunk 剛觸發的定稿語音段，不吞掉後續 chunk 的新句子開頭
                while (!activeVad.empty()) {
                    val segment = activeVad.front()
                    activeVad.pop()

                    val segmentSamples = segment.samples
                    val padded = padSilence(segmentSamples)
                    Log.d(
                        TAG,
                        "VAD segment: segment=${segmentSamples.size} preRollAtStart=$preRollSizeAtStart " +
                            "activeBuffer=${activeSpeechBuffer.size} lastDraft=\"$lastDraftText\""
                    )
                    dumpSegmentIfEnabledLocked(padded, "seg")

                    val decoded = decodeSamplesLocked(padded) ?: draftFallbackLocked()
                    clearDraftStateLocked()
                    latestSpeechDetected = activeVad.isSpeechDetected()
                    emittedFinal = true

                    if (decoded != null) {
                        Log.i(TAG, "ASR finalized [${decoded.direction}]: ${decoded.text}")
                        onSentenceFinalized(decoded)
                    } else {
                        onDraftUpdated("")
                    }
                }
            }

            onSpeechStateChanged(latestSpeechDetected)

            if (emittedFinal) {
                return
            }

            // 2. 每 0.2 秒更新上排即時原文草稿
            if (inSpeech &&
                activeSpeechBuffer.size >= MIN_DRAFT_SAMPLES &&
                activeSpeechBuffer.size > lastDraftSampleCount &&
                nowMs - lastDraftDecodeMs >= DRAFT_INTERVAL_MS
            ) {
                val snapshot = padSilence(activeSpeechBuffer.toFloatArray())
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

                val padded = padSilence(segment.samples)
                Log.d(TAG, "VAD flush segment: segment=${segment.samples.size} activeBuffer=${activeSpeechBuffer.size}")
                dumpSegmentIfEnabledLocked(padded, "flush")
                val decoded = decodeSamplesLocked(padded) ?: draftFallbackLocked()
                lastDraftText = ""
                if (decoded != null) {
                    emittedFinal = true
                    onSentenceFinalized(decoded)
                }
            }

            if (!emittedFinal && activeSpeechBuffer.size >= MIN_DRAFT_SAMPLES) {
                val fallback = decodeSamplesLocked(padSilence(activeSpeechBuffer.toFloatArray()))
                    ?: draftFallbackLocked()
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
        lastDraftSampleCount = 0
        lastDraftText = ""
        preRollSizeAtStart = 0
        activeSpeechBuffer.clear()
    }

    /**
     * 防蒸發：定稿重新解碼結果為空時，若畫面上已有草稿文字，直接以草稿作為定稿，
     * 不再呼叫 onDraftUpdated("") 讓已顯示的文字消失。
     */
    private fun draftFallbackLocked(): AsrFinalResult? {
        val draft = lastDraftText
        if (draft.isEmpty()) return null
        Log.w(TAG, "Final decode empty; keeping last draft as final: $draft")
        return AsrFinalResult(text = draft, direction = resolveDirection(currentMode, draft, ""))
    }

    /** 除錯用：將定稿片段（16kHz mono float）存成 16-bit PCM WAV */
    private fun dumpSegmentIfEnabledLocked(samples: FloatArray, tag: String) {
        val dir = debugDumpDir ?: return
        if (debugDumpCounter >= DEBUG_DUMP_MAX_FILES) return
        try {
            if (!dir.exists()) dir.mkdirs()
            val stamp = SimpleDateFormat("HHmmss_SSS", Locale.US).format(Date())
            val file = File(dir, "${stamp}_${tag}_${debugDumpCounter++}.wav")
            writeWav16(file, samples, SAMPLE_RATE)
            Log.d(TAG, "Dumped ${samples.size} samples to ${file.absolutePath}")
        } catch (e: Throwable) {
            Log.w(TAG, "Failed to dump debug WAV", e)
        }
    }

    private fun writeWav16(file: File, samples: FloatArray, sampleRate: Int) {
        val dataBytes = samples.size * 2
        val buf = ByteBuffer.allocate(44 + dataBytes).order(ByteOrder.LITTLE_ENDIAN)
        buf.put("RIFF".toByteArray(Charsets.US_ASCII))
        buf.putInt(36 + dataBytes)
        buf.put("WAVE".toByteArray(Charsets.US_ASCII))
        buf.put("fmt ".toByteArray(Charsets.US_ASCII))
        buf.putInt(16)
        buf.putShort(1) // PCM
        buf.putShort(1) // mono
        buf.putInt(sampleRate)
        buf.putInt(sampleRate * 2)
        buf.putShort(2)
        buf.putShort(16)
        buf.put("data".toByteArray(Charsets.US_ASCII))
        buf.putInt(dataBytes)
        for (s in samples) {
            buf.putShort((s.coerceIn(-1f, 1f) * 32767f).toInt().toShort())
        }
        FileOutputStream(file).use { it.write(buf.array()) }
    }

    private fun padSilence(samples: FloatArray): FloatArray {
        val out = FloatArray(PAD_SILENCE_SAMPLES + samples.size + PAD_SILENCE_SAMPLES)
        System.arraycopy(samples, 0, out, PAD_SILENCE_SAMPLES, samples.size)
        return out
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
