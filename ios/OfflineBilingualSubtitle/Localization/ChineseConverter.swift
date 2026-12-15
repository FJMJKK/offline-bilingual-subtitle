import Foundation

/// 簡繁轉換（OpenCC 詞庫，最長詞優先）。只轉中文字，英文與標點原樣保留。
/// - 簡 → 繁（台灣標準，同 OpenCC `s2tw`）：避免逐字轉換的錯字，例如「头发」→「頭髮」而不是「頭發」
/// - 繁 → 簡（同 OpenCC `t2s`）
/// 詞庫在第一次用到時載入（約 1MB 文字），之後可多執行緒同時使用。
final class ChineseConverter {
    static let shared = ChineseConverter()

    /// 一本詞典：鍵 → 第一個候選值
    private struct Lexicon {
        let map: [String: String]
        let maxKeyLength: Int
    }

    /// 轉換鏈的一步：依序查各詞典，第一本查得到前綴的就用它最長的那個詞（同 OpenCC DictGroup）
    private typealias Step = [Lexicon]

    private let lock = NSLock()
    private var chains: [ChineseScript: [Step]] = [:]
    private let bundle: Bundle

    init(bundle: Bundle = .main) {
        self.bundle = bundle
    }

    /// 在背景先載入詞庫（避免在主執行緒卡住畫面），載好後呼叫 completion（在背景執行緒）
    func preload(_ script: ChineseScript, completion: (() -> Void)? = nil) {
        DispatchQueue.global(qos: .userInitiated).async {
            _ = self.chain(for: script)
            completion?()
        }
    }

    func convert(_ text: String, to script: ChineseScript) -> String {
        guard Self.containsHan(text) else { return text }
        var scalars = Array(text.unicodeScalars)
        for step in chain(for: script) {
            scalars = Self.apply(step, to: scalars)
        }
        var out = String.UnicodeScalarView()
        out.append(contentsOf: scalars)
        return String(out)
    }

    // MARK: - 轉換

    private static func apply(_ step: Step, to input: [Unicode.Scalar]) -> [Unicode.Scalar] {
        var output: [Unicode.Scalar] = []
        output.reserveCapacity(input.count)
        var i = 0
        while i < input.count {
            if let (value, length) = matchPrefix(step, in: input, at: i) {
                output.append(contentsOf: value.unicodeScalars)
                i += length
            } else {
                output.append(input[i])
                i += 1
            }
        }
        return output
    }

    private static func matchPrefix(_ step: Step, in input: [Unicode.Scalar], at start: Int) -> (String, Int)? {
        guard isHan(input[start]) else { return nil }
        for dict in step {
            var length = min(dict.maxKeyLength, input.count - start)
            while length > 0 {
                var key = String.UnicodeScalarView()
                key.append(contentsOf: input[start..<(start + length)])
                if let value = dict.map[String(key)] {
                    return (value, length)
                }
                length -= 1
            }
        }
        return nil
    }

    /// 中日韓統一表意文字（含擴充區與相容區）
    private static func isHan(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x323AF:
            return true
        default:
            return false
        }
    }

    private static func containsHan(_ text: String) -> Bool {
        text.unicodeScalars.contains(where: isHan)
    }

    // MARK: - 詞庫

    private func chain(for script: ChineseScript) -> [Step] {
        lock.lock()
        defer { lock.unlock() }
        if let cached = chains[script] { return cached }
        let normalize = [load("CJK_Compatibility_Ideographs")]
        let built: [Step]
        switch script {
        case .hant:
            built = [
                normalize,
                [load("STPhrases"), load("STCharacters")],
                [load("TWVariantsPhrases"), load("TWVariants")]
            ]
        case .hans:
            built = [
                normalize,
                [load("TSPhrases"), load("TSCharacters")]
            ]
        }
        chains[script] = built
        return built
    }

    private func load(_ name: String) -> Lexicon {
        guard let url = bundle.url(forResource: name, withExtension: "txt"),
              let content = try? String(contentsOf: url, encoding: .utf8) else {
            assertionFailure("OpenCC 詞庫遺失：\(name).txt")
            return Lexicon(map: [:], maxKeyLength: 0)
        }
        var map: [String: String] = [:]
        var maxKeyLength = 0
        content.enumerateLines { line, _ in
            guard !line.isEmpty, !line.hasPrefix("#"),
                  let tab = line.firstIndex(of: "\t") else { return }
            let key = String(line[..<tab])
            let values = line[line.index(after: tab)...]
            guard !key.isEmpty,
                  let first = values.split(separator: " ", omittingEmptySubsequences: true).first else { return }
            if map[key] == nil {
                map[key] = String(first)
                maxKeyLength = max(maxKeyLength, key.unicodeScalars.count)
            }
        }
        return Lexicon(map: map, maxKeyLength: maxKeyLength)
    }
}
