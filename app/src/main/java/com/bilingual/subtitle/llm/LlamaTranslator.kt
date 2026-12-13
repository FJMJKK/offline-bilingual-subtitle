package com.bilingual.subtitle.llm

import android.content.Context
import android.util.Log
import com.bilingual.subtitle.model.ContextPair
import com.bilingual.subtitle.model.TranslationDirection
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.channels.awaitClose
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.callbackFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.Closeable
import java.io.File
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicLong

/**
 * 本地 LLM 翻譯參數設定（預設針對 HUAWEI Pura 70 Ultra / Kirin 9010 與 Qwen3-1.7B 最佳化）
 */
data class LlamaConfig(
    /** Context window 大小；單句口譯 + 前 1~2 句上下文約 180~350 tokens，1024 兼顧速度與記憶體 */
    val contextSize: Int = 1024,
    /** 推論執行緒數：鎖定 4 執行緒跑在 Kirin 9010 大核心，避免大小核調度抖動 */
    val threads: Int = 4,
    /** 單句口譯翻譯最大輸出 Token 數（單句通常 15~50 tokens），避免異常長輸出拖慢佇列 */
    val maxTokens: Int = 128,
    /** 0.0f 使用 Greedy 解碼，速度最快且口譯結果最穩定 */
    val temperature: Float = 0.0f,
    val topP: Float = 0.8f,
    val topK: Int = 20,
    val repeatPenalty: Float = 1.08f
)

/**
 * 串流翻譯回調事件
 */
data class TranslationStreamUpdate(
    val delta: String,
    val accumulated: String
)

/**
 * 第二階段：本地上下文感知繁體中文翻譯引擎（llama.cpp JNI 橋接）
 *
 * 設計重點：
 * 1. 建立獨立單執行緒調度器（LLMThread），確保所有模型載入與推論嚴格循序執行，
 *    不與第一階段 ASR（Dispatchers.IO）爭搶 CPU 核心。
 * 2. 內建 ChatML 上下文 Prompt 組裝（注入前 1~2 句雙語對照 + `/no_think` 關閉思考延遲）。
 * 3. C++ 層以完整 UTF-8 ByteArray 回調，並於 Kotlin 端過濾 Qwen3 可能輸出的空 `<think></think>` 標籤。
 */
class LlamaTranslator : Closeable {

