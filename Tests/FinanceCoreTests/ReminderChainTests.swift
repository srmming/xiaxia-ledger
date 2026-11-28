import XCTest
@testable import FinanceCore

/// 两个模型的那条链：决策模型打分 → 到了临界点才叫聊天模型写一句。全是编的回答，不联网。
final class ReminderChainTests: XCTestCase {
    /// 假的网络层：决策接口和聊天接口各回各的，记下叫了几次。
    final class Fake: OpenRouterTransport, @unchecked Sendable {
        var decision: (String, Int)
        var chat: [(String, Int)]
        private(set) var decisionCalls = 0
        private(set) var chatBodies: [[String: Any]] = []
        init(decision: (String, Int), chat: [(String, Int)] = []) { self.decision = decision; self.chat = chat }
        func send(url: String, key: String?, body: Data?) async throws -> (Data, Int) {
            if url == OpenRouterWire.decisionsEndpoint { decisionCalls += 1; return (Data(decision.0.utf8), decision.1) }
            chatBodies.append(body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:])
            guard !chat.isEmpty else { throw OpenRouterWire.Failure.noNetwork }
            let r = chat.removeFirst()
            return (Data(r.0.utf8), r.1)
        }
    }
    private func score(_ p: Double) -> (String, Int) { (#"{"model":"m","answers":{"answer":{"type":"noul","noul":\#(p)}},"usage":{"cost":0.00001}}"#, 200) }
    private func reply(_ content: String) -> (String, Int) {
        let data = try! JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": content]]], "usage": ["cost": 0.00002]])
        return (String(data: data, encoding: .utf8)!, 200)
    }
    private let d = Decisions.find(Decisions.remind)!
    private let key = "sk-demo-000-fake"
    private func run(_ t: Fake, threshold: Double = 0.7) async -> ReminderChainResult {
        await OpenRouterClient(transport: t).reminderChain(d, card: ReminderDecision.sample(.yes).card, hint: "房租 3 天后扣，日常卡不够",
                                                           decisionModel: "microsoft/microsoft-decision-1.1", chatModel: "deepseek/deepseek-v4.1-flash-1017", threshold: threshold, key: key)
    }

    func testBelowThresholdNeverCallsTheChatModel() async {
        let t = Fake(decision: score(0.17), chat: [reply("不该被叫到")])
        let r = await run(t)
        XCTAssertEqual(r.probability, 0.17); XCTAssertFalse(r.calledChat); XCTAssertNil(r.line)
        XCTAssertEqual(t.decisionCalls, 1); XCTAssertTrue(t.chatBodies.isEmpty, "没到临界点：一次聊天请求都不发")
        XCTAssertEqual(r.lines, ["决策分数 17%（决策接口），临界点 70%", "没到临界点，没叫聊天模型"])
        // 擦边：57% < 70% 也不叫
        let edge = Fake(decision: score(0.57), chat: [reply("x")])
        let e = await run(edge)
        XCTAssertFalse(e.calledChat); XCTAssertTrue(edge.chatBodies.isEmpty)
    }

    func testAboveThresholdCallsTheChatModelOnce() async {
        let t = Fake(decision: score(1.0), chat: [reply("房租 3 天后扣 650 €，日常卡只有 412 €，先转点过去。")])
        let r = await run(t)
        XCTAssertTrue(r.calledChat)
        XCTAssertEqual(r.line, "房租 3 天后扣 650 €，日常卡只有 412 €，先转点过去。")
        XCTAssertEqual(t.chatBodies.count, 1)
        XCTAssertEqual(t.chatBodies[0]["model"] as? String, "deepseek/deepseek-v4.1-flash-1017")
        XCTAssertNil(t.chatBodies[0]["logprobs"], "聊天模型只管写那一句，不让它打分")
        XCTAssertEqual(r.cost ?? 0, 0.00003, accuracy: 1e-9)
        XCTAssertEqual(r.lines[1], "叫了聊天模型，它写的：房租 3 天后扣 650 €，日常卡只有 412 €，先转点过去。")
        // 正好等于临界点：算到了
        let eq = await run(Fake(decision: score(0.7), chat: [reply("好")]))
        XCTAssertTrue(eq.calledChat)
    }

    func testDecisionFailureStopsTheChain() async {
        let t = Fake(decision: ("{}", 401), chat: [reply("x")])
        let r = await run(t)
        XCTAssertEqual(r.decisionFailure, .badKey); XCTAssertFalse(r.calledChat); XCTAssertTrue(t.chatBodies.isEmpty)
        XCTAssertEqual(r.lines, ["决策没成：密钥不对，或者已经失效了", "没叫聊天模型（决策没成）"])
    }

    /// 聊天模型回的每种样子都要读得出那一句。
    func testReminderLineReadsEveryShape() {
        let want = "房租 3 天后扣，日常卡不够。"
        let shapes: [String: String] = [
            "纯文本": want,
            "带引号": "「\(want)」",
            "think 前缀": "<think>用户的房租要扣了，余额不够，我应该提醒。</think>\n\n\(want)",
            "think 前缀大写": "<THINK>想一想</THINK>\(want)",
            "json 代码块": "```json\n{\"line\": \"\(want)\"}\n```",
            "没写语言的代码块": "```\n\(want)\n```",
            "前后有说明的 JSON": "好的，下面是提醒：\n{\"reminder\": \"\(want)\"}\n希望有帮助！",
            "think 加 JSON 代码块": "<think>先想</think>```json\n{\"text\": \"\(want)\"}\n```",
            "中文键的 JSON": "{\"提醒\": \"\(want)\"}",
            "没见过的键": "{\"output\": \"\(want)\"}",
            "多行只要第一行": "\(want)\n\n（以上是根据你的账本写的）",
            "带「提醒：」": "提醒：\(want)",
            "JSON 里的话带花括号": "{\"line\": \"\(want)\", \"note\": \"{不相干}\"}",
        ]
        for (name, raw) in shapes { XCTAssertEqual(OpenRouterWire.reminderLine(fromText: raw), want, name) }
        // 读不出来的
        XCTAssertNil(OpenRouterWire.reminderLine(fromText: ""))
        XCTAssertNil(OpenRouterWire.reminderLine(fromText: "<think>想了半天没写完"), "只有思考过程、被截断了")
        XCTAssertNil(OpenRouterWire.reminderLine(fromText: "{\"yes\": 0.8}"), "回成了打分，没有那一句话")
        // 太长的截到 80 个字
        XCTAssertEqual(OpenRouterWire.reminderLine(fromText: String(repeating: "长", count: 200))?.count, 80)
    }

    /// 打分那种 JSON 回答也一样容忍。
    func testYesProbabilityReadsEveryShape() {
        let shapes = [
            #"{"yes": 0.41}"#,
            "```json\n{\"yes\": 0.41}\n```",
            "<think>嗯</think>{\"yes\": 0.41}",
            "我的判断是：{\"yes\": 0.41}。因为余额不够。",
            #"{"是": "0.41"}"#,
            "<think>半截 {\"x\": 1</think>\n```json\n{ \"yes\": 0.41 }\n```\n说明：仅供参考 {\"yes\": 0.9}",
        ]
        for raw in shapes { XCTAssertEqual(DecisionMath.yesProbability(json: raw), 0.41, raw) }
        XCTAssertNil(DecisionMath.yesProbability(json: "不知道"))
        XCTAssertNil(DecisionMath.yesProbability(json: #"{"yes": 3}"#))
    }

    func testUnreadableChatReplyKeepsAnExcerptWithoutTheKey() async {
        // 只回了思考过程；里面还夹着密钥样子的东西，结果里不能出现
        let t = Fake(decision: score(0.9), chat: [reply("<think>key 是 \(key)，另一把 sk-or-v1-0123456789abcdef，我得想想怎么说")])
        let r = await run(t)
        XCTAssertTrue(r.calledChat); XCTAssertNil(r.line)
        XCTAssertEqual(r.chatFailure, "它回的东西里没找到那一句话")
        let text = r.lines.joined(separator: "\n")
        XCTAssertTrue(text.contains("它回的原话：")); XCTAssertFalse(text.contains("sk-")); XCTAssertTrue(text.contains("[密钥]"))
        // 空的
        let empty = await run(Fake(decision: score(0.9), chat: [reply("")]))
        XCTAssertEqual(empty.chatFailure, "它回的是空的")
        // 原话最多留 300 个字
        let long = await run(Fake(decision: score(0.9), chat: [reply("<think>" + String(repeating: "想", count: 900))]))
        XCTAssertLessThanOrEqual(long.chatExcerpt?.count ?? 0, 301)
        // 聊天接口报错：说人话，不往下
        let bad = await run(Fake(decision: score(0.9), chat: [(#"{"error":{"message":"no such model"}}"#, 404)]))
        XCTAssertEqual(bad.chatFailure, OpenRouterWire.Failure.badModel.message); XCTAssertNil(bad.line)
        // 没连上
        let off = await run(Fake(decision: score(0.9)))
        XCTAssertEqual(off.chatFailure, OpenRouterWire.Failure.noNetwork.message)
    }

    func testContentInPartsAndCleanHelpers() {
        let data = try! JSONSerialization.data(withJSONObject: ["choices": [["message": ["content": [["type": "text", "text": "分段的"], ["type": "text", "text": "回答"]]]]]])
        XCTAssertEqual(OpenRouterWire.rawContent(from: data), "分段的回答")
        XCTAssertEqual(try OpenRouterWire.chatText(from: Data(reply("<think>想</think>\n你还能花 96 €。").0.utf8)), "你还能花 96 €。")
        XCTAssertThrowsError(try OpenRouterWire.chatText(from: Data(reply("<think>只有思考").0.utf8)))
        XCTAssertEqual(OpenRouterWire.firstJSONObject(in: "a {\"k\": \"}\"} b {\"z\":1}"), "{\"k\": \"}\"}")
        XCTAssertNil(OpenRouterWire.firstJSONObject(in: "没有 { 配不上"))
        // 提醒那一句的请求：只要纯文本一句，不要 JSON
        let body = try! JSONSerialization.jsonObject(with: OpenRouterWire.reminderBody(model: "m", card: "卡", hint: "事")) as! [String: Any]
        XCTAssertNil(body["response_format"]); XCTAssertNil(body["logprobs"])
        let msgs = body["messages"] as! [[String: String]]
        XCTAssertTrue(msgs[0]["content"]!.contains("只回这一句话本身")); XCTAssertTrue(msgs[1]["content"]!.contains("要提醒的事：事"))
    }
}
