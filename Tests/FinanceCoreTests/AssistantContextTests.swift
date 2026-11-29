import XCTest
@testable import FinanceCore

/// 给模型带的「现在几点」和「不要 Markdown」，以及气泡里 Markdown 的显示。日期用固定的日子和时区测。
final class AssistantContextTests: XCTestCase {
    private func date(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }
    private let madrid = TimeZone(identifier: "Europe/Madrid")!

    func testNowUsesTheDevicesTimeZone() {
        // 2026-11-28 17:05 UTC = 马德里 18:05，星期六
        let d = date("2026-11-28T17:05:00Z")
        XCTAssertEqual(AssistantContext.now(d, timeZone: madrid), "2026 年 11 月 28 日 星期六，Europe/Madrid，18:05")
        // 同一刻在上海已经是第二天凌晨，星期日
        XCTAssertEqual(AssistantContext.now(d, timeZone: TimeZone(identifier: "Asia/Shanghai")!), "2026 年 11 月 29 日 星期日，Asia/Shanghai，01:05")
        // 夏令时：7 月马德里是 UTC+2；个位数的月、日、分钟补零只补时间
        XCTAssertEqual(AssistantContext.now(date("2026-07-01T07:03:00Z"), timeZone: madrid), "2026 年 7 月 1 日 星期三，Europe/Madrid，09:03")
        XCTAssertEqual(AssistantContext.now(date("2026-01-05T00:00:00Z"), timeZone: TimeZone(identifier: "Atlantic/Reykjavik")!), "2026 年 1 月 5 日 星期一，Atlantic/Reykjavik，00:00")
        XCTAssertTrue(AssistantContext.nowLine(d, timeZone: madrid).hasPrefix("现在是 2026 年 11 月 28 日 星期六，Europe/Madrid，18:05。"))
    }