    companion object {
        private const val TAG = "LlamaTranslator"

        /** 預設模型檔名（保留替換為 Qwen2.5-3B-Q4_K_M.gguf 的彈性） */
        const val DEFAULT_MODEL_DIR = "llm"
        const val DEFAULT_MODEL_FILENAME = "Qwen3-1.7B-Instruct-Q4_K_M.gguf"

        /** 最多注入前幾句已翻譯雙語對照作為上下文語境 */
        const val MAX_CONTEXT_PAIRS = 2

        private const val STATUS_OK = 0
        private const val STATUS_CANCELLED = 1

        private const val SYSTEM_PROMPT_EN_TO_ZH =
            "你是專業即時口譯員。請將英文口語直接翻譯成自然流暢的台灣繁體中文。" +
                "只輸出翻譯結果，絕對不要加任何解釋、引號或標點以外的符號。/no_think"

        private const val SYSTEM_PROMPT_ZH_TO_EN =
            "你是專業即時口譯員。請將中文口語直接翻譯成自然道地的英文。" +
                "只輸出英文翻譯結果，絕對不要加任何解釋、引號或標點以外的符號。/no_think"

        init {
            System.loadLibrary("llama_jni")
        }

        /**
         * 取得預設 GGUF 模型於 App 內部儲存空間的實體路徑：`context.filesDir/llm/<filename>`
         */
        fun getDefaultModelFile(
            context: Context,
            fileName: String = DEFAULT_MODEL_FILENAME
        ): File = File(File(context.filesDir, DEFAULT_MODEL_DIR), fileName)

        /**
         * 依翻譯方向組裝含前文語境的 ChatML Prompt（支援前 1~2 句雙語對照與雙向對話上下文）。
         *
         * 關鍵優化（Qwen3 零思考延遲）：
         * 僅在 system 放 `/no_think` 時 Qwen3 仍常進入 `<think>` 消耗上百個隱藏 token 導致卡頓；
         * 依照 Qwen3 官方非思考模板，在 user 結尾附 `/no_think` 並於 `<|im_start|>assistant\n` 後
         * 直接預填 `<think>\n\n</think>\n\n`，強制第 1 個生成 token 就是繁中/英文譯文！
         */
        fun buildTranslationPrompt(
            sourceText: String,
            direction: TranslationDirection = TranslationDirection.EN_TO_ZH,
            recentHistory: List<ContextPair> = emptyList(),
            prefillEmptyThink: Boolean = true
        ): String {
            val cleanedCurrent = sourceText.trim()
            val validHistory = recentHistory
                .filter { it.sourceText.isNotBlank() && it.translatedText.isNotBlank() }
                .takeLast(MAX_CONTEXT_PAIRS)

            val systemPrompt = when (direction) {
                TranslationDirection.EN_TO_ZH -> SYSTEM_PROMPT_EN_TO_ZH
                TranslationDirection.ZH_TO_EN -> SYSTEM_PROMPT_ZH_TO_EN
            }

            val userContent = buildString {
                if (validHistory.isNotEmpty()) {
                    append("前文參考：\n")
                    validHistory.forEachIndexed { index, pair ->
                        if (index > 0) append("\n")
                        when (pair.direction) {
                            TranslationDirection.EN_TO_ZH -> {
                                append("英文：").append(pair.sourceText.trim()).append("\n")
                                append("中文：").append(pair.translatedText.trim())
                            }
                            TranslationDirection.ZH_TO_EN -> {
                                append("中文：").append(pair.sourceText.trim()).append("\n")
                                append("英文：").append(pair.translatedText.trim())
                            }
                        }
                    }
                    append("\n\n")
                }

                when (direction) {
                    TranslationDirection.EN_TO_ZH -> append("請翻譯這句英文：\n")
                    TranslationDirection.ZH_TO_EN -> append("請翻譯這句中文：\n")
                }
                append(cleanedCurrent)
                if (prefillEmptyThink) {
                    append(" /no_think")
                }
            }

            return buildString {
                append("<|im_start|>system\n")
                append(systemPrompt)
                append("<|im_end|>\n")
                append("<|im_start|>user\n")
                append(userContent)
                append("<|im_end|>\n")
                append("<|im_start|>assistant\n")
                if (prefillEmptyThink) {
                    append("<think>\n\n</think>\n\n")
                }
            }
        }
    }

    /**
     * 供 C++ JNI 反射呼叫的 Token 回調介面（請保留於 ProGuard 規則中）
     */
    fun interface NativeTokenCallback {
        fun onTokenBytes(utf8Bytes: ByteArray)
    }

    private val llmExecutor = Executors.newSingleThreadExecutor { runnable ->
        Thread(runnable, "LLMThread").apply {
            isDaemon = false
        }
    }

    /** 獨立單執行緒 LLM 佇列調度器（等效於 newSingleThreadContext("LLMThread") 且可安全釋放） */
    val llmDispatcher: CoroutineDispatcher = llmExecutor.asCoroutineDispatcher()

    private val nativeHandle = AtomicLong(0L)

    @Volatile
    private var activeConfig: LlamaConfig = LlamaConfig()

    @Volatile
    private var isQwen3Model: Boolean = true

    val isModelLoaded: Boolean
        get() = nativeHandle.get() != 0L

    /**
     * 於 LLMThread 載入本地 GGUF 模型
     */
    suspend fun loadModel(
        modelFile: File,
        config: LlamaConfig = LlamaConfig()
    ): Result<Unit> = withContext(llmDispatcher) {
        runCatching {
            require(modelFile.exists() && modelFile.isFile) {
                "找不到 LLM 模型檔案：${modelFile.absolutePath}"
            }

            // 若先前已載入其他模型（例如從 Qwen3-1.7B 切換至 Qwen2.5-3B），先釋放舊資源
            val existing = nativeHandle.getAndSet(0L)
            if (existing != 0L) {
                nativeReleaseModel(existing)
            }

            Log.i(TAG, "Loading GGUF model from ${modelFile.absolutePath}")
            val ptr = nativeLoadModel(
                modelPath = modelFile.absolutePath,
                nCtx = config.contextSize,
                nThreads = config.threads
            )
            check(ptr != 0L) {
                "llama.cpp 載入模型失敗：${modelFile.name}"
            }

            activeConfig = config
            isQwen3Model = modelFile.name.contains("qwen3", ignoreCase = true)
            nativeHandle.set(ptr)
            Log.i(TAG, "GGUF model loaded successfully (threads=${config.threads}, ctx=${config.contextSize}, qwen3=$isQwen3Model)")
            Unit
        }
    }

