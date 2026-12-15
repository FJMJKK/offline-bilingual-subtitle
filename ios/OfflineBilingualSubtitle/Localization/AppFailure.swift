import Foundation

/// 錯誤只記網域與代碼，顯示時才依目前的 App 語言轉成文字（切換語言後訊息也跟著變）
struct AppFailure: Equatable, Hashable {
    let domain: String
    let code: Int
    /// 不在對照表內的錯誤（多半是 iOS 系統錯誤，已依手機語言在地化）
    let fallback: String

    init(_ error: Error) {
        let ns = error as NSError
        domain = ns.domain
        code = ns.code
        fallback = ns.localizedDescription
    }

    func message(_ s: Strings) -> String {
        switch (domain, code) {
        case ("LlamaBridge", -1): return s.errInvalidModelPath
        case ("LlamaBridge", -2): return s.errGgufLoad
        case ("LlamaBridge", -3): return s.errLlamaContext
        case ("SherpaBridge", -1): return s.errVadInit
        case ("SherpaBridge", -2): return s.errMoonshineInit
        case ("SherpaBridge", -3): return s.errSenseVoiceInit
        case ("SherpaAsrEngine", -1): return s.errMissingVad
        case ("SherpaAsrEngine", -2): return s.errMissingMoonshine
        case ("SherpaAsrEngine", -3): return s.errMissingSenseVoice
        case ("AudioCaptureManager", -1): return s.errMicFormat
        case ("AudioCaptureManager", _): return s.errAudioConverter
        case ("LlamaTranslator", -1): return s.errTranslatorNotLoaded
        case ("LlamaTranslator", let code): return s.errInference(code)
        default: return fallback
        }
    }
}
