import Foundation

// 两个模型连成一条链（ming 2026-11-28：「决策模型发现需要提醒用户了就激活 DeepSeek，如果不需要就不激活」）：
// 1. 决策模型打分：这件事要不要提醒；
// 2. 分数到了临界点，才叫聊天模型把提醒写成一句话；没到就不叫。
// Mac 和 iPhone 共用。这里不存密钥，每次由外面递进来。

extension OpenRouterWire {
    /// 把模型回的一段话洗干净：去掉 <think>…</think>（思考过程）、```json 这种代码块的壳。
    public static func cleanReply(_ raw: String) -> String {
        var s = raw
        // 思考过程：成对的整段去掉；只有开头没有结尾的（被截断了）从开头去到最后
        while let a = s.range(of: "<think>", options: .caseInsensitive) {
            if let b = s.range(of: "</think>", options: .caseInsensitive, range: a.upperBound..<s.endIndex) { s.removeSubrange(a.lowerBound..<b.upperBound) }
            else { s.removeSubrange(a.lowerBound..<s.endIndex) }
        }
        if let b = s.range(of: "</think>", options: .caseInsensitive) { s.removeSubrange(s.startIndex..<b.upperBound) }
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        // 代码块：取第一块里面的
        if let open = s.range(of: "```") {
            let after = s[open.upperBound...]
            let bodyStart = after.firstIndex(of: "\n").map { after.index(after: $0) } ?? after.startIndex
            // 开头那一行如果只是语言名（json），跳过；不是就从 ``` 后面算
            let label = after[after.startIndex..<(after.firstIndex(of: "\n") ?? after.endIndex)].trimmingCharacters(in: .whitespaces)
            let start = label.isEmpty || label.allSatisfy({ $0.isLetter }) ? bodyStart : after.startIndex
            let rest = s[start...]
            let end = rest.range(of: "```")?.lowerBound ?? rest.endIndex
            let inner = rest[rest.startIndex..<end].trimmingCharacters(in: .whitespacesAndNewlines)
            if !inner.isEmpty { s = inner }
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 一段话里第一个完整的 { … } 块（前后有说明文字也行；括号要配得上，字符串里的括号不算）。没有返回 nil。
    public static func firstJSONObject(in text: String) -> String? {
        var start: String.Index?
        var depth = 0, inString = false, escaped = false
        for i in text.indices {
            let c = text[i]
            if inString {
                if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { inString = false }
                continue
            }
            if c == "\"" { if start != nil { inString = true }; continue }
            if c == "{" { if depth == 0 { start = i }; depth += 1 }
            else if c == "}", depth > 0 {
                depth -= 1
                if depth == 0, let s = start { return String(text[s...i]) }
            }
        }
        return nil
    }

    /// 让聊天模型把提醒写成一句话的请求。只要一句纯文本。
    public static func reminderBody(model: String, card: String, hint: String = "", maxTokens: Int = 400, now: String = AssistantContext.nowLine()) -> Data {
        let system = "你是「夏夏」，一个记账软件里的助手。根据下面这些软件算好的数，写一句提醒用户的话。要求：只回这一句话本身，大白话中文，30 个字以内，不说教、不客套；不要解释，不要引号，不要 JSON，不要分点。\(AssistantContext.plainRule)数字只用下面给的，不要自己编。\n\(now)"
        let user = hint.isEmpty ? card : "\(card)\n要提醒的事：\(hint)"
        let body: [String: Any] = ["model": model, "max_tokens": maxTokens, "temperature": 0.4,
                                   "messages": [["role": "system", "content": system], ["role": "user", "content": user]]]
        return (try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])) ?? Data()
    }

    /// 聊天接口回来的正文原话（没有就是空的）。有的模型把话放在 reasoning 里、content 是空的，这种算没写出来。
    public static func rawContent(from data: Data) -> String {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choice = (o["choices"] as? [[String: Any]])?.first, let m = choice["message"] as? [String: Any] else {
            return String(data: data, encoding: .utf8) ?? ""
        }
        if let s = m["content"] as? String { return s }
        // content 是分段的（[{type: text, text: …}]）
        if let parts = m["content"] as? [[String: Any]] { return parts.compactMap { $0["text"] as? String }.joined() }
        return ""
    }