    /**
     * 串流翻譯單句已定稿語音（於 LLMThread 循序排隊執行，逐字透過 onToken 回調浮現）
     *
     * @param sourceText 已定稿的原文句子（英文或中文）
     * @param direction 翻譯方向（EN → 繁中 或 中 → EN）
     * @param recentHistory 前 1~2 句已翻譯完成的雙語對照
     * @param onToken 每產出完整 UTF-8 字元片段時即時觸發
     * @return 完整清理後的翻譯結果
     */
    suspend fun translateStreaming(
        sourceText: String,
        direction: TranslationDirection = TranslationDirection.EN_TO_ZH,
        recentHistory: List<ContextPair> = emptyList(),
        onToken: (delta: String, accumulated: String) -> Unit
    ): Result<String> = withContext(llmDispatcher) {
        val handle = nativeHandle.get()
        if (handle == 0L) {
            return@withContext Result.failure(IllegalStateException("LLM 模型尚未載入"))
        }

        val cleanedInput = sourceText.trim()
        if (cleanedInput.isEmpty()) {
            return@withContext Result.success("")
        }

        val prompt = buildTranslationPrompt(
            sourceText = cleanedInput,
            direction = direction,
            recentHistory = recentHistory,
            prefillEmptyThink = isQwen3Model
        )
        val cfg = activeConfig
        val accumulated = StringBuilder()
        val startTimeMs = System.currentTimeMillis()
        var firstTokenMs = -1L

        val filter = ThinkBlockStreamFilter { cleanDelta ->
            if (cleanDelta.isNotEmpty()) {
                if (firstTokenMs < 0L) {
                    firstTokenMs = System.currentTimeMillis() - startTimeMs
                }
                accumulated.append(cleanDelta)
                onToken(cleanDelta, accumulated.toString())
            }
        }

        val callback = NativeTokenCallback { utf8Bytes ->
            val piece = String(utf8Bytes, Charsets.UTF_8)
            filter.push(piece)
        }

        val status = nativeGenerateStream(
            handlePtr = handle,
            prompt = prompt,
            maxTokens = cfg.maxTokens,
            temperature = cfg.temperature,
            topP = cfg.topP,
            topK = cfg.topK,
            repeatPenalty = cfg.repeatPenalty,
            callback = callback
        )

        filter.flush()
        val totalMs = System.currentTimeMillis() - startTimeMs
        Log.i(TAG, "Translation done status=$status ttft=${firstTokenMs}ms total=${totalMs}ms chars=${accumulated.length}")

        when (status) {
            STATUS_OK -> Result.success(accumulated.toString().trim())
            STATUS_CANCELLED -> Result.failure(CancellationException("翻譯已中斷"))
            else -> Result.failure(RuntimeException("llama.cpp 翻譯推論失敗 (errorCode=$status)"))
        }
    }

    /**
     * 以 Kotlin Flow 形式串流取得翻譯進度，方便 ViewModel / Compose 直接 collect
     */
    fun translateAsFlow(
        sourceText: String,
        direction: TranslationDirection = TranslationDirection.EN_TO_ZH,
        recentHistory: List<ContextPair> = emptyList()
    ): Flow<TranslationStreamUpdate> = callbackFlow {
        val job = launch(llmDispatcher) {
            val result = translateStreaming(
                sourceText = sourceText,
                direction = direction,
                recentHistory = recentHistory
            ) { delta, accumulated ->
                trySend(TranslationStreamUpdate(delta = delta, accumulated = accumulated))
            }
            result.fold(
                onSuccess = { close() },
                onFailure = { error -> close(error) }
            )
        }

        awaitClose {
            if (job.isActive) {
                cancelCurrentTranslation()
                job.cancel()
            }
        }
    }

    /**
     * 非阻塞中斷目前正在進行的翻譯推論（可從任意執行緒安全呼叫）
     */
    fun cancelCurrentTranslation() {
        val handle = nativeHandle.get()
        if (handle != 0L) {
            nativeCancelGeneration(handle)
        }
    }

