package com.bilingual.subtitle.asr

import android.content.Context
import android.util.Log
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File
import java.io.FileOutputStream

/**
 * Moonshine-Medium-EN 實體路徑集合（英 → 繁中 專業版）
 */
data class MoonshineModelPaths(
    val preprocessorPath: String,
    val encoderPath: String,
    val uncachedDecoderPath: String,
    val cachedDecoderPath: String,
    val tokensPath: String
)

/**
 * SenseVoice-Small 實體路徑集合（英→繁中 極速版 / 中→英 / 中英自動雙向）
 */
data class SenseVoiceModelPaths(
    val modelPath: String,
    val tokensPath: String
)

/**
 * 解壓後的 ASR 模型實體檔案路徑集合（位於 `context.filesDir/asr/`）
 */
data class AsrModelPaths(
    val sileroVadPath: String,
    val moonshine: MoonshineModelPaths? = null,
    val senseVoice: SenseVoiceModelPaths? = null
) {
    val hasMoonshine: Boolean get() = moonshine != null
    val hasSenseVoice: Boolean get() = senseVoice != null
}

/**
 * 首次啟動時將 `assets/asr/` 下的 Silero VAD、Moonshine-Medium-EN 及（選用）SenseVoice-Small 模型
 * 解壓複製至 `context.filesDir/asr/`，讓 Sherpa-ONNX C++ 底層直接以實體路徑載入。
 *
 * 也支援不重包 APK 直接透過 adb 放入 `context.filesDir/asr/sensevoice/`。
 */
object AssetExtractor {

    private const val TAG = "AssetExtractor"
    private const val ASSET_ASR_ROOT = "asr"
    private const val COPY_BUFFER_SIZE = 64 * 1024

    private const val VAD_REL = "silero_vad.onnx"

    private val MOONSHINE_FILES = listOf(
        "moonshine/preprocess.onnx",
        "moonshine/encode.int8.onnx",
        "moonshine/uncached_decode.int8.onnx",
        "moonshine/cached_decode.int8.onnx",
        "moonshine/tokens.txt"
    )

    private val SENSEVOICE_FILES = listOf(
        "sensevoice/model.int8.onnx",
        "sensevoice/tokens.txt"
    )

    suspend fun ensureAsrModelsExtracted(
        context: Context,
        onProgress: (currentFile: String, completed: Int, total: Int) -> Unit = { _, _, _ -> }
    ): Result<AsrModelPaths> = withContext(Dispatchers.IO) {
        runCatching {
            val targetRoot = File(context.filesDir, ASSET_ASR_ROOT).apply { mkdirs() }

            val hasMoonshineInAssets = MOONSHINE_FILES.all { assetExists(context, "$ASSET_ASR_ROOT/$it") }
            val hasSenseVoiceInAssets = SENSEVOICE_FILES.all { assetExists(context, "$ASSET_ASR_ROOT/$it") }

            val filesToExtract = buildList {
                add(VAD_REL)
                if (hasMoonshineInAssets) addAll(MOONSHINE_FILES)
                if (hasSenseVoiceInAssets) addAll(SENSEVOICE_FILES)
            }

            val total = filesToExtract.size
            filesToExtract.forEachIndexed { index, relativePath ->
                val targetFile = File(targetRoot, relativePath)
                val assetPath = "$ASSET_ASR_ROOT/$relativePath"
                onProgress(relativePath, index, total)

                if (!isFileUpToDate(context, assetPath, targetFile)) {
                    copyAssetToFile(context, assetPath, targetFile)
                }
            }
            onProgress("完成", total, total)

            val vadFile = File(targetRoot, VAD_REL)
            check(vadFile.exists() && vadFile.length() > 0L) {
                "找不到必要的 Silero VAD 模型：assets/asr/$VAD_REL"
            }

            val moonshinePaths = if (MOONSHINE_FILES.all { File(targetRoot, it).let { f -> f.exists() && f.length() > 0L } }) {
                MoonshineModelPaths(
                    preprocessorPath = File(targetRoot, "moonshine/preprocess.onnx").absolutePath,
                    encoderPath = File(targetRoot, "moonshine/encode.int8.onnx").absolutePath,
                    uncachedDecoderPath = File(targetRoot, "moonshine/uncached_decode.int8.onnx").absolutePath,
                    cachedDecoderPath = File(targetRoot, "moonshine/cached_decode.int8.onnx").absolutePath,
                    tokensPath = File(targetRoot, "moonshine/tokens.txt").absolutePath
                )
            } else {
                null
            }

            val senseVoicePaths = if (SENSEVOICE_FILES.all { File(targetRoot, it).let { f -> f.exists() && f.length() > 0L } }) {
                SenseVoiceModelPaths(
                    modelPath = File(targetRoot, "sensevoice/model.int8.onnx").absolutePath,
                    tokensPath = File(targetRoot, "sensevoice/tokens.txt").absolutePath
                )
            } else {
                null
            }

            check(moonshinePaths != null || senseVoicePaths != null) {
                "找不到任何 ASR 模型，請確認 assets/asr/moonshine/ 或 assets/asr/sensevoice/ 已放入模型檔案"
            }

            AsrModelPaths(
                sileroVadPath = vadFile.absolutePath,
                moonshine = moonshinePaths,
                senseVoice = senseVoicePaths
            )
        }
    }

    private fun assetExists(context: Context, assetPath: String): Boolean {
        return try {
            context.assets.open(assetPath).use { true }
        } catch (_: Exception) {
            false
        }
    }

    private fun isFileUpToDate(context: Context, assetPath: String, targetFile: File): Boolean {
        if (!targetFile.exists() || !targetFile.isFile || targetFile.length() == 0L) {
            return false
        }
        return try {
            context.assets.openFd(assetPath).use { afd ->
                targetFile.length() == afd.length
            }
        } catch (_: Exception) {
            targetFile.length() > 0L
        }
    }

    private fun copyAssetToFile(context: Context, assetPath: String, targetFile: File) {
        targetFile.parentFile?.mkdirs()
        val tempFile = File(targetFile.parentFile, "${targetFile.name}.tmp")
        Log.i(TAG, "Extracting asset $assetPath -> ${targetFile.absolutePath}")

        context.assets.open(assetPath).use { input ->
            FileOutputStream(tempFile).use { output ->
                val buffer = ByteArray(COPY_BUFFER_SIZE)
                while (true) {
                    val read = input.read(buffer)
                    if (read <= 0) break
                    output.write(buffer, 0, read)
                }
                output.flush()
            }
        }

        if (targetFile.exists()) {
            targetFile.delete()
        }
        check(tempFile.renameTo(targetFile)) {
            "無法寫入解壓模型檔：${targetFile.absolutePath}"
        }
    }
}
