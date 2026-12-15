import Foundation

struct MoonshineModelPaths {
    let preprocessor: URL
    let encoder: URL
    let uncachedDecoder: URL
    let cachedDecoder: URL
    let tokens: URL
}

struct SenseVoiceModelPaths {
    let model: URL
    let tokens: URL
}

struct AsrModelBundle {
    let sileroVad: URL?
    let moonshine: MoonshineModelPaths?
    let senseVoice: SenseVoiceModelPaths?

    var hasVad: Bool { sileroVad != nil }
    var hasMoonshine: Bool { sileroVad != nil && moonshine != nil }
    var hasSenseVoice: Bool { sileroVad != nil && senseVoice != nil }
}

/// 管理 iPhone「檔案 (Files)」App 共享目錄 (`Documents/asr/` 與 `Documents/llm/`)。
/// 因 Info.plist 開啟 UIFileSharingEnabled，使用者可直接透過 USB 或「檔案」App 放入現有模型檔，無須重包 IPA。
final class ModelStorageManager {
    static let shared = ModelStorageManager()

    private let fm = FileManager.default

    var documentsDir: URL {
        fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }

    var asrDir: URL { documentsDir.appendingPathComponent("asr", isDirectory: true) }
    var moonshineDir: URL { asrDir.appendingPathComponent("moonshine", isDirectory: true) }
    var senseVoiceDir: URL { asrDir.appendingPathComponent("sensevoice", isDirectory: true) }
    var llmDir: URL { documentsDir.appendingPathComponent("llm", isDirectory: true) }

    /// 首次啟動自動建立資料夾與說明檔，讓 iOS「檔案」App 立刻顯示 `我的 iPhone/離線雙語字幕/` 結構
    func ensureDirectoryStructure() {
        let dirs = [asrDir, moonshineDir, senseVoiceDir, llmDir]
        for dir in dirs {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let readmeURL = documentsDir.appendingPathComponent("模型放置說明.txt")
        if !fm.fileExists(atPath: readmeURL.path) {
            let guide = """
            請將模型檔案放入對應資料夾（與 Android 版 100% 通用）：

            1. asr/silero_vad.onnx （必要）
            2. asr/moonshine/ （英→繁中 專業版）：
               - preprocess.onnx
               - encode.int8.onnx
               - uncached_decode.int8.onnx
               - cached_decode.int8.onnx
               - tokens.txt
            3. asr/sensevoice/ （英→繁中 極速 / 中→英 / 中英自動）：
               - model.int8.onnx
               - tokens.txt
            4. llm/ （本地翻譯模型 .gguf）：
               - 推薦 8GB 以上 iPhone（15 Pro 及更新）：Qwen3-1.7B-Q4_K_M.gguf 或 Qwen2.5-3B-Instruct-Q4_K_M.gguf
               - 推薦 8GB 以下 iPhone（15 / 14 系列及更早）：Qwen3-0.6B-Q4_K_M.gguf 或 Qwen3-1.7B-Q4_K_M.gguf
               - 超出 iOS 給本 App 記憶體上限的模型會在 App 內標示並停用，避免被系統強制關閉
            """
            try? guide.write(to: readmeURL, atomically: true, encoding: .utf8)
        }
    }

    func scanAsrModels() -> AsrModelBundle {
        ensureDirectoryStructure()

        // 支援放在 Documents/asr/silero_vad.onnx 或直接放 Documents/silero_vad.onnx
        let vadCandidates = [
            asrDir.appendingPathComponent("silero_vad.onnx"),
            documentsDir.appendingPathComponent("silero_vad.onnx")
        ]
        let vadURL = vadCandidates.first(where: nonEmptyFileExists)

        let msPre = moonshineDir.appendingPathComponent("preprocess.onnx")
        let msEnc = moonshineDir.appendingPathComponent("encode.int8.onnx")
        let msUnc = moonshineDir.appendingPathComponent("uncached_decode.int8.onnx")
        let msCac = moonshineDir.appendingPathComponent("cached_decode.int8.onnx")
        let msTok = moonshineDir.appendingPathComponent("tokens.txt")

        let moonshine: MoonshineModelPaths? =
            [msPre, msEnc, msUnc, msCac, msTok].allSatisfy(nonEmptyFileExists)
            ? MoonshineModelPaths(
                preprocessor: msPre,
                encoder: msEnc,
                uncachedDecoder: msUnc,
                cachedDecoder: msCac,
                tokens: msTok
            )
            : nil

        let svModel = senseVoiceDir.appendingPathComponent("model.int8.onnx")
        let svTok = senseVoiceDir.appendingPathComponent("tokens.txt")
        let senseVoice: SenseVoiceModelPaths? =
            [svModel, svTok].allSatisfy(nonEmptyFileExists)
            ? SenseVoiceModelPaths(model: svModel, tokens: svTok)
            : nil

        return AsrModelBundle(sileroVad: vadURL, moonshine: moonshine, senseVoice: senseVoice)
    }

    func scanLlmModels() -> [URL] {
        ensureDirectoryStructure()
        var found: [URL] = []

        for dir in [llmDir, documentsDir] {
            if let items = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.fileSizeKey],
                options: [.skipsHiddenFiles]
            ) {
                for url in items where url.pathExtension.lowercased() == "gguf" && nonEmptyFileExists(url) {
                    if !found.contains(where: { $0.lastPathComponent == url.lastPathComponent }) {
                        found.append(url)
                    }
                }
            }
        }
        return found.sorted { $0.lastPathComponent.lowercased() < $1.lastPathComponent.lowercased() }
    }

    /// 從 iOS 檔案選擇器匯入 .gguf 模型至 `Documents/llm/`
    func importLlmModel(from sourceURL: URL) throws -> URL {
        ensureDirectoryStructure()
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessed { sourceURL.stopAccessingSecurityScopedResource() }
        }

        let filename = sourceURL.lastPathComponent.lowercased().hasSuffix(".gguf")
            ? sourceURL.lastPathComponent
            : "\(sourceURL.lastPathComponent).gguf"
        let destURL = llmDir.appendingPathComponent(filename)
        if fm.fileExists(atPath: destURL.path) {
            try fm.removeItem(at: destURL)
        }
        try fm.copyItem(at: sourceURL, to: destURL)
        return destURL
    }

    /// 檔案大小（bytes）；不存在或無法讀取時回傳 0
    func fileSize(of url: URL) -> Int64 {
        guard let attrs = try? fm.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber else {
            return 0
        }
        return size.int64Value
    }

    private func nonEmptyFileExists(_ url: URL) -> Bool {
        fileSize(of: url) > 0
    }
}