    /**
     * 卸載模型但保留執行緒池（適用於切換模型，例如升級至 Qwen2.5-3B-Q4_K_M）
     */
    suspend fun unloadModel() = withContext(llmDispatcher) {
        val handle = nativeHandle.getAndSet(0L)
        if (handle != 0L) {
            nativeReleaseModel(handle)
        }
    }

    /**
     * 釋放原生模型記憶體與單執行緒調度器（App 銷毀時呼叫）
     */
    override fun close() {
        cancelCurrentTranslation()
        val handle = nativeHandle.getAndSet(0L)
        if (handle != 0L) {
            // 排入單執行緒尾端確保推論完全退出後再釋放，避免懸垂指標
            llmExecutor.execute {
                nativeReleaseModel(handle)
            }
        }
        llmExecutor.shutdown()
    }

    // =========================================================================
    // JNI Native Methods (實作於 app/src/main/cpp/llama_jni.cpp)
    // =========================================================================

    private external fun nativeLoadModel(
        modelPath: String,
        nCtx: Int,
        nThreads: Int
    ): Long

    private external fun nativeGenerateStream(
        handlePtr: Long,
        prompt: String,
        maxTokens: Int,
        temperature: Float,
        topP: Float,
        topK: Int,
        repeatPenalty: Float,
        callback: NativeTokenCallback
    ): Int

    private external fun nativeCancelGeneration(handlePtr: Long)

    private external fun nativeReleaseModel(handlePtr: Long)
}

/**
 * 零延遲串流過濾器：
 * Qwen3 即使加上 `/no_think`，部分量化模型開頭仍可能輸出空的 `<think>\n\n</think>\n\n`。
 * 本過濾器僅在偵測到開頭可能為 `<think>` 時短暫緩衝，其餘情況立即直通輸出，並自動修剪首字前的多餘換行。
 */
internal class ThinkBlockStreamFilter(
    private val onEmit: (String) -> Unit
) {
    private enum class State {
        CHECKING_PREFIX,
        INSIDE_THINK,
        PASSTHROUGH
    }

    private companion object {
        const val OPEN_TAG = "<think>"
        const val CLOSE_TAG = "</think>"
    }

    private var state = State.CHECKING_PREFIX
    private val pending = StringBuilder()

    fun push(chunk: String) {
        if (chunk.isEmpty()) return

        when (state) {
            State.PASSTHROUGH -> onEmit(chunk)
            State.CHECKING_PREFIX -> handleCheckingPrefix(chunk)
            State.INSIDE_THINK -> handleInsideThink(chunk)
        }
    }

    fun flush() {
        if (state == State.CHECKING_PREFIX && pending.isNotEmpty()) {
            val remaining = pending.toString().trimStart('\r', '\n', ' ')
            pending.clear()
            state = State.PASSTHROUGH
            if (remaining.isNotEmpty()) {
                onEmit(remaining)
            }
        }
    }

    private fun handleCheckingPrefix(chunk: String) {
        pending.append(chunk)
        val trimmed = pending.toString().trimStart('\r', '\n', ' ')
        if (trimmed.isEmpty()) {
            pending.clear()
            return
        }

        pending.clear()
        pending.append(trimmed)

        when {
            trimmed.startsWith(OPEN_TAG) -> {
                val afterOpen = trimmed.removePrefix(OPEN_TAG)
                pending.clear()
                state = State.INSIDE_THINK
                if (afterOpen.isNotEmpty()) {
                    handleInsideThink(afterOpen)
                }
            }
            OPEN_TAG.startsWith(trimmed) -> {
                // 尚未收齊 "<think>"（最多緩衝 6 個字元），等待下一個 token
            }
            else -> {
                // 非思考標籤，立即切換為零延遲直通模式
                val out = pending.toString()
                pending.clear()
                state = State.PASSTHROUGH
                onEmit(out)
            }
        }
    }

    private fun handleInsideThink(chunk: String) {
        pending.append(chunk)
        val closeIdx = pending.indexOf(CLOSE_TAG)
        if (closeIdx >= 0) {
            val afterClose = pending.substring(closeIdx + CLOSE_TAG.length)
                .trimStart('\r', '\n', ' ')
            pending.clear()
            state = State.PASSTHROUGH
            if (afterClose.isNotEmpty()) {
                onEmit(afterClose)
            }
        }
    }
}