    /// 每条路给模型的话里都有「现在几点」和「不要 Markdown」。
    func testEveryRouteCarriesTheDateAndThePlainRule() throws {
        let now = AssistantContext.nowLine(date("2026-11-28T17:05:00Z"), timeZone: madrid)
        func messages(_ data: Data) throws -> [[String: String]] {
            try XCTUnwrap((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["messages"] as? [[String: String]])
        }
        // OpenRouter 聊天模型（问夏夏）
        let chat = try messages(OpenRouterWire.chatBody(model: "m", numbers: "还能花 96 €", question: "今天几号", now: now))
        XCTAssertFalse(chat[0]["content"]?.contains("只读摘要") == true)
        XCTAssertTrue(chat[0]["content"]?.contains("记账由 app 完成") == true)
        XCTAssertTrue(chat[0]["content"]?.contains("用用户的语言回答") == true)
        XCTAssertTrue(chat[0]["content"]?.contains("不要回复「记好了」") == true)
        XCTAssertTrue(chat[0]["content"]!.contains("星期六，Europe/Madrid，18:05")); XCTAssertTrue(chat[0]["content"]!.contains("不要用 Markdown"))
        // OpenRouter 聊天模型（写提醒那一句）
        let remind = try messages(OpenRouterWire.reminderBody(model: "m", card: "卡", now: now))
        XCTAssertTrue(remind[0]["content"]!.contains("18:05")); XCTAssertTrue(remind[0]["content"]!.contains("不要用 Markdown"))
        // 决策模型：专门的决策接口和聊天接口两种问法
        let d = Decisions.find(Decisions.remind)!
        let state = (try JSONSerialization.jsonObject(with: OpenRouterWire.decisionsBody(d, card: "卡", model: "m", now: now)) as? [String: Any])?["state"] as? String
        XCTAssertEqual(state, now + "\n卡")
        XCTAssertEqual(try messages(OpenRouterWire.decisionBody(d, card: "卡", model: "m", mode: .json, now: now))[1]["content"], now + "\n卡")
        // 不带日期也行（空的就不加那一行）
        XCTAssertEqual((try JSONSerialization.jsonObject(with: OpenRouterWire.decisionsBody(d, card: "卡", model: "m", now: "")) as? [String: Any])?["state"] as? String, "卡")
        // 默认就带（不用调用的人记着传）
        XCTAssertTrue(try messages(OpenRouterWire.chatBody(model: "m", numbers: "", question: "x"))[0]["content"]!.contains("现在是 "))
        // 连着的 AI 调 context 拿到的
        let ctx = LedgerContext(ledger: DemoData.make(endingOn: LocalDate(year: 2026, month: 11, day: 18)))
        XCTAssertNotNil(ctx.now); XCTAssertEqual(ctx.replyFormat, AssistantContext.plainRule)
        let json = String(decoding: try JSONEncoder().encode(ctx), as: UTF8.self)
        XCTAssertTrue(json.contains("\"now\"")); XCTAssertTrue(json.contains("replyFormat"))
    }

    #if os(macOS)
    /// Claude Code / Codex / Hermes 三条路用的是同一段话。
    func testCLIPromptCarriesTheDateAndThePlainRule() {
        let now = AssistantContext.nowLine(date("2026-11-28T17:05:00Z"), timeZone: madrid)
        let p = ChatRunner.prompt(question: "今天几号", voice: "温和", aim: nil, where: "总览", history: [], now: now)
        XCTAssertTrue(p.contains("现在是 2026 年 11 月 28 日 星期六，Europe/Madrid，18:05")); XCTAssertTrue(p.contains("不要用 Markdown"))
        XCTAssertTrue(ChatRunner.prompt(question: "x", voice: "", aim: nil, where: "", history: []).contains("现在是 "))
    }
    #endif

    func testPlainStripsMarkers() {
        XCTAssertEqual(ChatMarkdown.plain("这个月还能随便花 **976,61 €**，到月底还有 **12 天**"), "这个月还能随便花 976,61 €，到月底还有 12 天")
        XCTAssertEqual(ChatMarkdown.plain("*小心*点，__别超__，`代码`，~~划掉~~"), "小心点，别超，代码，划掉")
        XCTAssertEqual(ChatMarkdown.plain("## 这个月\n- 餐饮 **212 €**\n* 超市 142 €\n1. 第一"), "这个月\n• 餐饮 212 €\n• 超市 142 €\n1. 第一")
        XCTAssertEqual(ChatMarkdown.plain("看[这里](https://example.com)"), "看这里")
        // 不是记号的不动：乘号、金额、下划线连着的名字
        XCTAssertEqual(ChatMarkdown.plain("3 * 4 = 12，一共 1.234,56 €，file_name_x"), "3 * 4 = 12，一共 1.234,56 €，file_name_x")
        // 半截的加粗（模型被截断了）：星号也不留
        XCTAssertEqual(ChatMarkdown.plain("还能花 **976"), "还能花 976")
    }

    func testAttributedShowsStylesNotAsterisks() {
        let a = ChatMarkdown.attributed("这个月还能随便花 **976,61 €**，到月底还有 **12 天**")
        XCTAssertEqual(String(a.characters), "这个月还能随便花 976,61 €，到月底还有 12 天")
        let bold = a.runs.filter { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true }.map { String(a[$0.range].characters) }
        XCTAssertEqual(bold, ["976,61 €", "12 天"])
        let i = ChatMarkdown.attributed("要*小心*")
        XCTAssertTrue(i.runs.contains { $0.inlinePresentationIntent?.contains(.emphasized) == true })
        // 分点和换行留着
        XCTAssertEqual(String(ChatMarkdown.attributed("花得最多的：\n- 餐饮 **212 €**\n- 超市 142 €").characters), "花得最多的：\n• 餐饮 212 €\n• 超市 142 €")
        // 没有记号的原样
        XCTAssertEqual(String(ChatMarkdown.attributed("今天是 11 月 28 日，星期六。").characters), "今天是 11 月 28 日，星期六。")
        // 坏掉的记号：不露星号
        XCTAssertFalse(String(ChatMarkdown.attributed("还能花 **976").characters).contains("*"))
        XCTAssertFalse(String(ChatMarkdown.attributed("**没关上 *也没关上").characters).contains("**"))
    }

    func testReminderLineHasNoMarkers() {
        XCTAssertEqual(OpenRouterWire.reminderLine(fromText: "房租 **3 天后**扣，日常卡不够。"), "房租 3 天后扣，日常卡不够。")
        XCTAssertEqual(OpenRouterWire.reminderLine(fromText: "- **房租**要扣了"), "房租要扣了")
    }
}
