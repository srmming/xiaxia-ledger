import Foundation

/// 从一句话里认出「哪天」：今天、昨天、前天、上周五、周三、12 号。只认今天和以前的日子。
public enum QuickDate {
    private static let weekdays: [Character: Int] = ["日": 1, "天": 1, "一": 2, "二": 3, "三": 4, "四": 5, "五": 6, "六": 7]

    private static let monthNames = [
        ["january", "jan", "enero", "ene"], ["february", "feb", "febrero"],
        ["march", "mar", "marzo"], ["april", "apr", "abril", "abr"],
        ["may", "mayo"], ["june", "jun", "junio"], ["july", "jul", "julio"],
        ["august", "aug", "agosto", "ago"], ["september", "sep", "sept", "septiembre", "setiembre"],
        ["october", "oct", "octubre"], ["november", "nov", "noviembre"],
        ["december", "dec", "diciembre", "dic"],
    ]

    private enum DateOrder { case yearMonthDay, monthNameFirst, monthNameLast, slash }

    private static let fullPatterns: [(NSRegularExpression, DateOrder)] = {
        let months = monthNames.flatMap { $0 }.joined(separator: "|")
        return [
            (#"(?<![\d.,])(?:(\d{4})\s*年\s*)?(\d{1,2})\s*月\s*(\d{1,2})\s*(?:日|号)"#, .yearMonthDay),
            (#"(?<![\d./-])(\d{4})[-/](\d{1,2})[-/](\d{1,2})(?![\d/-])"#, .yearMonthDay),
            (#"(?<![\d./-])(\d{1,2})/(\d{1,2})(?:/(\d{4}|\d{2}))?(?![\d/-])"#, .slash),
            (#"\b("# + months + #")\.?\s+(\d{1,2})(?:st|nd|rd|th)?\b(?:,?\s+(\d{4})\b)?"#, .monthNameFirst),
            (#"(?<![\d.,])(\d{1,2})(?:st|nd|rd|th)?\s+(?:(?:de|of)\s+)?("# + months
             + #")\b\.?(?:\s+(?:de\s+)?(\d{4})\b)?"#, .monthNameLast),
        ].compactMap { pattern, order in
            (try? NSRegularExpression(pattern: pattern, options: .caseInsensitive)).map { ($0, order) }
        }
    }()

    // 去掉完整日期，避免年份或月份进入金额解析。无效日期或互相矛盾的日期用负值交给聊天确认。
    private static func fullDate(_ text: String, today: Date, calendar: Calendar) -> (daysAgo: Int, rest: String)? {
        let now = calendar.dateComponents([.year, .month, .day], from: today)
        guard let currentYear = now.year, let currentMonth = now.month, let currentDay = now.day else { return nil }
        var ranges: [(range: Range<String.Index>, days: Int)] = []
        for (pattern, order) in fullPatterns {
            for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let range = Range(match.range, in: text),
                      !ranges.contains(where: { $0.range.overlaps(range) }) else { continue }
                func part(_ index: Int) -> String {
                    Range(match.range(at: index), in: text).map { String(text[$0]).lowercased() } ?? ""
                }
                func month(_ name: String) -> Int { monthNames.firstIndex { $0.contains(name) }.map { $0 + 1 } ?? 0 }
                let year: Int?, m: Int, d: Int
                switch order {
                case .yearMonthDay: (year, m, d) = (Int(part(1)), Int(part(2)) ?? 0, Int(part(3)) ?? 0)
                case .monthNameFirst: (year, m, d) = (Int(part(3)), month(part(1)), Int(part(2)) ?? 0)
                case .monthNameLast: (year, m, d) = (Int(part(3)), month(part(2)), Int(part(1)) ?? 0)
                case .slash:
                    let first = Int(part(1)) ?? 0, second = Int(part(2)) ?? 0
                    year = Int(part(3)).map { part(3).count == 2 ? 2000 + $0 : $0 }
                    let usOrder = second > 12 || (first <= 12 && calendar.locale?.region?.identifier == "US")
                    (m, d) = usOrder ? (first, second) : (second, first)
                }
                let y = year ?? ((m, d) > (currentMonth, currentDay) ? currentYear - 1 : currentYear)
                let components = DateComponents(year: y, month: m, day: d)
                var back = -1
                if y > 0, (1...12).contains(m), (1...31).contains(d),
                   let date = calendar.date(from: components),
                   calendar.component(.day, from: date) == d {
                    back = calendar.dateComponents([.day], from: date, to: calendar.startOfDay(for: today)).day ?? -1
                }
                ranges.append((range, back))
            }
        }
        guard let first = ranges.first else { return nil }
        var rest = text
        for item in ranges.sorted(by: { $0.range.lowerBound > $1.range.lowerBound }) {
            rest.replaceSubrange(item.range, with: " ")
        }
        return (ranges.allSatisfy { $0.days == first.days } ? first.days : -1, rest)
    }

    private static let relativeChinese = [("大前天", 3), ("前天", 2), ("昨天", 1), ("昨晚", 1),
                                          ("今天", 0), ("刚才", 0), ("刚刚", 0)]
    private static let relativeOther = [("last night", 1), ("yesterday", 1), ("anoche", 1), ("ayer", 1),
                                       ("today's", 0), ("today", 0), ("hoy", 0)]
    private static let weekdayWords = #"(?:上上|上)?(?:周|星期|礼拜)[一二三四五六日天]"#
    private static let monthDayWords = #"(?<![\d.,])\d{1,2}\s*(?:号|日(?!常))"#
    private static let negatedDate: String = {
        let numbered = fullPatterns.map { $0.0.pattern } + [weekdayWords, monthDayWords]
        let relative = relativeChinese.map(\.0) + relativeOther.map { #"\b"# + $0.0 + #"\b"# }
        let negation = #"(?:不是(?:记在)?|并非|不记(?:在)?|(?:别|不要|不用)记(?:在)?|非|\bnot(?: on)?|\bno(?: (?:fue|era|el))?)\s*"#
        return negation + "(?:" + (numbered + relative).joined(separator: "|") + ")"
    }()

    /// 返回（几天前，去掉日期后的话）。没提日期返回 nil。无效或未来日期返回负数。
    public static func extract(_ text: String, today: Date, calendar: Calendar = Calendar(identifier: .gregorian)) -> (daysAgo: Int, rest: String)? {
        let affirmed = text.replacingOccurrences(of: negatedDate, with: " ", options: [.regularExpression, .caseInsensitive])
        guard var date = extractOne(affirmed, today: today, calendar: calendar) else {
            return affirmed == text ? nil : (-1, affirmed)
        }
        while let extra = extractOne(date.rest, today: today, calendar: calendar) { date.rest = extra.rest }
        return date
    }

    private static func extractOne(_ text: String, today: Date, calendar: Calendar) -> (daysAgo: Int, rest: String)? {
        if let full = fullDate(text, today: today, calendar: calendar) { return full }
        for (word, n) in relativeChinese where text.contains(word) {
            return (n, text.replacingOccurrences(of: word, with: ""))
        }
        for (word, n) in relativeOther {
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
        // 12 号 / 12 日：这个月的那天；还没到就算上个月的。
        if let range = text.range(of: monthDayWords, options: .regularExpression),
           let day = Int(text[range].prefix(while: \.isNumber)) {
            let offset = day > calendar.component(.day, from: today) ? -1 : 0
            let month = calendar.date(byAdding: .month, value: offset, to: today) ?? today
            var components = calendar.dateComponents([.year, .month], from: month)
            components.day = day
            var back = -1
            if let date = calendar.date(from: components), calendar.component(.day, from: date) == day {
                back = calendar.dateComponents([.day], from: date, to: calendar.startOfDay(for: today)).day ?? -1
            }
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