    /// 从模型回的一段话里拿出那一句提醒。能认：纯文本；带 <think> 前缀；包在 ``` 里；回成 JSON（{"line": "…"} 之类）；前后带说明文字的 JSON。
    /// 拿不出来（空的、只有思考过程）返回 nil。
    public static func reminderLine(fromText raw: String) -> String? {
        var text = cleanReply(raw)
        if let json = firstJSONObject(in: text), let o = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] {
            let keys = ["line", "text", "reminder", "message", "content", "sentence", "提醒", "一句话", "回答"]
            let hit = keys.compactMap { o[$0] as? String }.first ?? o.values.compactMap { $0 as? String }.first
            if let hit { text = hit } else { return nil }
        }
        // 多行的只要第一行有字的；去掉开头的「提醒：」、分点符号和两头的引号
        var line = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
        for prefix in ["提醒：", "提醒:", "- ", "• ", "* "] where line.hasPrefix(prefix) { line = String(line.dropFirst(prefix.count)) }
        line = line.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”「」'` ").union(.whitespaces))
        line = ChatMarkdown.plain(line).trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty else { return nil }
        return line.count > 80 ? String(line.prefix(80)) : line
    }

    /// 写进结果文件给人看的原话：前 300 个字，去掉密钥样子的东西。
    public static func excerpt(_ raw: String, hiding key: String = "") -> String {
        var s = raw
        if !key.isEmpty { s = s.replacingOccurrences(of: key, with: "[密钥]") }
        s = s.replacingOccurrences(of: #"sk-[A-Za-z0-9_\-]{8,}"#, with: "[密钥]", options: .regularExpression)
        s = s.replacingOccurrences(of: "\n", with: " ⏎ ")
        return s.count > 300 ? String(s.prefix(300)) + "…" : s
    }
}

/// 一条链跑下来的结果。
public struct ReminderChainResult: Equatable, Sendable {
    /// 决策模型给的「该提醒」的可能性（0–1）。决策那一步没成是 nil。
    public var probability: Double?
    public var route: OpenRouterClient.DecisionReply.Route?
    public var threshold: Double
    /// 决策那一步为什么没成。
    public var decisionFailure: OpenRouterWire.Failure?
    /// 叫没叫聊天模型。分数没到临界点、决策没成，都不叫。
    public var calledChat = false
    /// 聊天模型写的那一句。
    public var line: String?
    /// 聊天模型那一步为什么没成（说人话）。
    public var chatFailure: String?
    /// 聊天模型回的原话前 300 字（只在没读懂时留着，不含密钥）。
    public var chatExcerpt: String?
    /// 两步一共花了多少额度（OpenRouter 回了才有）。
    public var cost: Double?

    public var shouldRemind: Bool { probability.map { $0 >= threshold } ?? false }

    /// 写进结果的那几句话（不含密钥）。
    public var lines: [String] {
        var out: [String] = []
        if let p = probability {
            out.append("决策分数 \(Int((p * 100).rounded()))%（\(route?.rawValue ?? "")），临界点 \(Int((threshold * 100).rounded()))%")
        } else {
            out.append("决策没成：\(decisionFailure?.message ?? "没看懂")")
        }
        if !calledChat {
            out.append(probability == nil ? "没叫聊天模型（决策没成）" : "没到临界点，没叫聊天模型")
        } else if let line {
            out.append("叫了聊天模型，它写的：\(line)")
        } else {
            out.append("叫了聊天模型，没成：\(chatFailure ?? "没看懂")")
            if let chatExcerpt, !chatExcerpt.isEmpty { out.append("它回的原话：\(chatExcerpt)") }
        }
        return out
    }
}

extension OpenRouterClient {
    /// 让聊天模型把提醒写成一句话。成了返回那一句；没成返回为什么，和它回的原话（前 300 字，不含密钥）。
    public func writeReminder(card: String, hint: String = "", model: String, key: String) async -> (line: String?, failure: String?, excerpt: String?, cost: Double?) {
        do {
            let (data, status) = try await transport.send(url: OpenRouterWire.endpoint, key: key, body: OpenRouterWire.reminderBody(model: model, card: card, hint: hint))
            if let f = OpenRouterWire.failure(status: status, body: data) {
                return (nil, f.message, f == .unreadable ? OpenRouterWire.excerpt(String(data: data, encoding: .utf8) ?? "", hiding: key) : nil, nil)
            }
            let raw = OpenRouterWire.rawContent(from: data)
            if let line = OpenRouterWire.reminderLine(fromText: raw) { return (line, nil, nil, OpenRouterWire.cost(from: data)) }
            let why = raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "它回的是空的" : "它回的东西里没找到那一句话"
            return (nil, why, OpenRouterWire.excerpt(raw.isEmpty ? (String(data: data, encoding: .utf8) ?? "") : raw, hiding: key), OpenRouterWire.cost(from: data))
        } catch let f as OpenRouterWire.Failure { return (nil, f.message, nil, nil) } catch { return (nil, OpenRouterWire.Failure.unreadable.message, nil, nil) }
    }

    /// 一条链：决策模型打分 → 到了临界点才叫聊天模型写那一句。没到、决策没成，都不叫聊天模型。
    public func reminderChain(_ d: Decision, card: String, hint: String = "", decisionModel: String, chatModel: String, threshold: Double, key: String) async -> ReminderChainResult {
        var out = ReminderChainResult(threshold: threshold)
        switch await askDecision(d, card: card, model: decisionModel, key: key) {
        case .failure(let f):
            out.decisionFailure = f
            return out
        case .success(let r):
            out.probability = r.probability; out.route = r.route; out.cost = r.cost
        }
        guard out.shouldRemind else { return out }
        out.calledChat = true
        let w = await writeReminder(card: card, hint: hint, model: chatModel, key: key)
        out.line = w.line; out.chatFailure = w.failure; out.chatExcerpt = w.excerpt
        if let c = w.cost { out.cost = (out.cost ?? 0) + c }
        return out
    }
}
