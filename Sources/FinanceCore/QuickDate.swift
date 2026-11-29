import Foundation

/// 从一句话里认出「哪天」：今天、昨天、前天、上周五、周三、12 号。只认今天和以前的日子。
public enum QuickDate {
    private static let weekdays: [Character: Int] = ["日": 1, "天": 1, "一": 2, "二": 3, "三": 4, "四": 5, "五": 6, "六": 7]

    /// 返回（几天前，去掉日期那几个字以后剩下的话）。话里没提哪天就是 nil。
    public static func extract(_ text: String, today: Date, calendar: Calendar = Calendar(identifier: .gregorian)) -> (daysAgo: Int, rest: String)? {
        for (word, n) in [("大前天", 3), ("前天", 2), ("昨天", 1), ("昨晚", 1), ("今天", 0), ("刚才", 0), ("刚刚", 0)] where text.contains(word) {
            return (n, text.replacingOccurrences(of: word, with: ""))
        }
        for (word, n) in [("last night", 1), ("yesterday", 1), ("anoche", 1), ("ayer", 1),
                          ("today's", 0), ("today", 0), ("hoy", 0)] {
            if let range = QuickPhrase.wordRange(word, in: text) {
                return (n, text.replacingCharacters(in: range, with: ""))
            }
        }
        // 周五 / 星期五：最近的那一个（这周还没到就算上一个）。上周五：上一个自然周里的那天（周一算一周的头）。
        if let m = text.firstMatch(of: #/(上上|上)?(周|星期|礼拜)([一二三四五六日天])/#), let target = weekdays[m.output.3.first ?? " "] {
            let now = calendar.component(.weekday, from: today)
            let sinceMonday = (now + 5) % 7, targetFromMonday = (target + 5) % 7
            var back: Int
            switch m.output.1 {
            case "上": back = sinceMonday + 7 - targetFromMonday
            case "上上": back = sinceMonday + 14 - targetFromMonday
            default: back = (now - target + 7) % 7
            }
            if back < 0 { back = 0 }
            return (back, text.replacingCharacters(in: m.range, with: ""))
        }
        // 12 号 / 12 日：这个月的那天；还没到就算上个月的
        if let range = text.range(of: #"(?<![\d.,])\d{1,2}\s*(?:号|日(?!常))"#, options: .regularExpression),
           let day = Int(text[range].prefix(while: \.isNumber)), (1...31).contains(day) {
            let nowDay = calendar.component(.day, from: today)
            var back = nowDay - day
            if back < 0, let prev = calendar.date(byAdding: .month, value: -1, to: today), let range = calendar.range(of: .day, in: .month, for: prev) {
                back = nowDay + range.count - day
            }
            guard back >= 0 else { return nil }
            return (back, text.replacingCharacters(in: range, with: ""))
        }
        return nil
    }

    /// 聊天日期：明确说的日期优先，凌晨 00:00 到 04:59 的晚饭或夜宵默认记在昨天。
    /// 推断时保留原文，供「晚饭」等条目名称继续识别。
    public static func entryDate(_ text: String, today: Date, calendar: Calendar = Calendar(identifier: .gregorian))
        -> (daysAgo: Int, rest: String, dayInferred: Bool) {
        if let explicit = extract(text, today: today, calendar: calendar) {
            return (explicit.daysAgo, explicit.rest, false)
        }
        let lateMeal = text.contains("晚饭") || text.contains("夜宵")
            || QuickPhrase.wordRange("dinner", in: text) != nil || QuickPhrase.wordRange("cena", in: text) != nil
        let inferred = calendar.component(.hour, from: today) < 5 && lateMeal
        return (inferred ? 1 : 0, text, inferred)
    }

    // 模型可以指出原句里的日期词，解析仍然只走 QuickDate。
    static func groundedDateWords(_ words: String?, in text: String, today: Date, calendar: Calendar) -> String? {
        guard let words = words?.trimmingCharacters(in: .whitespacesAndNewlines), !words.isEmpty,
              text.range(of: words, options: [.caseInsensitive, .diacriticInsensitive]) != nil,
              let date = extract(words, today: today, calendar: calendar),
              date.rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return words
    }

    /// 「今天」「昨天」「11 月 12 日」。
    public static func label(daysAgo: Int, today: Date, calendar: Calendar = Calendar(identifier: .gregorian),
                             language: AppLanguage = .zhHans) -> String {
        if daysAgo <= 0 { return L10n.string("今天", in: language) }
        if daysAgo == 1 { return L10n.string("昨天", in: language) }
        guard let d = calendar.date(byAdding: .day, value: -daysAgo, to: today) else {
            return L10n.string("\(daysAgo) 天前", in: language)
        }
        return L10n.string("\(calendar.component(.month, from: d)) 月 \(calendar.component(.day, from: d)) 日", in: language)
    }
}
