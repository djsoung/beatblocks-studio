import Foundation

enum AppLanguage: String {
    case traditionalChinese = "zh-Hant-TW"
    case english = "en"

    var locale: Locale { Locale(identifier: rawValue) }

    static var current: AppLanguage {
        UserDefaults.standard.string(forKey: "beatblocks.language").flatMap(AppLanguage.init(rawValue:))
            ?? .traditionalChinese
    }
}

enum AppText {
    private static let english = Bundle.main.url(forResource: "en", withExtension: "lproj").flatMap(Bundle.init(url:))

    static func label(_ key: String) -> String {
        guard AppLanguage.current == .english else { return key }
        return english?.localizedString(forKey: key, value: key, table: nil) ?? key
    }

    static func format(_ key: String, _ arguments: CVarArg...) -> String {
        String(format: label(key), locale: AppLanguage.current.locale, arguments: arguments)
    }

    /// Status messages are built in Chinese by the model. English uses a whole-sentence translation when
    /// one exists, otherwise a registered format. Only the operation name inside undo/redo is translated;
    /// user content such as file names is kept exactly as typed.
    static func status(_ message: String) -> String {
        guard AppLanguage.current == .english, !message.isEmpty else { return message }
        let whole = label(message)
        guard whole == message else { return whole }
        let range = NSRange(message.startIndex..., in: message)
        for format in statusFormats {
            guard let match = format.pattern.firstMatch(in: message, range: range) else { continue }
            var arguments: [CVarArg] = []
            for (index, isNumber) in format.numbers.enumerated() {
                guard let found = Range(match.range(at: index + 1), in: message) else { break }
                let text = String(message[found])
                if isNumber {
                    guard let number = Int(text) else { break }
                    arguments.append(number)
                } else {
                    arguments.append(format.translatesText ? label(text) : text)
                }
            }
            guard arguments.count == format.numbers.count else { continue }
            return String(format: label(format.key), locale: AppLanguage.current.locale, arguments: arguments)
        }
        return message
    }

    private struct StatusFormat {
        let key: String
        let translatesText: Bool
        let numbers: [Bool]
        let pattern: NSRegularExpression
    }

    private static let statusFormats: [StatusFormat] = [
        ("已指派取樣墊 %lld・%@", false),
        ("已填入 %lld 個取樣墊，每片 %lld 拍", false),
        ("選取範圍裡沒有完整的 %lld 拍。", false),
        ("已將 %lld 個取樣片段加入多軌", false),
        ("音軌「%@」缺少原始音檔。", false),
        ("「%@」的收尾效果需要分離音軌。請按「分離四聲部」重新準備，或將收尾效果聲部設回全曲。", false),
        ("「%@」的部分分離音軌尚未就緒。請按「分離四聲部」重新準備，或還原原始音軌。", false),
        ("已復原「%@」", true),
        ("已重做「%@」", true),
    ].compactMap { key, translatesText in
        var pattern = "\\A"
        var numbers: [Bool] = []
        var rest = Substring(key)
        while let token = rest.range(of: "%lld") ?? rest.range(of: "%@") {
            // Take whichever placeholder comes first.
            let next = [rest.range(of: "%lld"), rest.range(of: "%@")].compactMap { $0 }
                .min { $0.lowerBound < $1.lowerBound } ?? token
            pattern += NSRegularExpression.escapedPattern(for: String(rest[..<next.lowerBound]))
            let isNumber = rest[next] == "%lld"
            pattern += isNumber ? "(\\d+)" : "([\\s\\S]+)"
            numbers.append(isNumber)
            rest = rest[next.upperBound...]
        }
        pattern += NSRegularExpression.escapedPattern(for: String(rest)) + "\\z"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        return StatusFormat(key: key, translatesText: translatesText, numbers: numbers, pattern: regex)
    }
}
