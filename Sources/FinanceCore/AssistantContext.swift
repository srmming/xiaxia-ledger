import Foundation

// 每次给模型（OpenRouter 的聊天模型和决策模型、Claude Code / Codex / Hermes、连着的别的 AI）都带上的两样：
// 现在是哪天几点；回答怎么写（不要 Markdown）。Mac 和 iPhone 共用，统一在这里生成。

public enum AssistantContext {
    /// 今天的日期、星期、时区和现在几点，按这台设备的时区。例：「2026 年 11 月 28 日 星期六，Europe/Madrid，18:05」。
    public static func now(_ date: Date = Date(), timeZone: TimeZone = .current) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let c = cal.dateComponents([.year, .month, .day, .weekday, .hour, .minute], from: date)
        let week = ["日", "一", "二", "三", "四", "五", "六"][max(0, min(6, (c.weekday ?? 1) - 1))]
        return String(format: "%d 年 %d 月 %d 日 星期%@，%@，%02d:%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0, week, timeZone.identifier, c.hour ?? 0, c.minute ?? 0)
    }

    /// 写进给模型的话里的那一行。
    public static func nowLine(_ date: Date = Date(), timeZone: TimeZone = .current) -> String {
        "现在是 \(now(date, timeZone: timeZone))。用户问今天几号、星期几、现在几点，照这个答。"
    }

    /// 回答怎么写：气泡里显示的是纯文字。
    public static let plainRule = "不要用 Markdown：不要星号、井号、反引号、表格、分点符号；重点数字直接写出来。"
}

/// 模型回的话里的 Markdown：能显示成样式的显示成样式，显示不了的把记号去掉，别让星号原样露出来。
public enum ChatMarkdown {
    /// 行首的分点（- / * / + / 1.）换成「• 」「1. 」，标题的井号去掉。行内的加粗、斜体不动。
    static func tidyLines(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { raw -> String in
            let line = String(raw)
            let indent = line.prefix { $0 == " " || $0 == "\t" }
            var body = line.dropFirst(indent.count)
            // 标题：# 开头
            if body.hasPrefix("#") {
                let rest = body.drop { $0 == "#" }
                if rest.hasPrefix(" ") { return String(indent) + rest.trimmingCharacters(in: .whitespaces) }
            }
            for mark in ["- ", "* ", "+ "] where body.hasPrefix(mark) {
                body = body.dropFirst(mark.count)
                return String(indent) + "• " + body
            }
            return line
        }.joined(separator: "\n")
    }

    /// 去掉所有记号，只留文字（加粗、斜体、代码、标题、分点的记号都不留）。
    public static func plain(_ text: String) -> String {
        var s = tidyLines(text)
        for mark in ["**", "__", "~~", "`"] { s = s.replacingOccurrences(of: mark, with: "") }
        // 成对的单个 *（斜体）：星号里面两头都贴着字才算，免得把「3 * 4」里的乘号吃了。中文没有空格，所以不看星号外面
        s = s.replacingOccurrences(of: #"\*(\S(?:[^*\n]*\S)?)\*"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?<![\w_])_(\S(?:[^_\n]*\S)?)_(?![\w_])"#, with: "$1", options: .regularExpression)
        // 链接 [字](地址) 只留字
        s = s.replacingOccurrences(of: #"\[([^\]\n]+)\]\([^)\n]*\)"#, with: "$1", options: .regularExpression)
        return s
    }

    /// 给气泡用：加粗、斜体显示成样式，分点显示成「•」。解析不了就退回去掉记号的纯文字。
    public static func attributed(_ text: String) -> AttributedString {
        let tidy = tidyLines(text)
        guard tidy.contains("*") || tidy.contains("_") || tidy.contains("`") || tidy.contains("~~") || tidy.contains("](") else { return AttributedString(tidy) }
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .throwError)
        if let a = try? AttributedString(markdown: tidy, options: options), !String(a.characters).contains("**") { return a }
        return AttributedString(plain(text))
    }
}
