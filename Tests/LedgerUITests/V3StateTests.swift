#if os(macOS)
import FinanceCore
import AppKit
import Observation
import SwiftUI
import XCTest
@testable import LedgerUI

/// 界面 v3 开发版：点了按钮以后数字对不对、撤销回不回得去。数字全是编的示例。
@MainActor
final class V3StateTests: XCTestCase {
    private func eur(_ s: String) -> Money { Money(parsing: s)! }

    func testSidebarUsesSparkleAvailabilityAndRequestsItsUpdateWindow() {
        let update = AppUpdateSupport.state
        let original = update.available
        defer { update.available = original }
        update.available = nil

        let model = LedgerModel(store: InMemoryLedgerStore())
        let state = V3State(model: model)
        let changes = expectation(description: "侧栏监听 Sparkle 版本号")
        withObservationTracking {
            XCTAssertNil(state.sidebarUpdateVersion)
        } onChange: {
            changes.fulfill()
        }

        update.available = "0.3.3"
        wait(for: [changes], timeout: 1)
        XCTAssertEqual(state.sidebarUpdateVersion, "0.3.3")
        state.page = .bizHome
        let request = expectation(description: "使用 Sparkle 打开更新窗口")
        let observer = NotificationCenter.default.addObserver(forName: AppUpdateSupport.checkNow, object: nil, queue: nil) { _ in
            request.fulfill()
        }
        defer { NotificationCenter.default.removeObserver(observer) }
        state.openSidebarUpdate()
        wait(for: [request], timeout: 1)
        XCTAssertEqual(state.page, .bizHome)

        let demo = V3State()
        XCTAssertNil(demo.sidebarUpdateVersion)
        demo.updateVersion = "0.3.3"
        XCTAssertEqual(demo.sidebarUpdateVersion, "0.3.3")

        update.available = nil
        XCTAssertNil(state.sidebarUpdateVersion)
    }

    func testDemoNumbersMatchTheDesign() {
        let s = V3State()
        XCTAssertEqual(s.book.month.left, eur("976,61"))
        XCTAssertEqual(s.book.totals.have, eur("4815,61"), "生活的「一共有」不含店里的钱")
        XCTAssertEqual(s.book.totals.owe, eur("1840"))
        XCTAssertEqual(s.book.totals.net, eur("2975,61"))
        XCTAssertEqual(s.book.journey.remainingToNext, eur("181"))
        XCTAssertEqual(s.book.runway.monthsText, "2,8")
        // 几块加起来就是「一共有」；店里的钱不算
        XCTAssertEqual(s.book.wealthBlocks.map(\.amount).reduce(.zero, +), s.book.totals.have)
        XCTAssertEqual(s.book.wealthBlocks.first { $0.name == "日常能用" }?.amount, eur("1581,61"), "日常能用 = 日常卡 + 现金，不含储蓄的 2.400")
        XCTAssertEqual(s.book.wealthBlocks.map(\.name), ["存在目标里", "存着不动", "日常能用", "借出去的"])
    }

    func testFixedCostsAccountDayAndRises() {
        let s = V3State()
        XCTAssertEqual(s.book.usualFixedAccount, "小店账户", "默认从用得最多的那个账户扣")
        XCTAssertEqual(s.book.fixedRises.map(\.item.name), ["水电", "预约软件"], "涨得多的排前面")
        XCTAssertEqual(s.book.fixedRises.map(\.rise), [eur("12"), eur("5")])
        XCTAssertFalse(s.change("加好了") { try $0.addFixedCost(name: "店面保险", amount: self.eur("35"), day: 12, account: "日常卡") }, "生活的账户不能扣店里的固定开销")
        XCTAssertFalse(s.change("加好了") { try $0.addFixedCost(name: "店面保险", amount: self.eur("35"), day: 32, account: "小店账户") })
        XCTAssertTrue(s.change("加好了") { try $0.addFixedCost(name: "店面保险", amount: self.eur("35"), day: 31, account: "店的信用卡") }, "店的信用卡也能扣")
        let x = s.book.fixedCosts.first { $0.name == "店面保险" }
        XCTAssertEqual(x?.note, "每月 31 日 · 店的信用卡")
        XCTAssertEqual(s.book.fixedRises.count, 2, "新加的不算涨")
        // 改贵了：记住原来多少，出现在「比上个月多了的」里；再改一次，还是跟最早那个数比
        XCTAssertTrue(s.change("改好了") { try $0.editFixedCost("店面房租", amount: self.eur("650"), day: 5, account: "小店账户") })
        XCTAssertTrue(s.change("改好了") { try $0.editFixedCost("店面房租", amount: self.eur("660")) })
        XCTAssertEqual(s.book.fixedRises.first?.item.name, "店面房租")
        XCTAssertEqual(s.book.fixedRises.first?.rise, eur("60"))
        XCTAssertEqual(s.book.fixedCosts.first { $0.name == "店面房租" }?.note, "每月 5 日 · 小店账户")
        // 停着的不算
        XCTAssertTrue(s.change("停") { try $0.setFixedCost("水电", paused: true) })
        XCTAssertFalse(s.book.fixedRises.contains { $0.item.name == "水电" })
        // 分期也能选从哪扣；店里的账户不行
        XCTAssertFalse(s.change("记") { try $0.addInstallment(name: "新冰箱", total: self.eur("600"), periods: 12, paid: 0, day: 8, from: "小店账户") })
        XCTAssertTrue(s.change("记") { try $0.addInstallment(name: "新冰箱", total: self.eur("600"), periods: 12, paid: 0, day: 8, from: "日常卡") })
        XCTAssertEqual(s.book.upcoming.last?.account, "日常卡")
    }

    func testShopChannelsExpensesAndFlow() {
        let s = V3State()
        let bank = s.book.account("小店账户")!.balance, cash = s.book.account("店里现金")!.balance
        // 按渠道记今天：每个渠道的钱进各自的账户
        XCTAssertTrue(s.change("记") { try $0.recordShopDay(18, channels: [.init("小店账户", self.eur("112")), .init("店里现金", self.eur("74"))]) })
        let day = s.book.shopDays.first { $0.day == 18 }!
        XCTAssertEqual(day.total, eur("186"))
        XCTAssertEqual(s.book.channels(of: day).map(\.account), ["小店账户", "店里现金"])
        XCTAssertEqual(s.book.account("小店账户")?.balance, bank + eur("112"))
        XCTAssertEqual(s.book.account("店里现金")?.balance, cash + eur("74"))
        // 改同一天：只算差的；只填总数就进常用的那个渠道
        XCTAssertTrue(s.change("改") { try $0.recordShopDay(18, channels: [.init($0.usualShopChannel, self.eur("200"))]) })
        XCTAssertEqual(s.book.account("小店账户")?.balance, bank + eur("200"))
        XCTAssertEqual(s.book.account("店里现金")?.balance, cash)
        // 新加一个渠道（店账户）马上能用；生活的账户、欠款账户不能当渠道
        XCTAssertTrue(s.change("加") { try $0.addShopAccount(emoji: "📟", name: "收款机", balance: .zero, owes: false) })
        XCTAssertTrue(s.change("改") { try $0.recordShopDay(18, channels: [.init("收款机", self.eur("50")), .init("小店账户", self.eur("150"))]) })
        XCTAssertEqual(s.book.account("收款机")?.balance, eur("50"))
        XCTAssertFalse(s.change("改") { try $0.recordShopDay(18, channels: [.init("日常卡", self.eur("50"))]) })
        XCTAssertFalse(s.change("改") { try $0.recordShopDay(18, channels: [.init("店的信用卡", self.eur("50"))]) })
        // 老记法的那些天也能按渠道看
        let old = s.book.shopDays.first { $0.day == 17 }!
        XCTAssertEqual(s.book.channels(of: old).map(\.amount).reduce(.zero, +), old.total)
        // 休息：把这天收的从各个账户里退回去
        XCTAssertTrue(s.change("休") { try $0.markShopRest(18) })
        XCTAssertEqual(s.book.account("收款机")?.balance, .zero)
        XCTAssertEqual(s.book.account("小店账户")?.balance, bank)
        // 店里的开销：分类、账户、日期
        let out = s.book.shopFlowOut, life = s.book.month.spent
        XCTAssertTrue(s.change("记") { try $0.recordShopExpense(name: "胶带", amount: self.eur("12"), category: "包装耗材", account: "店里现金", daysAgo: 2) })
        XCTAssertEqual(s.book.shopFlowOut, out + eur("12"))
        XCTAssertEqual(s.book.account("店里现金")?.balance, cash - eur("12"))
        XCTAssertEqual(s.book.month.spent, life, "店里的开销不算进生活这个月花掉的")
        XCTAssertEqual(s.book.shopFlow.first { $0.detail.contains("胶带") }?.day, 16)
        XCTAssertFalse(s.change("记") { try $0.recordShopExpense(name: "x", amount: self.eur("5"), category: "餐饮", account: "店里现金") }, "只认生意的分类")
        XCTAssertFalse(s.change("记") { try $0.recordShopExpense(name: "x", amount: self.eur("5"), category: "进货", account: "日常卡") }, "生活的账户不能付店里的开销")
        // 刷店的信用卡：欠的变多
        XCTAssertTrue(s.change("记") { try $0.recordShopExpense(name: "海报", amount: self.eur("30"), category: "广告", account: "店的信用卡") })
        XCTAssertEqual(s.book.account("店的信用卡")?.balance, eur("210"))
        // 流水：收的是正的、花的是负的，新的在前，全是店里的
        let flow = s.book.shopFlow
        XCTAssertEqual(flow.map(\.day), flow.map(\.day).sorted(by: >))
        XCTAssertEqual(s.book.shopFlowIn, s.book.shopSalesTotal)
        XCTAssertEqual(TrialBook.shopCategories.count, 11)
        // 按日子记：这个月里的进那一天；上个月的按渠道各记一笔店里的收入；还没到的不行
        let b2 = s.book.account("小店账户")!.balance
        XCTAssertTrue(s.change("记") { try $0.recordShopIncome(daysAgo: 2, channels: [.init("小店账户", self.eur("90"))]) })
        XCTAssertEqual(s.book.shopDays.first { $0.day == 16 }?.total, eur("90"), "16 号原来没记")
        XCTAssertTrue(s.change("记") { try $0.recordShopIncome(daysAgo: 30, channels: [.init("小店账户", self.eur("70")), .init("店里现金", self.eur("10"))]) })
        XCTAssertEqual(s.book.account("小店账户")?.balance, b2 + eur("160"))
        XCTAssertEqual(s.book.entries.filter { $0.side == .biz && $0.daysAgo == 30 }.count, 2)
        XCTAssertFalse(s.change("记") { try $0.recordShopIncome(daysAgo: -1, channels: [.init("小店账户", self.eur("70"))]) })
        XCTAssertFalse(s.change("记") { try $0.recordShopIncome(daysAgo: 30, channels: [.init("日常卡", self.eur("70"))]) })
        // 进货、还供货商也能选账户
        XCTAssertTrue(s.change("进") { try $0.addPurchase(name: "花泥", amount: self.eur("20"), note: "今天", account: "店里现金") })
        XCTAssertEqual(s.book.account("店里现金")?.balance, cash - eur("32") + eur("10"))
        XCTAssertFalse(s.change("进") { try $0.addPurchase(name: "花泥", amount: self.eur("20"), note: "今天", account: "日常卡") })
    }

    func testDeleteAndEditGoals() {
        let s = V3State()
        let have = s.book.totals.have, daily = s.book.account("日常卡")!.balance, jar = s.book.sum(.goal)
        let small = s.book.smallGoals[0]
        // 改大目标：名字、金额；已存的不变
        XCTAssertTrue(s.change("改") { try $0.editBigGoal(name: "换新笔记本", total: self.eur("1600")) })
        XCTAssertEqual(s.book.journey.name, "换新笔记本")
        XCTAssertEqual(s.book.journey.total, eur("1600"))
        XCTAssertEqual(s.book.journey.saved, eur("519"))
        XCTAssertFalse(s.change("改") { try $0.editBigGoal(name: small.name, total: self.eur("1600")) }, "不能和小目标重名")
        // 删大目标，钱挪给一个小目标：钱还在目标罐里
        XCTAssertFalse(s.change("删") { try $0.removeBigGoal(moneyTo: .bigGoal) })
        XCTAssertTrue(s.change("删") { try $0.removeBigGoal(moneyTo: .smallGoal(small.id)) })
        XCTAssertEqual(s.book.journey.total, .zero, "删完没有大目标")
        XCTAssertEqual(s.book.smallGoals[0].saved, small.saved + eur("519"))
        XCTAssertEqual(s.book.sum(.goal), jar)
        XCTAssertEqual(s.book.totals.have, have, "钱只是换了地方")
        XCTAssertFalse(s.change("删") { try $0.removeBigGoal() }, "没有大目标了")
        // 撤销：大目标回来
        s.undo()
        XCTAssertEqual(s.book.journey.saved, eur("519"))
        // 删大目标，钱放回账户（不说放哪，就是第一个日常能用的）
        XCTAssertTrue(s.change("删") { try $0.removeBigGoal() })
        XCTAssertEqual(s.book.account("日常卡")?.balance, daily + eur("519"))
        XCTAssertEqual(s.book.sum(.goal), jar - eur("519"))
        XCTAssertEqual(s.book.totals.have, have)
        XCTAssertFalse(s.change("删") { try $0.removeSmallGoal(small.id, moneyTo: .bigGoal) }, "没有大目标，挪不过去")
        XCTAssertFalse(s.change("删") { try $0.removeSmallGoal(small.id, moneyTo: .smallGoal(small.id)) }, "不能挪给自己")
        XCTAssertFalse(s.change("删") { try $0.removeSmallGoal(small.id, moneyTo: .account("小店账户")) }, "不能放进店里的账户")
        let other = s.book.smallGoals[1]
        XCTAssertTrue(s.change("删") { try $0.removeSmallGoal(small.id, moneyTo: .smallGoal(other.id)) })
        XCTAssertEqual(s.book.smallGoals.first { $0.id == other.id }?.saved, other.saved + small.saved)
        XCTAssertEqual(s.book.smallGoals.count, 2)
    }

    func testJarMatchesGoalsAndFinishedBigGoal() {
        let s = V3State()
        XCTAssertEqual(s.book.sum(.goal), eur("714"), "519 + 120 + 60 + 15")
        XCTAssertEqual(s.book.sum(.goal), s.book.goalMoney)
        XCTAssertFalse(s.book.journey.isFinished, "示例的大目标还在走")
        XCTAssertFalse(s.change("收") { try $0.archiveBigGoal() }, "没存够不能收")
        let have = s.book.totals.have
        // 存够大目标 → 收进走完的路，钱放回日常卡，位置空出来
        XCTAssertTrue(s.change("存") { _ = try $0.deposit($0.journey.total - $0.journey.saved, from: "储蓄") })
        XCTAssertTrue(s.book.journey.isFinished)
        XCTAssertEqual(s.book.sum(.goal), s.book.goalMoney)
        XCTAssertTrue(s.change("收") { try $0.archiveBigGoal() })
        XCTAssertEqual(s.book.journey.total, .zero)
        XCTAssertEqual(s.book.finishedGoals.first?.name, "换新电脑")
        XCTAssertEqual(s.book.finishedGoals.first?.date, "2026 年 11 月")
        XCTAssertEqual(s.book.sum(.goal), s.book.goalMoney)
        XCTAssertEqual(s.book.sum(.goal), eur("195"), "只剩小目标的钱")
        XCTAssertEqual(s.book.totals.have, have)
        // 定一个新的大目标：从 0 开始，不会把小目标的钱算成它的
        XCTAssertTrue(s.change("定") { try $0.startGoal(name: "去海边住一周", total: self.eur("800")) })
        XCTAssertEqual(s.book.journey.saved, .zero)
        XCTAssertEqual(s.book.sum(.goal), s.book.goalMoney)
    }

    func testFilesGoThroughXia() async throws {
        let s = V3State()
        s.onboardingStep = nil
        XCTAssertEqual(V3AddSheet.ways, ["说一句", "自己填"], "记一笔里没有「拖文件」了")
        let before = s.book.entries.count
        // 交一份流水：打开聊天，带着文件，什么都还没写入
        s.handToXia()
        XCTAssertTrue(s.chatOpen)
        XCTAssertEqual(s.chat.last?.attachment, "📄 晴空银行 11 月流水.csv")
        XCTAssertEqual(s.book.entries.count, before, "确认之前不写入")
        try await Task.sleep(for: .seconds(1))
        guard case .statement(_, let total, let added, let skipped)? = s.chat.last?.confirm else { return XCTFail("夏夏应该回一张流水确认卡") }
        XCTAssertEqual(total, added + skipped)
        XCTAssertEqual(s.book.entries.count, before, "卡出来了也还没写入")
        // 链接、带着「要不要买」的图：不是来记账的
        XCTAssertFalse(s.hand(.link("https://example.com/x"), text: ""))
        XCTAssertFalse(s.hand(.image(NSImage(size: .init(width: 4, height: 4)), "耳机.jpg"), text: "这个要不要买"))
        // 一张图：当小票，回小票确认卡
        XCTAssertTrue(s.hand(.image(NSImage(size: .init(width: 4, height: 4)), "小票.jpg"), text: ""))
        XCTAssertNotNil(s.chat.last?.thumb)
        try await Task.sleep(for: .seconds(1))
        guard case .receipt(let place, let amount, let account)? = s.chat.last?.confirm else { return XCTFail("夏夏应该回一张小票确认卡") }
        XCTAssertEqual(place, "Super Sol"); XCTAssertEqual(amount, eur("23,40")); XCTAssertEqual(account, "日常卡")
        XCTAssertEqual(s.book.entries.count, before)
    }

    func testMonthSwitchIsSharedAndClamped() {
        let s = V3State()
        XCTAssertTrue(s.isThisMonth); XCTAssertEqual(s.monthLabel, "11 月")
        XCTAssertEqual(s.book.months.map(\.month), [9, 10, 11])
        s.setMonth(.init(2026, 10))
        XCTAssertEqual(s.monthLabel, "10 月")
        s.page = .spending; XCTAssertEqual(s.monthKey, .init(2026, 10), "换页还是同一个月")
        XCTAssertEqual(s.monthData.spentTotal, eur("1504,40"))
        XCTAssertEqual(s.monthData.sliceTotal, eur("1504,40"))
        XCTAssertEqual(s.monthData.left, eur("635,60"))
        XCTAssertNotEqual(s.monthData.topSlices().map(\.name), s.book.spendSlices().map(\.name), "圆环和单子是那个月的")
        s.setMonth(.init(2027, 3)); XCTAssertTrue(s.isThisMonth, "还没到的月份选不了")
        s.setMonth(.init(2020, 1)); XCTAssertEqual(s.monthKey, .init(2026, 9), "最早到有数据的那个月")
        s.setMonth(s.book.thisMonth); XCTAssertNil(s.viewMonth, "回到这个月")
        XCTAssertEqual(s.monthData.spentTotal, s.book.month.spentTotal)
    }

    func testDonutKnowsWhichSliceTheMouseIsOn() {
        // 两段各一半：右半边是第一段，左半边是第二段；圆心和环外面都不算
        let slices: [(id: String, value: Double)] = [("甲", 50), ("乙", 50)]
        let side: CGFloat = 200
        func hit(_ x: CGFloat, _ y: CGFloat) -> String? { V3Donut<EmptyView>.slice(at: CGPoint(x: x, y: y), side: side, slices: slices) }
        XCTAssertEqual(hit(180, 100), "甲")
        XCTAssertEqual(hit(20, 100), "乙")
        XCTAssertEqual(hit(110, 15), "甲", "正上方偏右一点是第一段的开头")
        XCTAssertEqual(hit(90, 15), "乙", "正上方偏左一点是最后一段的结尾")
        XCTAssertNil(hit(100, 100), "圆心是空的")
        XCTAssertNil(hit(2, 2), "环外面")
    }

    func testOneGoalOneAccount() {
        let s = V3State()
        XCTAssertTrue(s.book.goalAccountsAreConsistent, "示例：每个目标各有一个存钱罐，已存 = 余额")
        XCTAssertEqual(s.book.accounts.filter { $0.block == .goal }.map(\.balance), [eur("519"), eur("120"), eur("60"), eur("15")])
        XCTAssertFalse(s.book.accounts.contains { $0.name == "目标罐" }, "合在一起的那个目标罐没了")
        XCTAssertEqual(s.book.goalPlaceCandidates.map(\.name), ["储蓄"], "已有账户只列存起来的，不列日常卡、现金、信用卡、别的目标的")
        var plain = V3State.demoBook; plain.lifePins = []
        XCTAssertEqual(plain.pinned(on: .life).map(\.name), ["日常卡", "换新电脑 存钱罐"], "默认置顶日常卡和大目标那张")
        var have = s.book.totals.have
        // 存一笔 = 从日常卡转到这个目标的账户，总数不变
        XCTAssertTrue(s.change("存") { _ = try $0.deposit(self.eur("30"), from: "日常卡") })
        XCTAssertEqual(s.book.bigGoalHome?.balance, eur("549")); XCTAssertEqual(s.book.totals.have, have)
        XCTAssertFalse(s.change("存") { _ = try $0.deposit(self.eur("5"), from: "新跑鞋 存钱罐") }, "不能拿别的目标的钱来存")
        XCTAssertTrue(s.book.goalAccountsAreConsistent)
        // 在管理账户里改目标账户的余额：目标已存跟着变
        XCTAssertTrue(s.change("改") { try $0.editAccount("换新电脑 存钱罐", newName: "换新电脑 存钱罐", balance: self.eur("600"), secret: false) })
        XCTAssertEqual(s.book.journey.saved, eur("600"))
        have = s.book.totals.have   // 手动把余额改多了 51，后面拿这个数当基准
        // 小目标满了先删一个，再加一个放进已有账户的：储蓄里的 2.400 算已存，储蓄不再能给别的目标用
        let shoes = s.book.smallGoals.first { $0.name == "新跑鞋" }!
        XCTAssertTrue(s.change("删") { try $0.removeSmallGoal(shoes.id, moneyTo: .account("日常卡")) })
        XCTAssertNil(s.book.account("新跑鞋 存钱罐"), "为它新开的存钱罐跟着删")
        XCTAssertEqual(s.book.totals.have, have)
        XCTAssertFalse(s.change("加") { try $0.addSmallGoal(name: "攒个底", target: self.eur("3000"), place: .existing("日常卡")) }, "日常卡不能拿来放目标的钱")
        XCTAssertTrue(s.change("加") { try $0.addSmallGoal(name: "攒个底", target: self.eur("3000"), place: .existing("储蓄")) })
        let base = s.book.smallGoals.first { $0.name == "攒个底" }!
        XCTAssertEqual(base.saved, eur("2400")); XCTAssertFalse(base.ownsAccount)
        XCTAssertTrue(s.book.goalPlaceCandidates.isEmpty, "一个账户只能对一个目标")
        XCTAssertFalse(s.change("定") { try $0.addSmallGoal(name: "x", target: self.eur("50"), place: .existing("储蓄")) })
        XCTAssertTrue(s.book.goalAccountsAreConsistent)
        XCTAssertEqual(s.book.totals.have, have)
        // 删这个目标：钱留在原账户，储蓄留着、只是不再算目标的
        XCTAssertTrue(s.change("删") { try $0.removeSmallGoal(base.id, moneyTo: .stay) })
        XCTAssertEqual(s.book.account("储蓄")?.balance, eur("2400")); XCTAssertEqual(s.book.account("储蓄")?.block, .emergency)
        XCTAssertEqual(s.book.goalPlaceCandidates.map(\.name), ["储蓄"])
        XCTAssertFalse(s.change("删") { try $0.removeBigGoal(moneyTo: .stay) }, "新开的存钱罐会删，钱不能留在里面")
        // 换大目标：账户跟着目标走
        let trip = s.book.smallGoals.first { $0.name == "周末短途旅行" }!
        XCTAssertTrue(s.change("换") { try $0.promoteSmallGoal(trip.id) })
        XCTAssertEqual(s.book.bigGoalHome?.name, "周末短途旅行 存钱罐")
        XCTAssertTrue(s.book.goalAccountsAreConsistent)
        // 改名：存钱罐跟着改名
        XCTAssertTrue(s.change("改") { try $0.editBigGoal(name: "去海边", total: self.eur("300")) })
        XCTAssertEqual(s.book.bigGoalHome?.name, "去海边 存钱罐")
        // 删大目标：钱回日常卡，存钱罐删掉；再定一个新的放进储蓄
        XCTAssertTrue(s.change("删") { try $0.removeBigGoal() })
        XCTAssertNil(s.book.account("去海边 存钱罐"))
        XCTAssertTrue(s.change("定") { try $0.startGoal(name: "攒首付", total: self.eur("9000"), place: .existing("储蓄")) })
        XCTAssertEqual(s.book.journey.saved, eur("2400")); XCTAssertFalse(s.book.bigGoalOwnsAccount)
        XCTAssertTrue(s.book.goalAccountsAreConsistent)
        XCTAssertEqual(s.book.totals.have, have, "怎么折腾，总数都不变")
    }

    func testSurpriseExpenses() {
        let s = V3State()
        let oct = TrialBook.MonthKey(2026, 10)
        // 10 月两笔：看牙 120、手机换屏幕 89，都是之前标成意外的（按规则它们没到那个月花销的一成）
        XCTAssertEqual(s.book.surprises(in: oct).map(\.place), ["牙科诊所 Sonrisa", "手机换屏幕"])
        XCTAssertEqual(s.book.surprises(in: oct).map(\.amount).reduce(.zero, +), -eur("209"))
        XCTAssertTrue(s.book.surprises(in: s.book.thisMonth).isEmpty, "11 月都是平常的花销")
        // 「这不算意外」：拿掉，能撤销
        let tooth = s.book.surprises(in: oct)[0]
        XCTAssertTrue(s.change("好") { try $0.markSurprise(tooth.id, false) })
        XCTAssertEqual(s.book.surprises(in: oct).map(\.place), ["手机换屏幕"])
        s.undo()
        XCTAssertEqual(s.book.surprises(in: oct).count, 2)
        // 这个月记一笔大的：按规则算意外；流水里也能手动标、手动取消
        XCTAssertTrue(s.change("记") { try $0.record(name: "看病", emoji: "💊", amount: self.eur("180"), account: "日常卡", place: "急诊") })
        XCTAssertEqual(s.book.surprises(in: s.book.thisMonth).map(\.place), ["急诊"])
        let coffee = s.book.entries.first { $0.name == "咖啡" }!
        XCTAssertTrue(s.change("标") { try $0.markSurprise(coffee.id, true) })
        XCTAssertEqual(s.book.surprises(in: s.book.thisMonth).count, 2)
        XCTAssertFalse(s.change("标") { try $0.markSurprise(UUID(), true) })
        // 用的是正式账本那条规则的同一段：同类 3 次以上看 3 倍，否则看一成
        XCTAssertTrue(Outlook.isUnusual(amount: 100_00, sameCategory: [10_00, 12_00, 30_00], monthly: 5000_00))
        XCTAssertFalse(Outlook.isUnusual(amount: 30_00, sameCategory: [10_00, 12_00, 30_00], monthly: 100_00))
        XCTAssertTrue(Outlook.isUnusual(amount: 120_00, sameCategory: [], monthly: 1000_00))
        XCTAssertFalse(Outlook.isUnusual(amount: 89_00, sameCategory: [], monthly: 1500_00))
    }

    func testRealLedgerSnapshotIsReadOnly() {
        let real = DemoData.make(endingOn: LocalDate(year: 2026, month: 11, day: 18))
        let s = V3State(snapshotOf: real, today: LocalDate(year: 2026, month: 11, day: 18))
        XCTAssertTrue(s.readOnly); XCTAssertNil(s.onboardingStep)
        XCTAssertFalse(s.book.accounts.isEmpty); XCTAssertFalse(s.book.entries.isEmpty)
        let before = s.book
        // 只看不写：记一笔、改、删都被挡住，并且说人话
        let acc = s.book.accounts(for: .pay, side: .life).first?.name ?? ""
        XCTAssertFalse(s.change("记") { try $0.record(name: "午饭", emoji: "🍜", amount: self.eur("9"), account: acc) })
        XCTAssertTrue(s.toast?.text.contains("只能看") ?? false)
        XCTAssertTrue(s.book == before)
        XCTAssertEqual(s.monthLabel, "11 月")
    }

    // MARK: 问夏夏直接记账（不管连的是哪个 AI）。数字都是编的。

    /// 像聊天页那样说一句：先放进对话，再走 app 自己的记账流程。返回夏夏回的那句（nil = 交给 AI）。
    @discardableResult
    private func say(_ s: V3State, _ q: String) -> V3State.ChatMessage? {
        s.chat.append(.init(mine: true, text: q))
        let reply = s.chatStep(q)
        if let reply { s.chat.append(reply) }
        return reply
    }

    private func at(_ hour: Int, _ minute: Int) -> Date {
        Calendar(identifier: .gregorian).date(from: DateComponents(year: 2026, month: 11, day: 18, hour: hour, minute: minute))!
    }

    /// 只有一个「现金」的编造账本，没有流水。
    private func cashOnlyState() -> V3State {
        var b = V3State.demoBook
        b.accounts = [.init(emoji: "💶", name: "现金", note: "", balance: eur("500"), kind: .own, block: .daily)]
        b.entries = []
        let s = V3State()
        s.onboardingStep = nil
        s.replaceLedger(TrialLedger(book: b))
        return s
    }

    func testChatUsesTheSelectedBookUnlessTheMessageNamesASide() throws {
        let s = cashOnlyState()
        s.patch {
            $0.accounts.append(.init(emoji: "💶", name: "小店收银", note: "", balance: self.eur("500"),
                                     kind: .shop, block: .daily, side: .biz))
        }
        s.switchSide(.biz)
        for (message, expectedSide, expectedAccount) in [
            ("咖啡 3", TrialBook.Side.biz, "小店收银"),
            ("个人午饭 8", .life, "现金"),
            ("自己买了奶茶 4", .life, "现金"),
        ] {
            let reply = try XCTUnwrap(say(s, message))
            guard case .recorded = reply.confirm else { return XCTFail(reply.text) }
            let entry = try XCTUnwrap(s.book.entries.first { $0.id == s.lastRecorded?.entryID })
            XCTAssertEqual(entry.side, expectedSide, message)
            XCTAssertEqual(entry.account, expectedAccount, message)
        }
        s.switchSide(.life)
        for (message, expectedSide) in [("咖啡 3", TrialBook.Side.life), ("进货 12", .biz), ("进的货 13", .biz), ("店里咖啡 14", .biz)] {
            let reply = try XCTUnwrap(say(s, message))
            guard case .recorded = reply.confirm else { return XCTFail(reply.text) }
            XCTAssertEqual(s.book.entries.first { $0.id == s.lastRecorded?.entryID }?.side, expectedSide, message)
        }
    }

    func testSpanishChatCardsUseTheMessageLanguage() throws {
        let language = L10n.choice
        defer { L10n.choice = language }
        L10n.choice = .en
        let s = cashOnlyState()
        s.chatClock = { self.at(3, 26) }
        s.patch { $0.accounts.append(.init(emoji: "💳", name: "Tarjeta", note: "", balance: self.eur("500"), kind: .own, block: .daily)) }

        let ask = try XCTUnwrap(say(s, "cena 9"))
        XCTAssertTrue(ask.text.hasPrefix("Ayer"), ask.text)
        XCTAssertTrue(ask.text.contains("¿Qué cuenta usaste?"), ask.text)
        let recorded = try XCTUnwrap(say(s, "Tarjeta"))
        guard case .recorded(let card) = recorded.confirm else { return XCTFail(recorded.text) }
        XCTAssertEqual(card.status, "Anotado · Tarjeta")
        XCTAssertTrue(recorded.text.hasPrefix("Ayer · Personal"), recorded.text)
        XCTAssertEqual(s.chat.first { $0.id == ask.id }?.done, "Respondido")

        let duplicate = try XCTUnwrap(say(s, "cena 9 Tarjeta"))
        guard case .choices(let choices) = duplicate.confirm else { return XCTFail(duplicate.text) }
        XCTAssertTrue(duplicate.text.contains("duplicado"), duplicate.text)
        let action = try XCTUnwrap(choices.first)
        XCTAssertEqual(duplicate.choiceTitle(action), "Registrar de todos modos")
        XCTAssertNotNil(say(s, action)?.confirm)
    }

    func testMacLoadsSharedLanguageAndMigratesTheOldChoice() {
        let suite = "xiaxia-chat-language-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        let language = L10n.choice
        defer {
            defaults.removePersistentDomain(forName: suite)
            L10n.choice = language
        }
        var oldPrefs = V3Prefs()
        oldPrefs.language = 2
        oldPrefs.save(to: defaults)
        V3Prefs.loadAppLanguage(from: defaults)
        XCTAssertEqual(L10n.choice, .es)
        XCTAssertEqual(defaults.string(forKey: L10n.defaultsKey), AppLanguage.es.rawValue)

        defaults.set(AppLanguage.en.rawValue, forKey: L10n.defaultsKey)
        V3Prefs.loadAppLanguage(from: defaults)
        XCTAssertEqual(L10n.choice, .en)
    }

    func testOwnerSequenceRecordsAsksAccountOnceAndKeepsContextAcrossProviders() throws {
        let s = cashOnlyState()
        s.chatClock = { self.at(3, 26) }
        s.patch {
            $0.accounts.append(.init(emoji: "💳", name: "日常卡", note: "", balance: self.eur("800"), kind: .own, block: .daily))
            // 既有午饭一直用现金，晚饭没有历史。全程用同一份账户清单。
            for (day, amount) in [(2, "11"), (3, "13")] {
                $0.entries.append(.init(emoji: "🥗", name: "餐饮", meta: "", amount: -self.eur(amount),
                                        daysAgo: day, place: "午饭", account: "现金"))
            }
        }
        let initialAccounts = s.book.accounts.map(\.name)
        let initialCount = s.book.entries.count

        let lunch = try XCTUnwrap(say(s, "帮我记一笔：午饭 12,5"))
        guard case .recorded(let lunchCard) = lunch.confirm else { return XCTFail("齐全的一笔应直接入账") }
        XCTAssertEqual(lunch.text, "今天 · 生活 · 午饭 \(eur("12,50").v3)")
        XCTAssertEqual(lunchCard.status, "已入账 · 现金")
        XCTAssertNotNil(lunchCard.changeID)
        XCTAssertNil(lunchCard.inferredDraft)
        XCTAssertEqual(s.book.entries.count, initialCount + 1)

        // 2. 凌晨 3:26 的「晚饭 20」：记在昨天，只问一次账户，不问日期
        let ask = try XCTUnwrap(say(s, "晚饭 20"))
        guard case .choices(let choices) = ask.confirm else { return XCTFail("缺账户应问一句") }
        XCTAssertEqual(Set(choices), ["现金", "日常卡"])
        XCTAssertTrue(ask.text.contains("昨天"), ask.text)
        XCTAssertTrue(ask.text.contains("账户"), ask.text)
        XCTAssertFalse(ask.text.contains("哪天"))
        XCTAssertEqual(s.book.entries.count, initialCount + 1, "问账户时不写")
        XCTAssertNotNil(s.chatPending)

        // 3. 「?」按上下文解释：还差账户
        let why = try XCTUnwrap(say(s, "?"))
        XCTAssertTrue(why.text.contains("账户"), why.text)
        XCTAssertFalse(why.text.contains("哪天"))
        XCTAssertNotNil(s.chatPending)

        // 4. 换 AI：对话、等着补的那一笔都还在
        let count = s.chat.count
        let pending = s.chatPending
        s.chooseChatProvider(.claude)
        s.chooseChatProvider(nil)
        s.chooseChatProvider(nil, builtIn: true)
        XCTAssertEqual(s.chat.count, count)
        XCTAssertEqual(s.chatPending, pending)

        // 5. 回答「现金」：一定记上，日期还是昨天，卡上有「记在昨天 · 改」
        let dinner = try XCTUnwrap(say(s, "现金"))
        guard case .recorded(let dinnerCard) = dinner.confirm else { return XCTFail("答了账户必须入账") }
        XCTAssertEqual(dinnerCard.status, "已入账 · 现金")
        XCTAssertTrue(dinner.text.hasPrefix("昨天 · 生活 · 晚饭"), dinner.text)
        XCTAssertEqual(dinnerCard.inferredDraft?.daysAgo, 1)
        XCTAssertNil(s.chatPending)
        XCTAssertEqual(s.book.entries.count, initialCount + 2)
        XCTAssertEqual(s.book.entries.first { $0.amount == -self.eur("20") }?.daysAgo, 1)
        XCTAssertEqual(s.chat.first { $0.id == ask.id }?.done, "已回答", "回答过的选项收起来")

        // 6. 再问「?」：说的是刚才记下的那一笔
        let recap = try XCTUnwrap(say(s, "？"))
        for fact in ["昨天", "晚饭", "现金", eur("20").formatted] { XCTAssertTrue(recap.text.contains(fact), recap.text) }

        // 7. 「改」：挪到今天
        XCTAssertTrue(s.moveChatCardToToday(dinner.id))
        XCTAssertEqual(s.book.entries.count, initialCount + 2)
        XCTAssertEqual(s.book.entries.first { $0.amount == -self.eur("20") }?.daysAgo, 0)
        let moved = try XCTUnwrap(s.chat.first { $0.id == dinner.id })
        XCTAssertTrue(moved.text.hasPrefix("今天 · 生活 · 晚饭"), moved.text)
        if case .recorded(let card) = moved.confirm { XCTAssertNil(card.inferredDraft) } else { XCTFail() }

        XCTAssertEqual(s.book.accounts.map(\.name), initialAccounts)

        // 8. 哪里都没有「只读」
        XCTAssertFalse(s.chat.contains { $0.text.contains("只读") || ($0.provider ?? "").contains("只读") })
    }

    func testChatAfterMidnightUsesTheSameDayToDedupeAndSave() throws {
        let day = LocalDate(year: 2026, month: 11, day: 18)
        var ledger = Ledger.fresh
        ledger.accounts = [.init(id: "cash", name: "现金", kind: .cash)]
        _ = try ledger.addTransaction(.init(date: day, amount: -eur("5"), description: "午饭", accountID: "cash", bookID: "personal"), author: "测试")
        let s = V3State(snapshotOf: ledger, today: day, writable: true)
        s.author = "测试"
        let tomorrow = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: 1, to: at(1, 0)))
        s.chatClock = { tomorrow }
        let recorded = try XCTUnwrap(say(s, "午饭 5"))
        guard case .recorded = recorded.confirm else { return XCTFail(recorded.text) }
        XCTAssertEqual(s.real?.transactions.last?.date, day.adding(days: 1))
        XCTAssertTrue(try XCTUnwrap(say(s, "午饭 5")).isDuplicatePrompt)
    }

    func testMovingInferredDatePreservesEntryIDAndUndoesOnlyTheDateEdit() throws {
        let day = LocalDate(year: 2026, month: 11, day: 18)
        var ledger = Ledger.fresh
        ledger.accounts = [.init(id: "cash", name: "现金", kind: .cash)]
        let s = V3State(snapshotOf: ledger, today: day, writable: true)
        s.author = "测试"
        s.chatClock = { self.at(3, 0) }
        let reply = try XCTUnwrap(say(s, "晚饭 8 现金"))
        let original = try XCTUnwrap(s.real?.transactions.last)
        let originalChange = try XCTUnwrap(s.real?.changes.last?.id)
        XCTAssertTrue(s.moveChatCardToToday(reply.id))
        let moved = try XCTUnwrap(s.real?.transactions.last)
        XCTAssertEqual(moved.id, original.id)
        XCTAssertEqual(moved.note, original.note)
        XCTAssertEqual(moved.date, day)
        XCTAssertEqual(s.real?.changes.last?.kind, .edit)
        XCTAssertEqual(s.real?.changes.first { $0.id == originalChange }?.undone, false)
        XCTAssertTrue(s.undoChatCard(reply.id))
        XCTAssertEqual(s.real?.transactions.last, original)
    }

    func testDateEditSaveFailureLeavesTheOriginalEntryAndCard() throws {
        struct FailingDateEditStore: LedgerStore {
            let base: InMemoryLedgerStore
            func load() throws -> Ledger { try base.load() }
            func save(_ ledger: Ledger) throws {
                if ledger.changes.last?.kind == .edit { throw TrialError("演示保存失败") }
                try base.save(ledger)
            }
        }
        let today = LocalDate(year: 2026, month: 11, day: 18)
        var ledger = Ledger.fresh
        ledger.accounts = [.init(id: "cash", name: "现金", kind: .cash)]
        let model = LedgerModel(store: FailingDateEditStore(base: InMemoryLedgerStore(ledger)))
        let s = V3State(model: model, today: today)
        s.author = "测试"
        s.chatClock = { self.at(3, 0) }
        let reply = try XCTUnwrap(say(s, "晚饭 8 现金"))
        let before = model.ledger
        XCTAssertFalse(s.moveChatCardToToday(reply.id))
        XCTAssertEqual(model.ledger, before)
        XCTAssertEqual(s.chat.last?.confirm, reply.confirm)
    }

    func testVagueQuestionWithoutContextGoesToTheAI() {
        let s = cashOnlyState()
        XCTAssertNil(say(s, "?"))
        XCTAssertNil(say(s, "这个月还能花多少"))
        XCTAssertNil(say(s, "如果晚饭花了 23.6，这个月还够吗？"))
        XCTAssertTrue(s.book.entries.isEmpty)
    }

    func testChatDuplicateIsSkippedUntilRecordAnyway() throws {
        let s = cashOnlyState()
        s.chatClock = { self.at(13, 0) }
        guard case .recorded = try XCTUnwrap(say(s, "午饭 12,5")).confirm else { return XCTFail() }
        let skip = try XCTUnwrap(say(s, "午饭 12,5"))
        XCTAssertTrue(skip.text.hasPrefix("像是重复：今天已有"), skip.text)
        XCTAssertTrue(skip.text.contains("跳过了"))
        guard case .choices(let choices) = skip.confirm else { return XCTFail() }
        XCTAssertEqual(choices, ["还是记上"])
        XCTAssertEqual(s.book.entries.count, 1)
        guard case .recorded = try XCTUnwrap(say(s, "还是记上")).confirm else { return XCTFail("还是记上：照记") }
        XCTAssertEqual(s.book.entries.count, 2)
        XCTAssertNil(s.chatPending)
    }

    func testChatEditAndUndoOnTheRealLedger() throws {
        let day = LocalDate(year: 2026, month: 11, day: 18)
        let ledger = DemoData.make(endingOn: day)
        let s = V3State(snapshotOf: ledger, today: day, writable: true)
        s.author = "小满"
        s.chatClock = { self.at(20, 0) }
        let n = ledger.transactions.count

        // 编造的账本有几个能付钱的账户：先问，点一个就记
        let ask = try XCTUnwrap(say(s, "晚饭 20"))
        guard case .choices(let choices) = ask.confirm, let account = choices.first else { return XCTFail("应先问账户") }
        XCTAssertLessThanOrEqual(choices.count, 4)
        _ = say(s, "不存在的账户")
        XCTAssertNotNil(s.chatPending)
        XCTAssertEqual(s.real?.transactions.count, n)
        let done = try XCTUnwrap(say(s, account))
        guard case .recorded(let card) = done.confirm else { return XCTFail() }
        XCTAssertEqual(card.status, "已入账 · \(account)")
        XCTAssertEqual(s.real?.transactions.count, n + 1)
        let tx = try XCTUnwrap(s.real?.transactions.last)
        XCTAssertEqual(tx.amount, -eur("20"))
        XCTAssertEqual(tx.note, "晚饭 20")
        XCTAssertEqual(tx.date, day)
        XCTAssertEqual(s.real?.changes.last?.author, "小满")
        XCTAssertEqual(s.lastRecorded?.entryID, tx.id)

        // 「刚才那笔改成 15」
        let edit = try XCTUnwrap(say(s, "刚才那笔改成 15"))
        XCTAssertTrue(edit.text.hasPrefix("改好了 · 晚饭 \(eur("15").v3)"), edit.text)
        XCTAssertEqual(s.real?.transactions.count, n + 1)
        XCTAssertEqual(s.real?.transactions.first { $0.id == s.lastRecorded?.entryID }?.amount, -eur("15"))

        // 「撤销」：撤掉刚才那一步（改金额）
        let undo = try XCTUnwrap(say(s, "撤销"))
        XCTAssertTrue(undo.text.hasPrefix("撤销了"), undo.text)
        XCTAssertEqual(s.lastRecorded?.entryID, tx.id)
        XCTAssertEqual(s.real?.transactions.first { $0.id == tx.id }?.amount, -eur("20"))
        let secondEdit = try XCTUnwrap(say(s, "刚才那笔改成 16"))
        XCTAssertEqual(s.real?.transactions.first { $0.id == tx.id }?.amount, -eur("16"))
        XCTAssertTrue(s.undoChatCard(secondEdit.id))
        XCTAssertEqual(s.lastRecorded?.entryID, tx.id)
        XCTAssertEqual(s.real?.transactions.first { $0.id == tx.id }?.amount, -eur("20"))
        XCTAssertEqual(s.chat.first { $0.id == edit.id }?.done, "撤销了")

        _ = say(s, "刚才那笔改成 18")
        s.undo()
        XCTAssertEqual(s.lastRecorded?.draft.phrase.amount, eur("20"))
        XCTAssertEqual(s.lastRecorded?.changeID, card.changeID)

        // 入账卡上的「撤销」：这一笔也撤掉
        XCTAssertTrue(s.undoChatCard(done.id))
        XCTAssertEqual(s.real?.transactions.count, n)
        XCTAssertFalse(s.undoChatCard(done.id), "撤过的卡不能再撤")
        XCTAssertEqual(try XCTUnwrap(say(s, "撤销")).text, "这段对话里还没有可以撤销的入账。")
    }

    func testChatUsesExistingCategoriesAndPreservesTheItemName() throws {
        let day = LocalDate(year: 2026, month: 11, day: 18)
        var ledger = Ledger.fresh
        ledger.accounts = [.init(id: "cash", name: "现金", kind: .cash)]
        try ledger.addCategory("餐饮", income: false, author: "测试")
        try ledger.addCategory("咖啡", income: false, author: "测试")
        let s = V3State(snapshotOf: ledger, today: day, writable: true)
        s.author = "测试"
        s.chatClock = { self.at(20, 0) }
        for (text, item, category) in [
            ("午饭 12,5 现金", "午饭", "餐饮"),
            ("晚饭 20 现金", "晚饭", "餐饮"),
            ("咖啡 3 现金", "咖啡", "咖啡"),
            ("帮我记一笔陶艺 7", "陶艺", nil)
        ] as [(String, String, String?)] {
            let reply = try XCTUnwrap(say(s, text))
            guard case .recorded(let card) = reply.confirm else { return XCTFail(reply.text) }
            XCTAssertEqual(card.category, category ?? "还没分")
            let tx = try XCTUnwrap(s.real?.transactions.last)
            XCTAssertEqual(tx.description, item)
            XCTAssertEqual(tx.category, category)
        }
        XCTAssertEqual(s.book.spendByCategory.first { $0.name == "餐饮" }?.amount, eur("32,50"))
    }

    func testBuiltInAnswersMonthlySpendCategoryAndBalanceInMessageLanguage() throws {
        let day = LocalDate(year: 2026, month: 11, day: 18)
        var ledger = Ledger.fresh
        ledger.accounts = [.init(id: "cash", name: "现金", kind: .cash)]
        try ledger.setOpeningBalance(accountID: "cash", amount: eur("100"), date: day.adding(days: -30), author: "测试")
        for (date, amount, category) in [(day.adding(days: -30), "-17", "餐饮"), (day, "-12,5", "餐饮"), (day, "2,5", "餐饮"), (day, "-6", "交通")] {
            try ledger.addTransaction(.init(date: date, amount: eur(amount), description: "示例", accountID: "cash", bookID: "personal", category: category), author: "测试")
        }
        let s = V3State(snapshotOf: ledger, today: day, writable: true)
        s.chatClock = { self.at(20, 0) }
        s.chooseChatProvider(nil, builtIn: true)
        for (message, languageMarker, amount) in [
            ("How much did I spend this month?", "spent", "16"),
            ("¿Cuánto gasté este mes?", "gastado", "16"),
            ("这个月花了多少", "花", "16"),
            ("What did I spend on dining this month?", "dining", "10"),
            ("¿Cuánto gasté en comida este mes?", "comida", "10"),
            ("这个月餐饮花了多少", "餐饮", "10"),
            ("What is my balance?", "balance", "67"),
            ("¿Cuál es mi saldo?", "saldo", "67"),
            ("现金余额多少", "现金", "67"),
        ] {
            let reply = say(s, message)?.text ?? ""
            XCTAssertTrue(reply.lowercased().contains(languageMarker), message)
            XCTAssertTrue(reply.contains(eur(amount).formatted), message)
        }
        XCTAssertEqual(s.real, ledger)
    }

    func testBalanceNamesAnUnknownTargetAndAnswersEveryKnownTarget() throws {
        let s = cashOnlyState()
        s.patch {
            $0.accounts += [
                .init(emoji: "💳", name: "Daily Card", note: "", balance: self.eur("27"), kind: .own),
                .init(emoji: "💳", name: "Travel Card", note: "", balance: self.eur("46"), kind: .own),
                .init(emoji: "💳", name: "Meals and Trips", note: "", balance: self.eur("58"), kind: .own),
            ]
        }
        s.chooseChatProvider(nil, builtIn: true)
        let unknown = try XCTUnwrap(say(s, "What is the balance of Moon Bank?"))
        XCTAssertTrue(unknown.text.contains("Couldn’t find the account “Moon Bank”."))
        XCTAssertTrue(unknown.text.contains("Daily Card"))
        XCTAssertTrue(unknown.text.contains("Travel Card"))
        XCTAssertFalse(unknown.text.contains(eur("573").formatted))
        for question in ["What are the balances of Daily Card and Travel Card?", "¿Cuál es el saldo de Daily Card y Travel Card?",
                         "Daily Card 和 Travel Card 的余额是多少"] {
            let answer = try XCTUnwrap(say(s, question)).text
            XCTAssertTrue(answer.contains(eur("27").formatted), answer)
            XCTAssertTrue(answer.contains(eur("46").formatted), answer)
        }
        let withConjunction = try XCTUnwrap(say(s, "Balances of Meals and Trips and Daily Card?"))
        XCTAssertTrue(withConjunction.text.contains(eur("58").formatted))
        XCTAssertTrue(withConjunction.text.contains(eur("27").formatted))
    }

    func testCLIPendingAccountCanBeAnsweredAfterSwitchingToAnyBackend() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = JSONFileLedgerStore(url: folder.appendingPathComponent("fixture.json"))
        var ledger = Ledger.fresh
        ledger.accounts = [.init(id: "cash", name: "Cash", kind: .cash), .init(id: "card", name: "Card", kind: .bank)]
        try store.save(ledger)
        let model = LedgerModel(store: store)
        let state = V3State(model: model)
        state.chatChoices.engine = .codex
        state.availableChatEngines = [.codex]
        state.keyStore = MemorySecretStore()
        XCTAssertTrue(state.saveAPIKey("sk-fixture-openrouter", provider: .openrouter))
        let cli = folder.appendingPathComponent("codex-fixture")
        try "#!/bin/sh\nprintf 'Which account? [[xiaxia:account:expense]]\n'\n".write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        let sentAt = at(12, 0)
        state.chatClock = { sentAt }
        for (question, builtIn) in [("Dry cleaning 18", true), ("Tailoring 22", false)] {
            state.chatChoices.engine = .codex
            let first = await state.answerWithCLI(question, engine: .codex, history: [], sentAt: sentAt,
                                                  executable: cli.path, fin: "/fixture/fin", workingDirectory: folder)
            XCTAssertEqual(first.first?.text, "Which account?")
            XCTAssertNotNil(state.chatPending)
            state.chatChoices.engine = nil
            state.chatChoices.useBuiltIn = builtIn
            XCTAssertEqual(state.chatUsesBuiltIn, builtIn)
            XCTAssertNotNil(say(state, "Cash"))
            XCTAssertNil(state.chatPending)
        }
        let saved = try store.load()
        XCTAssertEqual(saved.transactions.map(\.amount), [-eur("18"), -eur("22")])
        XCTAssertEqual(saved.transactions.map(\.accountID), ["cash", "cash"])
        XCTAssertEqual(saved.transactions.map(\.date), [LocalDate(sentAt), LocalDate(sentAt)])
        XCTAssertEqual(saved.transactions.map(\.note), ["Dry cleaning 18", "Tailoring 22"])
    }


    func testCLIAccountFollowUpPreservesIncomeAndTransferDirections() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = JSONFileLedgerStore(url: folder.appendingPathComponent("fixture.json"))
        var ledger = Ledger.fresh
        ledger.accounts = [.init(id: "cash", name: "Cash", kind: .cash), .init(id: "savings", name: "Savings", kind: .savings)]
        try store.save(ledger)
        let model = LedgerModel(store: store)
        let sentAt = at(12, 0)
        let state = V3State(model: model, today: LocalDate(sentAt))
        state.chatClock = { sentAt }

        let cli = folder.appendingPathComponent("codex-fixture")
        try #"""
            #!/bin/sh
            case "$*" in
              *'Sold my old bike'*'[[xiaxia:account:income]]'*) marker='[[xiaxia:account:income]]' ;;
              *'Moved 35'*'[[xiaxia:account:income]]'*) marker='[[xiaxia:account:transfer]]' ;;
              *'Moved 22'*'[[xiaxia:account:income]]'*) marker='[[xiaxia:account:transfer]]' ;;
              *) marker='[[xiaxia:account]]' ;;
            esac
            printf 'Which account? %s\n' "$marker"
            """#.write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        for question in ["Sold my old bike for 80", "Moved 35 to Savings"] {
            _ = await state.answerWithCLI(question, engine: .codex, history: [], sentAt: sentAt,
                                          executable: cli.path, fin: "/fixture/fin", workingDirectory: folder)
            XCTAssertNotNil(state.chatPending)
            _ = say(state, "Cash")
            XCTAssertNil(state.chatPending)
        }
        let saved = try store.load()
        XCTAssertEqual(saved.transactions.filter { $0.accountID == "cash" }.map(\.amount), [eur("80"), -eur("35")])
        XCTAssertEqual(saved.transactions.first { $0.accountID == "savings" }?.amount, eur("35"))
        XCTAssertFalse(try XCTUnwrap(saved.transactions.first).isTransfer)
        XCTAssertTrue(saved.transactions.last?.isTransfer == true)

        let ask = await state.answerWithCLI("Bike 40", engine: .codex, history: [], sentAt: sentAt,
                                            executable: cli.path, fin: "/fixture/fin", workingDirectory: folder)
        XCTAssertTrue(ask.first?.text.localizedCaseInsensitiveContains("expense") == true)
        XCTAssertTrue(ask.first?.text.localizedCaseInsensitiveContains("account") == true)
        _ = say(state, "Cash")
        XCTAssertEqual(try store.load().transactions.count, saved.transactions.count)
        XCTAssertNotNil(state.chatPending)
        _ = say(state, "income")
        XCTAssertEqual(try store.load().transactions.last?.amount, eur("40"))

        _ = await state.answerWithCLI("Moved 22", engine: .codex, history: [], sentAt: sentAt,
                                      executable: cli.path, fin: "/fixture/fin", workingDirectory: folder)
        _ = say(state, "Cash")
        XCTAssertNotNil(state.chatPending)
        XCTAssertEqual(try store.load().transactions.count, 4)
        _ = say(state, "Savings")
        XCTAssertEqual(try store.load().transactions.last?.amount, eur("22"))
        XCTAssertNil(state.chatPending)
    }

    func testCLIDuplicateConfirmationWritesTheExactBlockedDraftOnce() async throws {
        try await checkCLIDuplicate(currency: "EUR", recurring: false)
    }

    func testCLIDuplicateConfirmationPreservesRecurringRule() async throws {
        try await checkCLIDuplicate(currency: "EUR", recurring: true)
    }

    func testCLIForeignCurrencyDuplicateAndEntryCardsShowBothAmounts() async throws {
        try await checkCLIDuplicate(currency: "USD", recurring: false)
    }

    private func checkCLIDuplicate(currency: String, recurring: Bool) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = JSONFileLedgerStore(url: folder.appendingPathComponent("fixture.json"))
        let sentAt = at(12, 0)
        let date = LocalDate(sentAt)
        var ledger = Ledger.fresh
        ledger.accounts = [.init(id: "cash", name: "Cash", kind: .cash, currency: currency)]
        ledger.currency.rates = ["USD": [.init(date: date, perEUR: 1.25)]]
        ledger.transactions = [.init(date: date, amount: -eur("18"), description: "Dry cleaning", accountID: "cash", bookID: "personal")]
        try store.save(ledger)
        let model = LedgerModel(store: store)
        let state = V3State(model: model, today: date)
        state.chatClock = { sentAt }
        let fin = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("fin")
        let cli = folder.appendingPathComponent("codex-fixture")
        let script = #"""
            #!/bin/sh
            export XIAXIA_SELFTEST=1
            for arg do
              case "$arg" in
                mcp_servers.xiaxia-ledger.args=*)
                  guard_file=$(printf '%s' "$arg" | sed -n 's/.*"--chat-guard","\([^"]*\)".*/\1/p')
                  ;;
              esac
            done
            __FIN__ mcp --ledger "$XIAXIA_LEDGER_PATH" --chat-guard "$guard_file" <<'JSON' > "$PWD/reply.json"
            {"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"add_transaction","arguments":{"amount":"-18","description":"Dry cleaning","date":"__DAY__","account":"cash","book":"personal","note":"Fixture note","tags":["fixture"]__OPTIONS__}}}
            JSON
            printf 'Looks like a duplicate. Record anyway?\n'
            """#.replacingOccurrences(of: "__FIN__", with: "\"\(fin.path)\"")
                .replacingOccurrences(of: "__DAY__", with: date.description)
                .replacingOccurrences(of: "__OPTIONS__", with: recurring ? #","repeat":"monthly","until":"2027-11-18""# : "")
        try script.write(to: cli, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        let first = await state.answerWithCLI("Dry cleaning 18 Cash", engine: .codex, history: [], sentAt: sentAt,
                                              executable: cli.path, fin: fin.path, workingDirectory: folder)
        let duplicate = try XCTUnwrap(first.first(where: \.isDuplicatePrompt))
        if currency == "USD" {
            for part in ["18,00 US$", "14,40 €"] { XCTAssertTrue(duplicate.text.contains(part), duplicate.text) }
            XCTAssertFalse(duplicate.text.contains("18,00 €"), duplicate.text)
        }
        XCTAssertTrue(try store.load().recurring.isEmpty)
        XCTAssertEqual(try store.load().transactions.count, 1)
        XCTAssertNotNil(state.chatPending)
        let recorded = try XCTUnwrap(say(state, "还是记上"))
        if currency == "USD" {
            for part in ["18,00 US$", "14,40 €"] { XCTAssertTrue(recorded.text.contains(part), recorded.text) }
            XCTAssertFalse(recorded.text.contains("18,00 €"), recorded.text)
            let run = UUID()
            var reported = try store.load()
            _ = try reported.addTransaction(.init(date: date, amount: -eur("18"), description: "Fixture foreign entry",
                                                   accountID: "cash", bookID: "personal"),
                                            author: ChatRunner.runAuthor(.codex, runID: run))
            let card = try XCTUnwrap(state.acceptCLIWrites(engine: .codex, runID: run, ledger: reported, question: "Fixture 18").first)
            for part in ["18,00 US$", "14,40 €"] { XCTAssertTrue(card.text.contains(part), card.text) }
        }
        _ = say(state, "还是记上")
        let saved = try store.load()
        XCTAssertEqual(saved.transactions.count, 2)
        let entry = try XCTUnwrap(saved.transactions.last)
        XCTAssertEqual(entry.amount, -eur("18"))
        XCTAssertEqual(entry.accountID, "cash")
        XCTAssertEqual(entry.bookID, "personal")
        XCTAssertEqual(entry.date, date)
        XCTAssertEqual(entry.note, "Fixture note")
        XCTAssertEqual(entry.tags, ["fixture"])
        if currency == "EUR" { XCTAssertEqual(state.lastRecorded?.entryID, entry.id) }
        XCTAssertNil(state.chatPending)
        if recurring {
            let rule = try XCTUnwrap(saved.recurring.first)
            XCTAssertEqual(saved.recurring.count, 1)
            XCTAssertEqual(rule.template, entry)
            XCTAssertEqual(rule.frequency, .monthly)
            XCTAssertEqual(rule.until, LocalDate("2027-11-18"))
            XCTAssertEqual(rule.nextDate, LocalDate("2026-12-18"))
            _ = say(state, "撤销")
            XCTAssertEqual(try store.load().transactions.count, 1)
            XCTAssertTrue(try store.load().recurring.isEmpty)
        }
    }

    func testUnattributedHermesEntryDoesNotLeaveAnOlderUndoTarget() throws {
        let day = LocalDate(at(12, 0))
        var ledger = Ledger.fresh
        ledger.accounts = [.init(id: "cash", name: "现金", kind: .cash)]
        let state = V3State(snapshotOf: ledger, today: day, writable: true)
        state.chatClock = { self.at(12, 0) }
        _ = say(state, "午饭 7 现金")
        let old = try XCTUnwrap(state.lastRecorded?.entryID)
        var after = try XCTUnwrap(state.real)
        let before = Set(after.changes.map(\.id))
        let other = Transaction(date: day, amount: -eur("17"), description: "fixture", accountID: "cash", bookID: "personal")
        _ = try after.addTransaction(other, author: "hermes-agent")
        let cards = state.acceptCLIWrites(engine: .hermes, runID: UUID(), ledger: after, question: "记账", before: before)
        XCTAssertNil(state.lastRecorded)
        let card = try XCTUnwrap(cards.first)
        guard case .recorded(let saved) = card.confirm else { return XCTFail() }
        XCTAssertNil(saved.changeID)
        XCTAssertEqual(saved.status, "Hermes 记的，在流水里改")
        _ = say(state, "撤销")
        XCTAssertTrue(state.real?.transactions.contains { $0.id == old } == true)
    }

    func testCLINonEntryWritesDoNotReplaceTheLastRecordedEntry() throws {
        let day = LocalDate(year: 2026, month: 11, day: 18)
        var ledger = Ledger.fresh
        ledger.accounts = [.init(id: "cash", name: "现金", kind: .cash)]
        let s = V3State(snapshotOf: ledger, today: day, writable: true)
        s.author = "测试"
        s.chatClock = { self.at(12, 0) }
        _ = say(s, "午饭 7 现金")
        let last = try XCTUnwrap(s.lastRecorded)
        let run = UUID()
        let author = ChatRunner.runAuthor(.codex, runID: run)
        var resulting = try XCTUnwrap(s.real)
        _ = try resulting.addCategory("自订分类", income: false, author: author)
        let cards = s.acceptCLIWrites(engine: .codex, runID: run, ledger: resulting, question: "新增分类自订分类")
        XCTAssertEqual(cards.count, 1)
        XCTAssertEqual(s.lastRecorded, last)
        XCTAssertNotNil(say(s, "刚才那笔改成 8"))
        XCTAssertEqual(s.real?.transactions.first { $0.id == last.entryID }?.amount, -eur("8"))
    }

    func testCLIChangesBecomeUndoableCards() {
        let s = cashOnlyState()
        let r = ChangeRecord(kind: .add, summary: "记了一笔 · 咖啡 2,00 €", transactionIDs: [], author: "Codex", createdAt: Date())
        var undone = ChangeRecord(kind: .add, summary: "撤掉的", transactionIDs: [], author: "Codex", createdAt: Date())
        undone.undone = true
        let cards = s.chatCards(for: [r, undone])
        XCTAssertEqual(cards.count, 1)
        XCTAssertEqual(cards[0].text, r.summary)
        guard case .recorded(let card) = cards[0].confirm else { return XCTFail() }
        XCTAssertEqual(card.changeID, r.id)
        XCTAssertEqual(card.status, "已写入 · Codex")
    }

    func testCLIEditAndUndoTargetOnlyTheCurrentRun() throws {
        let today = LocalDate(year: 2026, month: 11, day: 18)
        let model = LedgerModel(store: InMemoryLedgerStore())
        try model.edit(quiet: true) { ledger in
            try ledger.createAccount(.init(id: "demo", name: "现金", kind: .cash), author: "测试")
        }
        let s = V3State(model: model, today: today)
        s.author = "测试"
        s.chatClock = { self.at(12, 0) }
        guard case .recorded = say(s, "午饭 7 现金")?.confirm else { return XCTFail() }
        let old = try XCTUnwrap(s.lastRecorded?.entryID)
        let run = UUID()
        let ours = ChatRunner.runAuthor(.codex, runID: run)
        let elsewhere = ChatRunner.runAuthor(.codex, runID: UUID())
        let actual = Transaction(date: today, amount: -eur("9"), description: "示例 CLI", accountID: "demo", bookID: "personal")
        let unrelated = Transaction(date: today, amount: -eur("11"), description: "示例外部", accountID: "demo", bookID: "personal")
        let wrote = try model.edit(quiet: true) { try $0.addTransaction(actual, author: ours) }
        _ = try model.edit(quiet: true) { try $0.addTransaction(unrelated, author: elsewhere) }
        s.refreshFromModel()
        let cards = s.acceptCLIWrites(engine: .codex, runID: run, ledger: model.ledger, question: "记录示例 CLI 9")
        XCTAssertEqual(cards.count, 1)
        XCTAssertEqual(s.lastRecorded?.changeID, wrote.id)
        XCTAssertEqual(s.lastRecorded?.entryID, actual.id)
        XCTAssertNotNil(say(s, "刚才那笔改成 15"))
        XCTAssertEqual(model.ledger.transactions.first { $0.id == actual.id }?.amount, -eur("15"))
        XCTAssertEqual(model.ledger.transactions.first { $0.id == old }?.amount, -eur("7"))
        XCTAssertNotNil(say(s, "撤销"))
        XCTAssertEqual(model.ledger.transactions.first { $0.id == actual.id }?.amount, -eur("9"))
        XCTAssertEqual(model.ledger.transactions.first { $0.id == unrelated.id }?.amount, -eur("11"))
    }

    func testRealLedgerWritesGoThroughChangeRecords() {
        let day = LocalDate(year: 2026, month: 11, day: 18)
        let real = DemoData.make(endingOn: day)
        let s = V3State(snapshotOf: real, today: day, writable: true)
        s.author = "小满"
        let n = real.transactions.count, changes = real.changes.count
        let acc = s.book.accounts(for: .pay, side: .life).first { $0.kind == .own }!.name
        let before = s.book.account(acc)!.balance
        // 记一笔：正式账本多一笔流水 + 一条写明作者的改动记录；界面上的余额跟着变
        XCTAssertTrue(s.change("记好了") { try $0.record(name: "餐饮", emoji: "🥗", amount: self.eur("12,50"), account: acc, place: "La Tasca", daysAgo: 1) })
        XCTAssertEqual(s.real?.transactions.count, n + 1)
        let tx = s.real!.transactions.last!
        XCTAssertEqual(tx.amount, -eur("12,50")); XCTAssertEqual(tx.category, "餐饮"); XCTAssertEqual(tx.description, "La Tasca")
        XCTAssertEqual(tx.date, LocalDate(year: 2026, month: 11, day: 17), "昨天记的落在昨天")
        XCTAssertEqual(s.real?.changes.count, changes + 1)
        XCTAssertEqual(s.real?.changes.last?.author, "小满")
        XCTAssertEqual(s.book.account(acc)?.balance, before - eur("12,50"))
        XCTAssertTrue(s.book.entries.contains { $0.id == tx.id })
        // 改分类、改金额：都是正式账本自己的改法
        XCTAssertTrue(s.change("归好了") { try $0.recategorize(entry: tx.id, emoji: "🛒", name: "超市", always: false) })
        XCTAssertEqual(s.real?.transactions.first { $0.id == tx.id }?.category, "超市")
        XCTAssertTrue(s.change("改好了") { try $0.setAmount(entry: tx.id, to: self.eur("15")) })
        XCTAssertEqual(s.real?.transactions.first { $0.id == tx.id }?.amount, -eur("15"))
        XCTAssertEqual(s.book.account(acc)?.balance, before - eur("15"))
        // 撤销：一步一步退回去
        s.undo(); XCTAssertEqual(s.real?.transactions.first { $0.id == tx.id }?.amount, -eur("12,50"))
        s.undo(); XCTAssertEqual(s.real?.transactions.first { $0.id == tx.id }?.category, "餐饮")
        // 删，再撤销
        XCTAssertTrue(s.change("删掉了") { _ = try $0.delete(entry: tx.id) })
        XCTAssertEqual(s.real?.transactions.count, n)
        s.undo(); XCTAssertEqual(s.real?.transactions.count, n + 1)
        s.undo(); XCTAssertEqual(s.real?.transactions.count, n, "记的那一笔也撤掉了")
        XCTAssertEqual(s.book.account(acc)?.balance, before)
        // 还没接的（目标、订阅、转账…）：拒绝，正式账本一个字不动
        let snapshot = s.real
        XCTAssertFalse(s.change("改") { $0.todayDay += 1 })
        XCTAssertTrue(s.toast?.text.contains("还没接上") ?? false)
        XCTAssertEqual(s.real, snapshot)
        // 没写记账人：不让写
        s.author = "  "
        XCTAssertFalse(s.change("记") { try $0.record(name: "餐饮", emoji: "🥗", amount: self.eur("5"), account: acc) })
        XCTAssertEqual(s.real, snapshot)
    }

    // MARK: 检查报告里的数（每个数只有一处算法，记一笔后一起变）

    /// 这个月花掉 = 固定要付的 + 平时花的 = 圆环各段加起来。任何时候都得成立。
    private func assertSpendingAgrees(_ s: V3State, _ note: String, line: UInt = #line) {
        XCTAssertEqual(s.book.spendSliceTotal, s.book.month.spentTotal, "花销页：大数和圆环、分类对不上 · \(note)", line: line)
        XCTAssertEqual(s.monthData.spentTotal, s.book.month.spentTotal, "按月取的数和总览的不是一个 · \(note)", line: line)
        XCTAssertEqual(s.monthData.sliceTotal, s.monthData.spentTotal, line: line)
        XCTAssertEqual(s.book.month.left, s.book.month.income - s.book.month.spentTotal - s.book.month.forGoals, line: line)
    }

    func testSpendingPageAgreesWithItselfAfterEveryChange() {
        let s = V3State()
        assertSpendingAgrees(s, "一开始")
        let total = s.book.month.spentTotal, left = s.book.month.left
        // 记两笔：大数、圆环、那一类都跟着变
        XCTAssertTrue(s.change("记") { try $0.record(name: "餐饮", emoji: "🥗", amount: self.eur("100"), account: "日常卡", place: "Bar Luna") })
        XCTAssertTrue(s.change("记") { try $0.record(name: "宠物", emoji: "🐾", amount: self.eur("650"), account: "日常卡", place: "宠物医院") })
        XCTAssertEqual(s.book.month.spentTotal, total + eur("750"))
        XCTAssertEqual(s.book.month.left, left - eur("750"))
        XCTAssertEqual(s.book.spendSlices().first { $0.name == "餐饮" }?.amount, eur("168,40"))
        XCTAssertEqual(s.book.spendSlices().first { $0.name == "宠物" }?.amount, eur("650"), "新的一类自己出现在圆环里")
        assertSpendingAgrees(s, "记两笔后")
        // 删一笔原来就有的超市：圆环也少
        let market = s.book.entries.first { $0.name == "超市" && $0.daysAgo == 0 }!
        XCTAssertTrue(s.change("删") { _ = try $0.delete(entry: market.id) })
        XCTAssertEqual(s.book.spendSlices().first { $0.name == "超市" }?.amount, eur("142,19") + market.amount)
        assertSpendingAgrees(s, "删一笔后")
        // 改分类、改金额、撤销
        let bar = s.book.entries.first { $0.place == "Bar Luna" }!
        XCTAssertTrue(s.change("改") { try $0.recategorize(entry: bar.id, emoji: "☕", name: "咖啡", always: false) })
        XCTAssertEqual(s.book.spendSlices().first { $0.name == "餐饮" }?.amount, eur("68,40"))
        assertSpendingAgrees(s, "改分类后")
        XCTAssertTrue(s.change("改") { try $0.setAmount(entry: bar.id, to: self.eur("40")) })
        assertSpendingAgrees(s, "改金额后")
        s.undo(); s.undo(); s.undo(); s.undo(); s.undo()
        XCTAssertEqual(s.book.month.spentTotal, total)
        assertSpendingAgrees(s, "全撤销后")
        // 记到上个月的那一笔：不算进这个月
        XCTAssertTrue(s.change("记") { try $0.record(name: "餐饮", emoji: "🥗", amount: self.eur("30"), account: "日常卡", daysAgo: 25) })
        XCTAssertEqual(s.book.month.spentTotal, total)
        assertSpendingAgrees(s, "记到上个月后")
        // 过去的月份：总数和分类也对得上
        for k in s.book.months { XCTAssertEqual(s.book.monthData(k).sliceTotal, s.book.monthData(k).spentTotal, "\(k.month) 月") }
    }

    func testFixedCostsAreNotChargedTwice() {
        let s = V3State()
        let left = s.book.month.left, total = s.book.month.spentTotal
        XCTAssertEqual(s.book.fixedPlan.values.reduce(.zero, +), s.book.month.fixed, "固定要付的 892 就是这几样加起来")
        // 手记房租 650：固定开销里已经算过，「还能随便花」不动；账户里的钱照样少
        let card = s.book.account("日常卡")!.balance
        XCTAssertTrue(s.change("记") { try $0.record(name: "房租", emoji: "🏠", amount: self.eur("650"), account: "日常卡") })
        XCTAssertEqual(s.book.month.left, left, "不扣第二遍")
        XCTAssertEqual(s.book.month.spentTotal, total)
        XCTAssertEqual(s.book.account("日常卡")?.balance, card - eur("650"))
        XCTAssertEqual(s.book.fixedPaid["房租"], eur("650"))
        assertSpendingAgrees(s, "手记房租后")
        // 房租涨了，再交 50：多出来的才算平时花的
        XCTAssertTrue(s.change("记") { try $0.record(name: "房租", emoji: "🏠", amount: self.eur("50"), account: "日常卡") })
        XCTAssertEqual(s.book.month.left, left - eur("50"))
        assertSpendingAgrees(s, "多交 50 后")
        // 订阅同理：计划 42，记 9,99 不动；删掉房租那笔，也不会多退
        XCTAssertTrue(s.change("记") { try $0.record(name: "订阅", emoji: "🔁", amount: self.eur("9,99"), account: "日常卡") })
        XCTAssertEqual(s.book.month.left, left - eur("50"))
        let rent = s.book.entries.first { $0.name == "房租" && $0.amount == -self.eur("650") }!
        XCTAssertTrue(s.change("删") { _ = try $0.delete(entry: rent.id) })
        XCTAssertEqual(s.book.month.left, left - eur("50"))
        XCTAssertEqual(s.book.fixedPaid["房租"], .zero)
        assertSpendingAgrees(s, "删掉房租那笔后")
    }

    func testShopNumbersHaveOneAlgorithmAndFollowTheBooks() {
        let s = V3State()
        let m = s.book.shopMonth()
        XCTAssertEqual(m.income, eur("2881")); XCTAssertEqual(m.costs, eur("1124,50")); XCTAssertEqual(m.purchases, eur("460")); XCTAssertEqual(m.loanPaid, eur("350"))
        XCTAssertEqual(m.earned, eur("1756,50"), "真正赚了 = 收的 − 开销")
        XCTAssertEqual(m.cashChange, eur("946,50"), "手里实际多了 = 真正赚了 − 进的货 − 还的贷款")
        XCTAssertEqual(m.income, s.book.shopFlowIn); XCTAssertEqual(m.out, s.book.shopFlowOut, "和流水页是同一份")
        XCTAssertEqual(s.monthData.shopIn, m.income)
        XCTAssertEqual(s.book.shopPer100.map(\.euros).reduce(0, +), 100)
        XCTAssertEqual(s.book.purchasesThisMonth.map(\.amount).reduce(.zero, +), -eur("460"), "货值页和流水是同一份：鲜花 340 + 绿植 120")
        // 一天收多少不亏：固定 1.790 + 贷款 350 + 进货 460，除以打算开门的 25 天（周日休息不算）
        XCTAssertEqual(s.book.plannedOpenDays, 25)
        XCTAssertEqual(s.book.dailyBreakEven, eur("104"))
        // 店一共欠：贷款 8.400 + 店的信用卡 180 + 赊着的 320
        XCTAssertEqual(s.book.shopOwesTotal, eur("8900")); XCTAssertEqual(s.book.shopOwesTotal, s.book.shopWorth.owes)
        XCTAssertEqual(s.book.shopDueNext, eur("850"), "贷款月供 350 + 信用卡 180 + 赊着的 320")
        let back = s.book.shopBack, months = s.book.paybackMonths()!
        // 记收 2.000、进货 900：首页、回本、体检、不亏线都跟着变
        XCTAssertTrue(s.change("记") { try $0.recordShopDay(18, channels: [.init("小店账户", self.eur("2000"))]) })
        XCTAssertTrue(s.change("进") { try $0.recordShopExpense(name: "年底备货", amount: self.eur("900"), category: "进货", account: "小店账户") })
        let n = s.book.shopMonth()
        XCTAssertEqual(n.income, eur("4881")); XCTAssertEqual(n.earned, eur("3756,50")); XCTAssertEqual(n.purchases, eur("1360"))
        XCTAssertEqual(n.cashChange, eur("2046,50"))
        XCTAssertEqual(s.book.shopBack, back + eur("2000")); XCTAssertLessThan(s.book.paybackMonths()!, months)
        XCTAssertEqual(s.book.dailyBreakEven, eur("140"), "(1.790 + 350 + 1.360) ÷ 25")
        XCTAssertEqual(s.book.shopPer100.map(\.euros).reduce(0, +), 100)
        // 记一笔开销（不是进货）：真正赚了少这么多
        XCTAssertTrue(s.change("记") { try $0.recordShopExpense(name: "修门", amount: self.eur("56,50"), category: "维修", account: "店里现金") })
        XCTAssertEqual(s.book.shopMonth().earned, eur("3700"))
        // 周日休息：一周里那天的平均是 0
        XCTAssertEqual(s.book.shopWeekdayAverages.count, 7); XCTAssertEqual(s.book.shopWeekdayAverages[6], .zero)
    }

    func testMonthComparisonsComeFromStoredMonths() {
        let s = V3State()
        XCTAssertEqual(s.book.netMoreThanLastMonth, eur("490"), "净剩 2.975,61 − 10 月底 2.485,61")
        XCTAssertEqual(s.book.spentLessThanLastMonthSameDay, eur("86"), "10 月花到 18 号是 1.249,39")
        let oct = s.book.monthData(.init(2026, 10))
        XCTAssertEqual(oct.have - oct.owe, oct.net, "月底净剩 = 有 − 欠")
        XCTAssertEqual(s.book.netChange(in: .init(2026, 10)), eur("385,41"))
        XCTAssertEqual(oct.left, eur("635,60"), "总览切到 10 月和小结用的是同一份")
        // 趋势页的两个数也是现算的
        XCTAssertEqual(s.book.projectedMonthSpend, eur("1535,39"), "已经花掉 1.163,39 + 一天 31 × 还有 12 天")
        XCTAssertEqual(s.book.upcomingTotal, eur("1490"), "房租 650 + 信用卡 640 + 手机分期 200")
        // 记一笔以后，「比上月同期」跟着变
        XCTAssertTrue(s.change("记") { try $0.record(name: "餐饮", emoji: "🥗", amount: self.eur("86"), account: "日常卡") })
        XCTAssertEqual(s.book.spentLessThanLastMonthSameDay, .zero)
        XCTAssertEqual(s.book.netMoreThanLastMonth, eur("404"))
    }

    func testRealLedgerAccountChanges() {
        let day = LocalDate(year: 2026, month: 11, day: 18)
        let real = DemoData.make(endingOn: day)
        let s = V3State(snapshotOf: real, today: day, writable: true)
        s.author = "小满"
        let have = s.book.inHand, n = real.accounts.count
        // 加一个账户（带现有的钱）：正式账本多一个账户 + 一笔期初余额；合计多这么多
        XCTAssertTrue(s.change("加") { try $0.addAccount(emoji: "💳", name: "新开的卡", note: "", balance: self.eur("300"), kind: .own) })
        XCTAssertEqual(s.real?.accounts.count, n + 1)
        let id = s.real!.accounts.last!.id
        XCTAssertEqual(s.real?.transactions.last?.flow, .opening)
        XCTAssertEqual(s.book.account("新开的卡")?.balance, eur("300"))
        XCTAssertEqual(s.book.inHand, have + eur("300"))
        XCTAssertEqual(s.real?.changes.last?.author, "小满")
        // 改名 + 改余额：账户改名，期初余额挪了差的那么多，流水一笔没多
        let txs = s.real!.transactions.count
        XCTAssertTrue(s.change("改") { try $0.editAccount("新开的卡", newName: "旅行卡", balance: self.eur("450"), secret: false) })
        XCTAssertEqual(s.real?.accounts.first { $0.id == id }?.name, "旅行卡")
        XCTAssertEqual(s.book.account("旅行卡")?.balance, eur("450"))
        XCTAssertEqual(s.real?.transactions.count, txs)
        // 置顶、换底色、换先后：记在正式账本的账户上（只加了两个字段）
        XCTAssertTrue(s.change("置顶") { try $0.setPinned("旅行卡", true) })
        XCTAssertNotNil(s.real?.accounts.first { $0.id == id }?.cardPin)
        XCTAssertTrue(s.book.pinned(on: .life).contains { $0.name == "旅行卡" })
        XCTAssertTrue(s.change("换") { try $0.setCardStyle("旅行卡", 3) })
        XCTAssertEqual(s.real?.accounts.first { $0.id == id }?.cardStyle, 3)
        XCTAssertEqual(s.book.account("旅行卡")?.cardLook, 3)
        XCTAssertTrue(s.change("排") { try $0.movePin("旅行卡", to: 0) })
        XCTAssertEqual(s.real?.accounts.first { $0.id == id }?.cardPin, 0)
        XCTAssertEqual(s.book.pinned(on: .life).first?.name, "旅行卡")
        // 存下来再读回来：字段还在；没有这两个字段的老数据照样读得出来
        let data = try! JSONEncoder().encode(s.real!.accounts.first { $0.id == id }!)
        XCTAssertEqual(try! JSONDecoder().decode(FinanceCore.Account.self, from: data).cardStyle, 3)
        let oldJSON = Data(#"{"id":"x","name":"老账户","kind":"bank"}"#.utf8)
        XCTAssertNil(try! JSONDecoder().decode(FinanceCore.Account.self, from: oldJSON).cardPin)
        // 撤销到底：账户没了，合计回到原来
        for _ in 0..<12 { s.undo() }
        XCTAssertEqual(s.real?.accounts.count, n)
        XCTAssertEqual(s.book.inHand, have)
        // 删一个还有流水的账户：正式账本自己的规矩，不让删
        let busy = s.book.accounts(for: .pay, side: .life).first { $0.kind == .own }!.name
        let before = s.real
        XCTAssertFalse(s.change("删") { $0.accounts.removeAll { $0.name == busy } })
        XCTAssertEqual(s.real, before)
    }

    func testRealLedgerGoals() throws {
        let day = LocalDate(year: 2026, month: 11, day: 18)
        var real = DemoData.make(endingOn: day)
        // 示例里目标满了：先腾一个位置，再做迁移（每个目标各一个账户）
        try real.removeGoal(real.goals.last!.id, author: "测试")
        try real.giveEveryGoalItsOwnAccount(today: day, author: "迁移")
        let s = V3State(snapshotOf: real, today: day, writable: true)
        s.author = "小满"
        XCTAssertTrue(s.book.goalAccountsAreConsistent, "迁移以后：每个目标已存 = 它那个账户的余额")
        let total = s.book.inHand
        let big = s.book.journey
        let realBig = real.goals.first { $0.name == big.name }!
        let from = s.book.accounts(for: .moveOut, side: .life).first { $0.kind == .own && $0.block == .daily && $0.balance > self.eur("100") }!.name
        // 存一笔：正式账本里是一次存钱（两笔，转进目标的账户），不算花销；总数不变
        let month = s.book.month.spentTotal
        XCTAssertTrue(s.change("存") { _ = try $0.deposit(self.eur("40"), from: from) })
        XCTAssertEqual(Plans.goals(s.real!).first { $0.id == realBig.id }?.saved, big.saved + eur("40"))
        XCTAssertEqual(s.book.journey.saved, big.saved + eur("40"))
        XCTAssertEqual(s.real?.changes.last?.kind, .goalDeposit)
        XCTAssertEqual(s.real?.changes.last?.author, "小满")
        XCTAssertEqual(s.book.inHand, total, "存一笔前后总数不变")
        XCTAssertEqual(s.book.month.spentTotal, month, "不算花销")
        XCTAssertTrue(s.book.goalAccountsAreConsistent)
        // 改名字和金额
        XCTAssertTrue(s.change("改") { try $0.editBigGoal(name: big.name + "（新）", total: big.total + self.eur("100")) })
        XCTAssertEqual(s.real?.goals.first { $0.id == realBig.id }?.target, big.total + eur("100"))
        XCTAssertEqual(s.real?.goals.first { $0.id == realBig.id }?.name, big.name + "（新）")
        // 定一个新的小目标，新开存钱罐：正式账本多一个账户、多一个带账户的目标
        let goals = s.real!.goals.count, accounts = s.real!.accounts.count
        XCTAssertTrue(s.change("加") { try $0.addSmallGoal(name: "周末看海", target: self.eur("240")) })
        XCTAssertEqual(s.real?.goals.count, goals + 1); XCTAssertEqual(s.real?.accounts.count, accounts + 1)
        XCTAssertEqual(s.real?.accounts.last?.name, "周末看海 存钱罐")
        XCTAssertEqual(s.real?.goals.last?.savingsAccountID, s.real?.accounts.last?.id)
        XCTAssertTrue(s.real!.goalsWithoutOwnAccount.isEmpty); XCTAssertTrue(s.real!.goalsSharingAnAccount.isEmpty)
        XCTAssertEqual(s.book.inHand, total)
        // 撤销：新目标和它的存钱罐一起退回去
        s.undo(); s.undo()
        XCTAssertEqual(s.real?.goals.count, goals); XCTAssertEqual(s.real?.accounts.count, accounts)
        // 换大目标：正式账本里把那个小目标钉成大目标
        if let small = s.book.smallGoals.first {
            let oldBig = s.book.journey.name
            XCTAssertTrue(s.change("换") { try $0.promoteSmallGoal(small.id) })
            XCTAssertEqual(s.real?.goals.first { $0.pinned }?.name, small.name)
            XCTAssertEqual(s.book.journey.name, small.name)
            XCTAssertTrue(s.book.smallGoals.contains { $0.name == oldBig })
            XCTAssertEqual(s.book.inHand, total)
            s.undo()
            XCTAssertEqual(s.book.journey.name, oldBig)
        }
        // 删大目标，钱放回一个账户：正式账本里是一笔转账 + 删掉目标；它的账户留着；总数不变
        let name = s.book.journey.name, saved = s.book.journey.saved, n = s.real!.goals.count, accs = s.real!.accounts.count
        let jar = s.book.bigGoalHome!.name, dest = s.book.account(from)!.balance
        XCTAssertTrue(s.change("删") { try $0.removeBigGoal(moneyTo: .account(from)) })
        XCTAssertEqual(s.real?.goals.count, n - 1)
        XCTAssertFalse(s.real!.goals.contains { $0.name == name })
        XCTAssertEqual(s.real?.accounts.count, accs, "账户只加不删")
        XCTAssertEqual(s.book.account(from)?.balance, dest + saved)
        XCTAssertEqual(s.book.account(jar)?.balance, .zero)
        XCTAssertEqual(s.book.inHand, total, "钱只是换了地方")
        // 还没接的：目标走完收起来 → 拒绝，账本不动
        let snapshot = s.real
        XCTAssertFalse(s.change("收") { $0.finishedGoals.append(.init(name: "x", total: .zero, date: "", small: true)) })
        XCTAssertTrue(s.toast?.text.contains("还没接上") ?? false)
        XCTAssertEqual(s.real, snapshot)
    }

    func testRealLedgerTransfersDebtsAndSubscriptions() throws {
        let day = LocalDate(year: 2026, month: 11, day: 18)
        let real = DemoData.make(endingOn: day)
        let s = V3State(snapshotOf: real, today: day, writable: true)
        s.author = "小满"
        let total = s.book.inHand, spent = s.book.month.spentTotal
        // 两个自己的账户之间转：正式账本里是一笔账户间转账（两笔流水，不算收支），总数不变
        let two = s.book.transferSources(.life).filter { $0.balance > self.eur("50") }.prefix(2).map(\.name)
        let a0 = s.book.account(two[0])!.balance, a1 = s.book.account(two[1])!.balance
        XCTAssertTrue(s.change("转") { try $0.move(self.eur("25"), from: two[0], to: two[1]) })
        XCTAssertEqual(s.real?.changes.last?.kind, .transfer)
        XCTAssertEqual(s.real?.changes.last?.author, "小满")
        XCTAssertEqual(s.book.account(two[0])?.balance, a0 - eur("25")); XCTAssertEqual(s.book.account(two[1])?.balance, a1 + eur("25"))
        XCTAssertEqual(s.book.inHand, total); XCTAssertEqual(s.book.month.spentTotal, spent, "转账不算花销")
        s.undo()
        XCTAssertEqual(s.book.account(two[0])?.balance, a0)
        // 还信用卡：从自己的账户转给信用卡，欠的变少
        if let card = s.book.accounts.first(where: { $0.isCreditCard && $0.side == .life && $0.balance > self.eur("20") }) {
            XCTAssertTrue(s.change("还") { try $0.repay(debt: card.name, amount: self.eur("20"), from: two[0]) })
            XCTAssertEqual(s.book.account(card.name)?.balance, card.balance - eur("20"))
            XCTAssertEqual(s.book.month.spentTotal, spent, "还信用卡不算花销")
            s.undo()
        }
        // 还借的钱：正式账本里是这笔借款的一次还款
        if let debt = Plans.debts(real, today: day).first(where: { $0.direction == .iOweThem && $0.outstanding > self.eur("10") }) {
            XCTAssertTrue(s.change("还") { try $0.repay(debt: debt.counterparty, amount: self.eur("10"), from: two[0]) })
            XCTAssertEqual(Plans.debts(s.real!, today: day).first { $0.id == debt.id }?.outstanding, debt.outstanding - eur("10"))
            XCTAssertEqual(s.real?.changes.last?.kind, .repay)
            s.undo()
        }
        // 记一笔新的欠款：正式账本多一笔借款
        let debts = s.real!.debts.count
        XCTAssertTrue(s.change("记") { try $0.addDebt(name: "阿杰", amount: self.eur("80"), owedToMe: false, note: "12 月还") })
        XCTAssertEqual(s.real?.debts.count, debts + 1)
        XCTAssertEqual(s.real?.debts.last?.counterparty, "阿杰")
        XCTAssertEqual(s.book.account("阿杰")?.balance, eur("80"))
        s.undo()
        XCTAssertEqual(s.real?.debts.count, debts)
        // 订阅：加一个、标成要退、拿掉
        let subs = s.real!.subscriptions.count
        XCTAssertTrue(s.change("加") { try $0.addSubscription(name: "读书会员", amount: self.eur("5,99"), note: "", forWork: false) })
        XCTAssertEqual(s.real?.subscriptions.count, subs + 1)
        XCTAssertEqual(s.real?.subscriptions.last?.amount, eur("5,99"))
        XCTAssertTrue(s.change("退") { try $0.setSubscription("读书会员", dropped: true) })
        XCTAssertNotNil(s.real?.subscriptions.last?.cancelledOn)
        s.undo(); s.undo()
        XCTAssertEqual(s.real?.subscriptions.count, subs)
        XCTAssertEqual(s.book.inHand, total, "一路折腾下来，手里的钱没变")
    }

    /// 固定开销接正式账本：自己加的能改、能停、能拿掉；从流水里认出来的只能拿掉（记进「不算固定开销」）。
    func testRealLedgerFixedCosts() throws {
        let day = LocalDate(year: 2026, month: 11, day: 18)
        let real = DemoData.make(endingOn: day)
        guard real.businessBook != nil else { throw XCTSkip("示例正式账本没开生意模式") }
        let s = V3State(snapshotOf: real, today: day, writable: true)
        s.author = "小满"
        let acc = s.book.shopHeld[0].name
        let rules = s.real!.recurring.count
        // 加一样：正式账本里多一条每月自动记的规则，新界面的列表里也看得到
        XCTAssertTrue(s.change("加") { try $0.addFixedCost(name: "店面保险", amount: self.eur("35"), day: 12, account: acc) })
        XCTAssertEqual(s.real?.recurring.count, rules + 1)
        XCTAssertEqual(s.book.fixedCosts.first { $0.name == "店面保险" }?.amount, eur("35"))
        func rule() -> Recurring? { s.real?.recurring.first { $0.template.description == "店面保险" } }
        // 改多少、几号
        XCTAssertTrue(s.change("改") { try $0.editFixedCost("店面保险", amount: self.eur("40"), day: 20, account: acc) })
        XCTAssertEqual(rule()?.template.amount, -eur("40")); XCTAssertEqual(rule()?.nextDate, LocalDate(year: 2026, month: 11, day: 20))
        XCTAssertEqual(s.book.fixedCosts.first { $0.name == "店面保险" }?.day, 20)
        // 停一停、接着付
        XCTAssertTrue(s.change("停") { try $0.setFixedCost("店面保险", paused: true) })
        XCTAssertEqual(rule()?.paused, true); XCTAssertEqual(s.book.fixedCosts.first { $0.name == "店面保险" }?.off, true)
        XCTAssertTrue(s.change("接着付") { try $0.setFixedCost("店面保险", paused: false) })
        XCTAssertEqual(rule()?.paused, false)
        // 拿掉，撤销一次就回来
        XCTAssertTrue(s.change("拿掉") { try $0.removeFixedCost("店面保险") })
        XCTAssertNil(rule()); XCTAssertNil(s.book.fixedCosts.first { $0.name == "店面保险" })
        s.undo()
        XCTAssertEqual(rule()?.template.amount, -eur("40"))
        XCTAssertEqual(s.real?.changes.last?.author, "小满")
        // 从流水里认出来的：改不了；拿掉 = 记进「不算固定开销」，以后不再认；能撤销
        guard let guess = s.book.fixedCosts.first(where: { $0.tag == LedgerBridge.guessedTag }) else { return }
        let keep = s.real
        XCTAssertFalse(s.change("改") { try $0.editFixedCost(guess.name, amount: guess.amount + self.eur("1")) })
        XCTAssertTrue(s.real == keep)
        XCTAssertTrue(s.change("不算") { try $0.removeFixedCost(guess.name) })
        XCTAssertEqual(s.real?.profile.notFixed?.count, (keep?.profile.notFixed?.count ?? 0) + 1)
        XCTAssertNil(s.book.fixedCosts.first { $0.name == guess.name })
        s.undo()
        XCTAssertNotNil(s.book.fixedCosts.first { $0.name == guess.name })
    }

    func testRealLedgerShopSide() throws {
        let day = LocalDate(year: 2026, month: 11, day: 18)
        var real = DemoData.make(endingOn: day)
        guard real.businessBook != nil else { throw XCTSkip("示例正式账本没开生意模式") }
        // 把今天店里已经记的收入拿掉，好试「今天还没记」的情况
        let shopBook = real.businessBook!.id
        let todays = real.transactions.filter { $0.bookID == shopBook && $0.date == day && $0.amount > .zero }.map(\.id)
        if !todays.isEmpty { try real.removeTransactions(todays, author: "测试") }
        // 10 号多一笔从银行流水导进来的收入（不是「每天记账」记的）
        let shopAccount = real.transactions.first { $0.bookID == shopBook && $0.amount > .zero }!.accountID
        try real.addTransaction(Transaction(date: LocalDate(year: 2026, month: 11, day: 10), amount: Money(cents: 45_00), description: "转账收款",
                                            accountID: shopAccount, bookID: shopBook, category: "营业收入", source: "晴空银行.csv"), author: "测试")
        let s = V3State(snapshotOf: real, today: day, writable: true)
        s.author = "小满"
        XCTAssertTrue(s.book.showBiz)
        let held = s.book.shopHeld
        XCTAssertFalse(held.isEmpty)
        let acc = held[0].name, bal = held[0].balance, n = s.real!.transactions.count
        // 记今天按渠道收了多少：正式账本里是这天的营业收入（记在生意账本、那个账户上）
        XCTAssertEqual(s.book.shopDays.first { $0.day == 18 }?.state, .missing)
        XCTAssertTrue(s.change("记") { try $0.recordShopDay(18, channels: [.init(acc, self.eur("186"))]) })
        XCTAssertEqual(s.real?.transactions.count, n + 1)
        let tx = s.real!.transactions.last!
        XCTAssertEqual(tx.amount, eur("186")); XCTAssertEqual(tx.bookID, shopBook); XCTAssertEqual(tx.date, day); XCTAssertEqual(tx.category, "营业收入")
        XCTAssertEqual(s.book.account(acc)?.balance, bal + eur("186"))
        XCTAssertEqual(s.book.shopDays.first { $0.day == 18 }?.total, eur("186"))
        XCTAssertEqual(s.real?.changes.last?.author, "小满")
        // 改已经记过的那天：旧的那笔删掉、照新的数再记，笔数不变；撤销一次就回到改之前
        XCTAssertTrue(s.change("改") { try $0.recordShopDay(18, channels: [.init(acc, self.eur("200"))]) })
        XCTAssertEqual(s.real?.transactions.count, n + 1)
        XCTAssertEqual(s.book.shopDays.first { $0.day == 18 }?.total, eur("200"))
        XCTAssertEqual(s.book.account(acc)?.balance, bal + eur("200"))
        XCTAssertEqual(s.book.shopFlow.filter { $0.day == 18 && $0.amount > .zero }.map(\.amount), [eur("200")], "那天只有一行")
        s.undo()
        XCTAssertEqual(s.real?.transactions.count, n + 1)
        XCTAssertEqual(s.book.shopDays.first { $0.day == 18 }?.total, eur("186"))
        XCTAssertEqual(s.book.account(acc)?.balance, bal + eur("186"))
        // 那天要是有别处来的收入（不是「每天记账」记的）：分不清改哪笔，拒绝，账本不动
        let keep = s.real
        XCTAssertFalse(s.change("改") { try $0.recordShopDay(10, channels: [.init(acc, self.eur("1"))]) })
        XCTAssertTrue(s.real == keep)
        // 店里的开销、进货：都是生意账本里的一笔流水
        XCTAssertTrue(s.change("记") { try $0.recordShopExpense(name: "胶带", amount: self.eur("12"), category: "包装耗材", account: acc) })
        XCTAssertEqual(s.real?.transactions.last?.bookID, shopBook); XCTAssertEqual(s.real?.transactions.last?.category, "包装耗材")
        XCTAssertTrue(s.change("进") { try $0.addPurchase(name: "花泥", amount: self.eur("20"), note: "今天", account: acc) })
        XCTAssertEqual(s.real?.transactions.last?.category, "进货")
        XCTAssertEqual(s.book.account(acc)?.balance, bal + eur("154"))
        XCTAssertEqual(s.book.month.spentTotal, LedgerBridge.snapshot(of: real, today: day).month.spentTotal, "店里的开销不算进生活的花销")
        // 从店里拿回家：正式账本的「两边转钱」
        let home = s.book.accounts(for: .receive, side: .life).first!.name
        let homeBal = s.book.account(home)!.balance
        XCTAssertTrue(s.change("转") { try $0.transferBetweenSides(self.eur("100"), toHome: true, shopAccount: acc, homeAccount: home) })
        XCTAssertEqual(s.book.account(home)?.balance, homeBal + eur("100"))
        XCTAssertEqual(s.book.account(acc)?.balance, bal + eur("54"))
        // 把今天标成休息：那天记的收入拿掉，正式账本记下这天休息；开门天数少一天；撤销一次回到原样
        let snapshot = s.real, open = s.book.shopDays.filter { $0.state == .open }.count
        XCTAssertTrue(s.change("休息") { try $0.markShopRest(18) })
        XCTAssertEqual(s.real?.isShopRest(day), true)
        XCTAssertEqual(s.book.shopDays.first { $0.day == 18 }?.state, .rest)
        XCTAssertEqual(s.book.shopDays.filter { $0.state == .open }.count, open - 1)
        XCTAssertEqual(s.real?.transactions.count, (snapshot?.transactions.count ?? 0) - 1)
        // 休息的那天又记了收入：就不算休息了
        XCTAssertTrue(s.change("记") { try $0.recordShopDay(18, channels: [.init(acc, self.eur("90"))]) })
        XCTAssertEqual(s.real?.isShopRest(day), false)
        XCTAssertEqual(s.book.shopDays.first { $0.day == 18 }?.total, eur("90"))
        s.undo(); s.undo()
        XCTAssertEqual(s.real?.isShopRest(day), false)
        XCTAssertEqual(Set(s.real?.transactions ?? []), Set(snapshot?.transactions ?? []), "流水和标休息之前一样")
        // 撤销到底
        for _ in 0..<4 { s.undo() }
        XCTAssertEqual(s.real?.transactions.count, n)
        XCTAssertEqual(s.book.account(acc)?.balance, bal)
    }

    /// 第 8 步：正式账本上，文件交给夏夏是真读真导；照片不演；没接上的设置页直说。
    func testRealLedgerImportThroughXiaAndHonestReplies() async throws {
        let model = LedgerModel.demo()
        model.author = "小满"
        let s = V3State(model: model)
        let n = model.ledger.transactions.count
        // 一份编出来的流水，放在临时文件夹里
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("xiaxia-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("晴空银行 流水.csv")
        try "Fecha;Concepto;Importe\n03/11/2026;Papeleria Nube;-7,35\n04/11/2026;Cafe Brisa;-3,10\n".write(to: url, atomically: true, encoding: .utf8)
        s.handToXia(file: url)
        try await Task.sleep(for: .seconds(0.8))
        guard case .realStatement(let name, let account, let added)? = s.chat.last?.confirm else { return XCTFail("应该回一张真流水的确认卡") }
        XCTAssertEqual(added, 2)
        XCTAssertEqual(model.ledger.transactions.count, n, "确认之前不写入")
        // 换个账户再数一遍，还是不写
        let other = s.statementAccounts.first { $0 != account }!
        XCTAssertNotNil(s.statementReply(name, account: other).confirm)
        XCTAssertEqual(model.ledger.transactions.count, n)
        // 点「导进来」：进的是 app 那本账，写明记账人，整批能撤销
        XCTAssertEqual(s.importStatement(name, account: account)?.fresh, 2)
        XCTAssertEqual(model.ledger.transactions.count, n + 2)
        XCTAssertEqual(model.ledger.changes.last?.author, "小满")
        XCTAssertTrue(s.book.entries.contains { $0.place == "Cafe Brisa" })
        XCTAssertNil(s.importStatement(name, account: account), "同一份再导：全是重复，不写")
        XCTAssertEqual(model.ledger.transactions.count, n + 2)
        s.undo()
        XCTAssertEqual(model.ledger.transactions.count, n)
        // 照片：不出示例小票那张卡，账本不动
        XCTAssertTrue(s.hand(.image(NSImage(size: .init(width: 4, height: 4)), "小票.jpg"), text: ""))
        try await Task.sleep(for: .seconds(0.6))
        XCTAssertNil(s.chat.last?.confirm)
        // 读不成字的文件：直说读不了
        XCTAssertNil(s.statementReply("对账单.pdf", account: account).confirm)
        // 没给文件：不拿示例流水来演
        let chats = s.chat.count
        s.handToXia()
        XCTAssertEqual(s.chat.count, chats + 1); XCTAssertNil(s.chat.last?.confirm)
        XCTAssertEqual(model.ledger.transactions.count, n)
    }

    func testRealLedgerMemoriesAuthorAndUnwiredSettings() throws {
        let model = LedgerModel.demo()
        model.author = "小满"
        let s = V3State(model: model)
        // 记账人是同一个
        s.author = "小晴"
        XCTAssertEqual(model.author, "小晴")
        // 记一条、彻底忘掉
        XCTAssertTrue(s.change("记下了") { try $0.remember(.topic, topic: "停车位", line: "每月 60 €") })
        XCTAssertEqual(model.ledger.changes.last?.author, "小晴")
        let memo = try XCTUnwrap(s.book.memos.first { $0.topic == "停车位" })
        XCTAssertNotNil(model.ledger.memories.first { $0.id == memo.id })
        s.forget(memo: memo.id)
        XCTAssertNil(model.ledger.memories.first { $0.id == memo.id })
        XCTAssertNil(s.book.memos.first { $0.topic == "停车位" })
        // 账本改名
        XCTAssertTrue(s.change("改好了") { try $0.renameBook(.life, to: "我的日子") })
        XCTAssertEqual(model.ledger.books.first { !$0.isBusiness }?.name, "我的日子")
        // 试用版里演的那几个动作（假连接、假删除）在正式账本上不生效，账本不动
        let before = model.ledger
        s.deleteEverything()
        s.connect("Claude 桌面版")
        XCTAssertEqual(model.ledger, before)
        // 五页设置都能开（接的是 app 的账本模型）
        for sub in [V3State.SettingsSub.ai, .business, .money, .sync, .data, .memory] { s.openSettings(sub); XCTAssertEqual(s.settingsSub, sub) }
        // 管哪边：关掉生意那一边，生意的账还在；再打开
        XCTAssertTrue(model.businessOn); XCTAssertTrue(s.showsBiz)
        let shopTx = model.ledger.transactions.count
        XCTAssertTrue(s.setBusiness(on: false))
        XCTAssertFalse(model.businessOn); XCTAssertEqual(model.ledger.transactions.count, shopTx, "生意的账还在")
        XCTAssertEqual(s.side, .life)
        XCTAssertTrue(s.setBusiness(on: true))
        XCTAssertTrue(model.businessOn)
        XCTAssertEqual(model.ledger.changes.last?.author, "小晴")
        // 主币种
        s.setBaseCurrency("USD")
        XCTAssertEqual(model.ledger.baseCurrency, "USD")
        s.setBaseCurrency("EUR")
        // 删掉全部数据（内存里的示例账本，没有文件，所以也没有备份）
        s.wipeEverything()
        XCTAssertTrue(model.ledger.transactions.isEmpty)
        XCTAssertTrue(s.book.entries.isEmpty)
    }

    /// 新用户：空账本自动进引导；走完之前账本一个字不动；走完把填的写进去；有数据的账本不进引导。
    func testEmptyRealLedgerStartsWithOnboardingAndWritesAtTheEnd() throws {
        let model = LedgerModel.empty()
        model.author = "小满"
        let s = V3State(model: model)
        XCTAssertEqual(s.onboardingStep, 0); XCTAssertTrue(s.firstRun)
        let before = model.ledger
        s.nextStep(); s.nextStep()
        s.wish = "三年后不用为钱发愁"
        s.nextStep()
        var list = StartingAccounts(rows: [])
        let card = try list.add(.daily); list.setText(card, "1.200")
        let cash = try list.add(.cash); list.setText(cash, "60")
        s.startingAccounts = list
        s.nextStep()
        XCTAssertEqual(model.ledger, before, "走完之前账本不动")
        s.nextStep()
        XCTAssertNil(s.onboardingStep); XCTAssertFalse(s.firstRun)
        XCTAssertFalse(model.businessOn, "没选生意就不开生意那一边")
        XCTAssertEqual(model.ledger.accounts.map(\.name), ["日常卡", "现金"])
        XCTAssertEqual(s.book.inHand, eur("1260"))
        XCTAssertEqual(s.book.memos.first?.lines, ["三年后不用为钱发愁"])
        XCTAssertTrue(model.ledger.changes.allSatisfy { $0.author == "小满" })
        // 一步撤回
        s.undo()
        XCTAssertTrue(model.ledger.accounts.isEmpty)
        // 全都跳过：什么都不写，照样能进去
        let m2 = LedgerModel.empty()
        let s2 = V3State(model: m2)
        let empty = m2.ledger
        for _ in 0..<5 { s2.nextStep() }
        XCTAssertNil(s2.onboardingStep); XCTAssertEqual(m2.ledger, empty)
        // 引导里选了「两边都管」：走完以后生意那一边是开着的
        let m3 = LedgerModel.empty()
        let s3 = V3State(model: m3)
        s3.nextStep(); s3.mode = .both
        for _ in 0..<4 { s3.nextStep() }
        XCTAssertTrue(m3.businessOn); XCTAssertTrue(s3.showsBiz)
        // 有数据的账本不进引导
        XCTAssertNil(V3State(model: LedgerModel.demo()).onboardingStep)
    }

    /// 正式账本上「这笔算固定的吗」是真的问：算 → 多一条每月自动记的规则；不算 → 进「不算」的名单；都不再问，能撤销。
    func testRealLedgerAsksAboutGuessedFixedCosts() throws {
        let model = LedgerModel.demo()
        model.author = "小满"
        let s = V3State(model: model)
        let guesses = s.fixedGuesses
        guard let g = guesses.first else { throw XCTSkip("示例账本里生活这边没有认出来的固定开销") }
        let rules = model.ledger.recurring.count
        XCTAssertTrue(s.answerFixedGuess(g, fixed: true))
        XCTAssertEqual(model.ledger.recurring.count, rules + 1)
        XCTAssertEqual(model.ledger.changes.last?.author, "小满")
        XCTAssertFalse(s.fixedGuesses.contains { $0.key == g.key }, "答过了就不再问")
        s.undo()
        XCTAssertEqual(model.ledger.recurring.count, rules)
        XCTAssertTrue(s.fixedGuesses.contains { $0.key == g.key })
        XCTAssertTrue(s.answerFixedGuess(g, fixed: false))
        XCTAssertEqual(model.ledger.profile.notFixed?.contains(g.key), true)
        XCTAssertFalse(s.fixedGuesses.contains { $0.key == g.key })
        XCTAssertEqual(model.ledger.recurring.count, rules)
        // 试用数字里没有这回事
        XCTAssertTrue(V3State().fixedGuesses.isEmpty)
    }

    /// 正式账本上到站的信只写账本里真有的：不出现试用里那些编的（76 天、忍住了几杯、九月定的第一步 50 块）。
    func testRealLedgerArrivalLetterOnlyStatesFacts() throws {
        let s = V3State(model: LedgerModel.demo())
        let j = s.book.journey
        let st = try XCTUnwrap(j.stations.dropFirst().first)
        let letter = s.arrivalLetter(for: st)
        let all = ([letter.title, letter.quote, letter.tag, letter.headline] + letter.paragraphs + letter.facts.flatMap { $0 }).joined(separator: "|")
        for fake in ["76 天", "Café Nube", "50 块", "小满", "九月", "忍住"] { XCTAssertFalse(all.contains(fake), fake) }
        XCTAssertTrue(all.contains(st.target.v3Short)); XCTAssertTrue(all.contains(j.name))
        // 试用数字里那封信照旧
        let demo = V3State(); demo.onboardingStep = nil
        XCTAssertTrue(demo.arrivalLetter(for: demo.book.journey.stations[1]).paragraphs.joined().contains("76 天"))
        // 没起名的店里账户：名字有人用了就往后排号
        XCTAssertEqual(V3ShopAccountSheet.freeName("店的信用卡", taken: ["店的信用卡"]), "店的信用卡 2")
        XCTAssertEqual(V3ShopAccountSheet.freeName("店的信用卡", taken: []), "店的信用卡")
    }

    /// 转账「到」那一行把存钱罐收起来以后，能选的账户一个没少：别的账户 + 展开后的存钱罐 = 原来那一整排。
    func testTransferTargetsSplitIntoPlainAccountsAndGoalJars() {
        let b = TrialBook.demo
        let all = b.transferTargets(.life)
        let jars = all.filter { $0.block == .goal }, plain = all.filter { $0.block != .goal }
        XCTAssertGreaterThan(jars.count, 1, "示例里有好几个目标的存钱罐，所以会收起来")
        XCTAssertEqual(Set(jars.map(\.name)).union(plain.map(\.name)), Set(all.map(\.name)))
        XCTAssertEqual(V3ManualSheet.goalName("换新电脑 存钱罐"), "换新电脑")
        XCTAssertEqual(V3ManualSheet.goalName("存钱罐"), "存钱罐")
        // 存进收起来的那个罐子照样转得进去
        var book = b
        let jar = jars[1].name, from = b.transferSources(.life).first { $0.balance > Money(cents: 50_00) }!.name
        XCTAssertNoThrow(try book.transferAny(Money(cents: 20_00), from: from, to: jar))
        XCTAssertEqual(book.account(jar)?.balance, b.account(jar)!.balance + Money(cents: 20_00))
    }

    /// 「夏夏偏好」「夏夏什么时候开口」和听写的选项都记到下次打开；存的数不对就回默认。用一份临时的偏好设置，不碰真的。
    func testPrefsAreReadBack() {
        let name = "xiaxia-test-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        defer { d.removePersistentDomain(forName: name) }
        XCTAssertEqual(V3Prefs.load(from: d), V3Prefs(), "没存过就是默认的")
        XCTAssertNil(V3State().prefsStore, "跑测试时不读不写真的偏好设置")
        let s = V3State()
        s.usePrefsStore(d)
        s.prefs.xiaName = "小夏"; s.prefs.callMe = "阿晴"; s.prefs.showXia = false; s.prefs.bubbles = false; s.prefs.persona = 2
        s.prefs.speak["weekly"] = false; s.prefs.remindDays = 7; s.prefs.maxPerDay = 1
        s.prefs.voicePause = 3; s.prefs.voiceLanguage = 1; s.prefs.language = 1
        s.prefs.dedupe = false; s.prefs.receiptAuto = true; s.prefs.samePlace = false
        // 关掉再打开：另一个窗口从同一份偏好里读回来，一样不差
        let again = V3State()
        again.usePrefsStore(d)
        XCTAssertEqual(again.prefs, s.prefs)
        XCTAssertEqual(again.prefs.xiaName, "小夏"); XCTAssertEqual(again.prefs.persona, 2); XCTAssertEqual(again.prefs.speak["weekly"], false)
        XCTAssertEqual(VoiceRules.localeID(again.prefs.voiceLanguage), "es-ES"); XCTAssertNil(VoiceRules.pause(again.prefs.voicePause))
        // 存的数不对：那一项回默认，别的照旧
        var bad = s.prefs
        bad.persona = 99; bad.remindDays = 4; bad.maxPerDay = 0; bad.voiceLanguage = 99; bad.voicePause = -1; bad.language = 7; bad.xiaName = "  "
        d.set(try! JSONEncoder().encode(bad), forKey: V3Prefs.storeKey)
        let fixed = V3Prefs.load(from: d), def = V3Prefs()
        XCTAssertEqual([fixed.persona, fixed.remindDays, fixed.maxPerDay, fixed.voiceLanguage, fixed.voicePause, fixed.language],
                       [def.persona, def.remindDays, def.maxPerDay, def.voiceLanguage, def.voicePause, def.language])
        XCTAssertEqual(fixed.xiaName, def.xiaName); XCTAssertEqual(fixed.callMe, "阿晴"); XCTAssertFalse(fixed.showXia)
        // 读不懂的、旧版本少几项的
        d.set(Data("乱的".utf8), forKey: V3Prefs.storeKey)
        XCTAssertEqual(V3Prefs.load(from: d), V3Prefs())
        d.set(Data(#"{"xiaName":"阿夏","persona":1}"#.utf8), forKey: V3Prefs.storeKey)
        let old = V3Prefs.load(from: d)
        XCTAssertEqual(old.xiaName, "阿夏"); XCTAssertEqual(old.persona, 1); XCTAssertEqual(old.maxPerDay, def.maxPerDay); XCTAssertEqual(old.speak, def.speak)
    }

    /// 接正式账本时「别再提醒这个」记在偏好里：不进账本，关掉再开还记得。
    func testMutedRemindersSurviveOnARealLedger() {
        let name = "xiaxia-test-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        defer { d.removePersistentDomain(forName: name) }
        let model = LedgerModel.demo(); model.author = "小满"
        let s = V3State(model: model)
        s.usePrefsStore(d)
        let before = model.ledger
        let kind = ReminderSituation.Topic.Kind.allCases[0].rawValue
        s.muteReminder(kind)
        XCTAssertTrue(s.book.mutedReminders.contains(kind))
        XCTAssertEqual(model.ledger, before, "这是这台 Mac 的偏好，账本一个字不动")
        // 记一笔（界面重新算一遍数）以后还在
        let acc = s.book.accounts(for: .pay, side: .life).first { $0.kind == .own }!.name
        XCTAssertTrue(s.change("记好了") { try $0.record(name: "餐饮", emoji: "🥗", amount: self.eur("3,00"), account: acc, place: "La Tasca") })
        XCTAssertTrue(s.book.mutedReminders.contains(kind))
        // 关掉再打开
        let again = V3State(model: LedgerModel.demo())
        again.usePrefsStore(d)
        XCTAssertTrue(again.book.mutedReminders.contains(kind))
    }

    /// 「管哪边」存在正式账本里：带作者、能撤销，另一台设备打开同一本账读到的是同一个。
    func testSidesAreSavedInTheRealLedger() {
        let model = LedgerModel.demo(); model.author = "小满"
        let s = V3State(model: model)
        XCTAssertEqual(s.mode, .both)
        XCTAssertTrue(s.setSides(life: true, biz: false))
        XCTAssertEqual(model.ledger.managedSides, .life)
        XCTAssertEqual(model.ledger.changes.last?.author, "小满")
        XCTAssertEqual(model.ledger.business?.enabled, true, "只是先不显示，生意模式和生意的账都还在")
        XCTAssertEqual(s.book.visiblePages, TrialBook.lifePages)
        XCTAssertEqual(V3State(model: model).mode, .life, "再打开还是只管生活")
        XCTAssertTrue(s.setSides(life: false, biz: true))
        XCTAssertEqual(model.ledger.managedSides, .biz); XCTAssertEqual(s.side, .biz)
        s.undo()
        XCTAssertEqual(model.ledger.managedSides, .life)
        XCTAssertFalse(s.setSides(life: false, biz: false))
    }

    /// 正式账本上补接的那几样，从界面这一层走一遍：问「这家店算哪一类」、删分类、店里分期还一期、删估的货值。
    func testRealLedgerExtrasFromTheUI() throws {
        let model = LedgerModel.demo(); model.author = "小满"
        let s = V3State(model: model)
        // 这家店算哪一类：好 → 归进去并记进账本
        let q = try XCTUnwrap(s.placeQuestion)
        XCTAssertTrue(s.answerPlaceQuestion(q, yes: true))
        XCTAssertEqual(model.ledger.transactions.first { $0.id == q.transactionID }?.category, q.category)
        XCTAssertEqual(model.ledger.placeCategory(for: q.place), q.category)
        XCTAssertNotEqual(s.placeQuestion?.place, q.place)
        XCTAssertEqual(model.ledger.changes.last?.author, "小满")
        s.undo()
        XCTAssertNil(model.ledger.placeCategory(for: q.place), "撤销：归类和记下的那条一起退回去")
        XCTAssertEqual(s.placeQuestion?.place, q.place)
        // 不是 → 记进账本，不再问这家
        XCTAssertTrue(s.answerPlaceQuestion(q, yes: false))
        XCTAssertNotEqual(s.placeQuestion?.place, q.place)
        XCTAssertNil(model.ledger.transactions.first { $0.id == q.transactionID }?.category)
        // 关掉「拿不准的流水」就不问
        s.prefs.speak["拿不准的流水"] = false
        XCTAssertNil(s.placeQuestion)

        // 删分类：流水变回还没分
        let n = model.ledger.transactions.filter { $0.category == "宠物" }.count
        XCTAssertGreaterThan(n, 0)
        XCTAssertTrue(s.change("删", kind: .categorize) { try $0.removeCategory("宠物") })
        XCTAssertFalse(model.ledger.transactions.contains { $0.category == "宠物" })
        XCTAssertFalse(s.book.categories.contains { $0.name == "宠物" })
        s.undo()
        XCTAssertEqual(model.ledger.transactions.filter { $0.category == "宠物" }.count, n)

        // 店里的分期还一期
        let row = try XCTUnwrap(s.book.shopDebts.first { $0.perPayment != nil })
        let per = row.perPayment!
        XCTAssertTrue(s.change("还", kind: .repay) { try $0.payShopInstallment(row.id, from: s.book.shopHeld.first?.name) })
        XCTAssertEqual(s.book.shopDebts.first { $0.id == row.id }?.amount, row.amount - per)
        XCTAssertEqual(model.ledger.changes.last?.kind, .installmentPayment)

        // 估一次货值再删掉
        XCTAssertTrue(s.change("估") { try $0.estimateStock(self.eur("700,00"), note: "") })
        let est = try XCTUnwrap(s.book.stockEstimates.first)
        XCTAssertTrue(s.change("删", kind: .remove) { try $0.removeStockEstimate(est.id) })
        XCTAssertTrue(s.book.stockEstimates.isEmpty)
        XCTAssertTrue((model.ledger.business?.stockEstimates ?? []).isEmpty)
    }

    /// 生意首页那张卡：按渠道直接填、只填总数、填错、已经记过再改。试用数字和正式账本（示例）各走一遍。
    func testTodayTakingsCardRecordsByChannel() throws {
        let s = V3State()
        s.patch { b in if let i = b.shopDays.firstIndex(where: { $0.day == b.todayDay }) { b.shopDays[i] = .init(day: b.todayDay, cash: .zero, card: .zero, state: .missing) } }
        let held = s.book.shopHeld.map(\.name)
        XCTAssertGreaterThanOrEqual(held.count, 2)
        let before = held.map { s.book.account($0)!.balance }
        // 什么都没填、填了看不懂的：不记，账本不动
        XCTAssertFalse(s.recordTodayTakings(channels: [:]))
        XCTAssertFalse(s.recordTodayTakings(channels: [held[0]: "一百多"]))
        XCTAssertFalse(s.recordTodayTakings(channels: [:], whole: ""))
        XCTAssertEqual(s.book.shopDays.first { $0.day == s.book.todayDay }?.state, .missing)
        // 两个渠道各填一格：各进各的账户
        XCTAssertTrue(s.recordTodayTakings(channels: [held[0]: "186", held[1]: "42,5", "不存在的": "9"]))
        let day = try XCTUnwrap(s.book.shopDays.first { $0.day == s.book.todayDay })
        XCTAssertEqual(day.state, .open); XCTAssertEqual(day.total, eur("228,50"))
        XCTAssertEqual(s.book.channels(of: day).map(\.amount), [eur("186,00"), eur("42,50")])
        XCTAssertEqual(s.book.account(held[0])?.balance, before[0] + eur("186,00"))
        XCTAssertEqual(s.book.account(held[1])?.balance, before[1] + eur("42,50"))
        // 改：再记一次就是换成新的数，不是加上去
        XCTAssertTrue(s.recordTodayTakings(channels: [held[0]: "200"]))
        XCTAssertEqual(s.book.shopDays.first { $0.day == s.book.todayDay }?.total, eur("200,00"))
        XCTAssertEqual(s.book.account(held[0])?.balance, before[0] + eur("200,00"))
        XCTAssertEqual(s.book.account(held[1])?.balance, before[1], "没填的那个渠道退回去了")
        // 只填总数：保留这天已有的唯一渠道
        XCTAssertTrue(s.recordTodayTakings(channels: [:], whole: "150"))
        XCTAssertEqual(s.book.shopDays.first { $0.day == s.book.todayDay }?.total, eur("150,00"))
        s.undo()
        XCTAssertEqual(s.book.shopDays.first { $0.day == s.book.todayDay }?.total, eur("200,00"))

        // 正式账本（内存里的示例账本）：写进账本，带记账人
        let date = LocalDate(year: 2026, month: 11, day: 28)
        let model = LedgerModel(store: InMemoryLedgerStore(DemoData.make(endingOn: date))); model.author = "小满"
        let r = V3State(model: model, today: date)
        let names = r.book.shopHeld.map(\.name)
        let n = model.ledger.changes.count
        // 示例账本里今天已经有一笔从流水导进来的收款：改不到比它少（账本不动，说清为什么）；在它上面再加现金收的那部分可以
        let today = try XCTUnwrap(r.book.shopDays.first { $0.day == r.book.todayDay })
        let already = Dictionary(uniqueKeysWithValues: r.book.channels(of: today).map { ($0.account, V3Form.plain($0.amount)) })
        XCTAssertFalse(r.recordTodayTakings(channels: [names[0]: "1"]))
        XCTAssertTrue(r.toast?.text.contains("从流水导进来的") ?? false)
        XCTAssertEqual(model.ledger.changes.count, n)
        XCTAssertTrue(r.recordTodayTakings(channels: already.merging([names[1]: "120"]) { _, new in new }))
        XCTAssertEqual(r.book.shopDays.first { $0.day == r.book.todayDay }?.total, today.total + eur("120,00"))
        XCTAssertGreaterThan(model.ledger.changes.count, n)
        XCTAssertEqual(model.ledger.changes.last?.author, "小满")
        XCTAssertEqual(r.book.shopDays.first { $0.day == r.book.todayDay }?.state, .open)
    }

    func testTakingsWithSharedAccountAndSevenShopChannels() throws {
        let date = LocalDate(year: 2026, month: 11, day: 4)
        let ledger = makeReportLedger(today: date.adding(days: 25))
        let original = ledger.transactions
        let store = InMemoryLedgerStore(ledger)
        let model = LedgerModel(store: store)
        let s = V3State(model: model, today: date.adding(days: 25))
        let day = try XCTUnwrap(s.book.shopDays.first { $0.day == date.day })
        let editable = s.book.channels(of: day).filter { $0.account != "共用账户" }
        XCTAssertEqual(editable.count, 7)
        XCTAssertEqual(s.book.readOnlyShopChannels(on: day), [.init("共用账户", eur("771.23"))])
        XCTAssertEqual(s.book.channels(of: day).map(\.amount).reduce(.zero, +), day.total)
        XCTAssertNil(s.book.shopTotalAccount(on: day))
        XCTAssertEqual(LedgerBridge.shopIncomeRows(in: ledger, date: date, account: "共用账户").map(\.amount), [eur("771.23")])

        XCTAssertTrue(s.recordShopTakings(daysAgo: 25, channels: Array(editable.reversed()), message: "验收"))
        XCTAssertEqual(model.ledger.transactions, original)
        XCTAssertEqual(model.ledger.changes, ledger.changes)

        var edited = editable
        let idx = try XCTUnwrap(edited.firstIndex { $0.account == "渠道 7" })
        edited[idx].amount = eur("21")
        let sharedBalance = s.book.account("共用账户")?.balance
        XCTAssertTrue(s.recordShopTakings(daysAgo: 25, channels: edited, message: "验收"))
        XCTAssertEqual(s.book.shopDays.first { $0.day == date.day }?.total, day.total + eur("4"))
        XCTAssertEqual(s.book.account("渠道 7")?.balance, eur("21"))
        XCTAssertEqual(s.book.account("共用账户")?.balance, sharedBalance)
        XCTAssertTrue(original.filter { $0.source == "银行导入" }.allSatisfy(model.ledger.transactions.contains))

        edited[idx].amount = eur("6")
        let beforeRejected = model.ledger
        XCTAssertFalse(s.recordShopTakings(daysAgo: 25, channels: edited, message: "验收"))
        XCTAssertEqual(model.ledger, beforeRejected)
        s.undo()
        XCTAssertEqual(Set(model.ledger.transactions), Set(original))
        XCTAssertEqual(s.book.shopDays.first { $0.day == date.day }?.total, day.total)
        XCTAssertEqual(s.book.account("渠道 7")?.balance, eur("17"))
        XCTAssertEqual(s.book.account("共用账户")?.balance, sharedBalance)
    }

    func testV3ReportStateUsesActualMatchesAndLocalDay() throws {
        let today = LocalDate(year: 2026, month: 11, day: 29)
        var ledger = makeReportLedger(today: today)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Madrid"))
        let day = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 11, day: 29)))
        let prior = day.addingTimeInterval(-1)
        ledger.changes = [.init(kind: .add, summary: "昨天", transactionIDs: [], author: "小夏", createdAt: prior)]
        ledger.changes += (0..<60).map {
            .init(kind: .add, summary: "今天 \($0)", transactionIDs: [], author: $0.isMultiple(of: 2) ? "小夏" : "小明",
                  createdAt: day.addingTimeInterval(Double($0)), undone: $0 == 0)
        }
        let state = V3State(snapshotOf: ledger, today: today)
        XCTAssertEqual(state.changesToday(at: day, calendar: calendar).count { !$0.undone }, 59)
        XCTAssertEqual(state.changesToday(at: day, author: "小夏", calendar: calendar).count { !$0.undone }, 29)
        XCTAssertEqual(state.changesToday(at: prior, calendar: calendar).count, 1)
        XCTAssertTrue(state.isEmpty(.payback))
        XCTAssertFalse(state.book.journey.isFinished)
        XCTAssertTrue(Journey(name: "演示目标", stops: [eur("100")], saved: eur("100")).isFinished)
        let older = V3TransactionsPage.matching(state.book.entries, query: "旧样例", range: 0)
        XCTAssertEqual(older.count, 2)
        let businessEntry = state.book.entries.first { $0.side == .biz }
        XCTAssertEqual(V3TransactionsPage.selection(in: older, selected: businessEntry?.id)?.id, older.first?.id)
        let noMatches = V3TransactionsPage.matching(state.book.entries, query: "旧样例", range: 2)
        XCTAssertNil(V3TransactionsPage.selection(in: noMatches, selected: older.first?.id))
    }

    func testMacLedgerWorkflowFindsOldEntriesAndCanUndoBulkChange() throws {
        let today = LocalDate(year: 2026, month: 11, day: 29)
        let older = today.adding(days: -185)
        let accounts: [Account] = [
            .init(id: "card", name: "样例银行卡", kind: .bank),
            .init(id: "private", name: "样例私房钱", kind: .cash, isPrivate: true)
        ]
        let grocery = Transaction(date: older, amount: eur("-12.45"), description: "TARJETA MERCADO SOL",
                                  accountID: "card", bookID: "life", category: "日用", source: "样例银行",
                                  note: "家庭食材", tags: ["旅行"])
        let related = Transaction(date: today, amount: eur("-5"), description: "新的一笔",
                                   accountID: "card", bookID: "life", category: "日用")
        let transfer = Transaction(date: today, amount: eur("-20"), description: "取现",
                                    accountID: "card", bookID: "life", flow: .internal)
        let hidden = Transaction(date: older, amount: eur("-9"), description: "私房钱样例",
                                  accountID: "private", bookID: "life")
        let shop = Transaction(date: older, amount: eur("80"), description: "样例店账",
                                accountID: "card", bookID: "shop", category: "营业收入")
        let fixture = Ledger(books: [.init(id: "life", name: "生活"), .init(id: "shop", name: "小店", kind: .business)],
                             accounts: accounts, transactions: [grocery, related, transfer, hidden, shop])
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SQLiteLedgerStore(url: dir.appendingPathComponent("workflow.sqlite"))
        try store.save(fixture)
        let model = LedgerModel(store: store)
        let state = V3State(model: model, today: today)

        let life = V3LedgerTransactionFilter.available(in: model.ledger, shop: false, showPrivate: model.showPrivate)
        XCTAssertEqual(Set(life.map(\.id)), Set([grocery.id, related.id, transfer.id]))
        XCTAssertEqual(V3LedgerTransactionFilter.available(in: model.ledger, shop: true, showPrivate: false).map(\.id), [shop.id])

        var filter = V3LedgerTransactionFilter(query: " 家庭食材 ", month: older.yearMonth, account: "card",
                                               category: "日用", tag: "旅行", direction: .expense)
        func matching(_ f: V3LedgerTransactionFilter) -> [UUID] {
            life.filter { f.includes($0, today: today, accountName: "样例银行卡", amount: $0.amount.display) }.map(\.id)
        }
        XCTAssertEqual(matching(filter), [grocery.id])
        filter.query = "#旅行"
        XCTAssertEqual(matching(filter), [grocery.id])
        filter.month = nil
        filter.range = .month
        XCTAssertTrue(matching(filter).isEmpty)
        XCTAssertEqual(matching(.init(range: .today, direction: .movement)), [transfer.id])

        model.showPrivate = true
        state.refreshFromModel()
        XCTAssertTrue(state.book.accounts.contains { $0.name == "样例私房钱" })
        model.showPrivate = false
        state.refreshFromModel()
        XCTAssertFalse(state.book.accounts.contains { $0.name == "样例私房钱" })

        let change = try model.edit { try $0.classify([grocery.id, related.id], category: "超市", bookID: nil, author: model.author) }
        let updated = try store.load()
        XCTAssertEqual(updated.transactions.filter { $0.category == "超市" }.count, 2)
        XCTAssertEqual(updated.transactions.first { $0.id == grocery.id }?.source, grocery.source)
        model.undo(change.id)
        XCTAssertEqual(Set(try store.load().transactions), Set(fixture.transactions))
    }

    func testExportV3ReportFixture() throws {
        guard let path = ProcessInfo.processInfo.environment["XIAXIA_REPORT_FIXTURE"] else { throw XCTSkip("未请求导出验收样例") }
        let url = URL(fileURLWithPath: path)
        guard url.path.hasPrefix("/tmp/") || url.path.hasPrefix("/private/tmp/") else {
            return XCTFail("验收样例应写入临时目录")
        }
        try SQLiteLedgerStore(url: url).save(makeReportLedger(today: .today))
    }

    func testRenderV3ReportStates() throws {
        guard let path = ProcessInfo.processInfo.environment["XIAXIA_REPORT_RENDERS"] else { throw XCTSkip("未请求渲染验收场景") }
        let state = V3State(snapshotOf: makeReportLedger(today: .today), writable: true)
        let out = URL(fileURLWithPath: path, isDirectory: true)
        func render(_ name: String, scheme: ColorScheme) throws {
            let content = V3Shell().environment(state)
                .frame(width: 1280, height: 800).scaleEffect(1000.0 / 1280)
                .frame(width: 1000, height: 625).environment(\.colorScheme, scheme)
            let bounds = NSRect(x: 0, y: 0, width: 1000, height: 625)
            let window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
            let hosting = NSHostingView(rootView: content)
            hosting.frame = bounds
            window.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            let image = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: image)
            let data = try XCTUnwrap(image.representation(using: .png, properties: [:]))
            let theme = scheme == .dark ? "dark" : "light"
            try data.write(to: out.appendingPathComponent("\(name)-\(theme).png"))
        }
        for scheme in [ColorScheme.light, .dark] {
            state.go(.bizHome)
            try render("capital-empty", scheme: scheme)
            state.go(.payback)
            try render("payback-empty", scheme: scheme)
            state.go(.transactions)
            try render("older-transactions", scheme: scheme)
            state.go(.subscriptions)
            try render("subscription-savings", scheme: scheme)
            state.go(.settings)
            try render("settings-count", scheme: scheme)
            state.showLog = true
            try render("history-count", scheme: scheme)
            state.go(.overview)
            let original = state.book.journey
            try render("goal-empty", scheme: scheme)
            state.patch { $0.journey = Journey(name: "验收目标", stops: [eur("10"), eur("50"), eur("100")], saved: eur("100")) }
            try render("goal-end", scheme: scheme)
            state.patch { $0.journey = original }
        }
    }

    private func makeReportLedger(today: LocalDate) -> Ledger {
        let shared = Account(id: "shared", name: "共用账户", kind: .bank)
        let channels = (1...7).map { Account(id: "shop-\($0)", name: "渠道 \($0)", kind: .bank) }
        let sale = LocalDate(year: today.year, month: today.month, day: min(today.day, 4))
        var result = Ledger(books: [.init(id: "life", name: "生活", kind: .personal), .init(id: "shop", name: "生意", kind: .business)],
                            accounts: [shared] + channels)
        result.business = BusinessSettings()
        result.business?.enabled = true
        result.business?.businessBookID = "shop"
        result.business?.accountSides = Dictionary(uniqueKeysWithValues: channels.map { ($0.id, .business) })
        result.business?.accountSides?[shared.id] = .life
        result.transactions = [
            .init(date: sale, amount: eur("771.23"), description: "共用账户收款样例", accountID: shared.id, bookID: "shop", category: "营业收入", source: "银行导入"),
            .init(date: today.adding(days: -12), amount: -eur("12"), description: "旧样例一", accountID: shared.id, bookID: "life", category: "餐饮"),
            .init(date: today.adding(days: -14), amount: -eur("14"), description: "旧样例二", accountID: shared.id, bookID: "life", category: "购物"),
        ]
        result.transactions += channels.map {
            .init(date: sale, amount: eur("7"), description: "渠道收款样例", accountID: $0.id, bookID: "shop", category: "营业收入", source: "银行导入")
        }
        result.transactions.append(.init(date: sale, amount: eur("10"), description: "手记样例", accountID: channels[6].id, bookID: "shop", category: "营业收入", source: "每天记账"))
        result.subscriptions = [
            .init(name: "年付样例", amount: eur("120"), cycle: .yearly, nextDate: today.adding(days: 2)),
            .init(name: "月付样例", amount: eur("15"), cycle: .monthly, nextDate: today.adding(days: 3)),
            .init(name: "季付样例", amount: eur("12"), cycle: .quarterly, nextDate: today.adding(days: 4))
        ]
        result.changes = [
            .init(kind: .add, summary: "更早的验收改动", transactionIDs: [], author: "样例", createdAt: .now.addingTimeInterval(-86_400)),
            .init(kind: .add, summary: "今天的验收改动", transactionIDs: [], author: "样例")
        ]
        return result
    }

    func testNewLookSharesTheAppsLedgerModel() throws {
        // app 的账本模型（内存里的示例账本，不碰任何文件）；新界面接在它上面
        let model = LedgerModel.demo()
        model.author = "小满"
        let s = V3State(model: model)
        XCTAssertFalse(s.readOnly); XCTAssertEqual(s.author, "小满")
        let n = model.ledger.transactions.count
        let acc = s.book.accounts(for: .pay, side: .life).first { $0.kind == .own }!.name
        let bal = s.book.account(acc)!.balance
        // 在新界面记一笔：写进的是 app 那本账（旧界面马上也看得到），由模型负责存
        XCTAssertTrue(s.change("记好了") { try $0.record(name: "餐饮", emoji: "🥗", amount: self.eur("12,50"), account: acc, place: "La Tasca") })
        XCTAssertEqual(model.ledger.transactions.count, n + 1)
        XCTAssertEqual(model.ledger.changes.last?.author, "小满")
        XCTAssertEqual(s.book.account(acc)?.balance, bal - eur("12,50"))
        // 在别处改了账本（旧界面、AI、命令行都走这个模型）：新界面跟着变
        let id = model.ledger.accounts.first { $0.name == acc }!.id
        try model.edit(quiet: true) { l in
            try l.addTransaction(Transaction(date: .today, amount: Money(cents: -500), description: "别处记的", accountID: id, category: "超市"), author: "AI")
        }
        XCTAssertEqual(s.book.account(acc)?.balance, bal - eur("12,50"), "还没刷新")
        s.refreshFromModel()
        XCTAssertEqual(s.book.account(acc)?.balance, bal - eur("17,50"))
        XCTAssertTrue(s.book.entries.contains { $0.place == "别处记的" })
        // 撤销新界面记的那一笔：模型里也没了
        s.undo()
        XCTAssertFalse(model.ledger.transactions.contains { $0.description == "La Tasca" && $0.amount == Money(cents: -12_50) })
        // 做不了的改动：模型一个字不动
        let before = model.ledger
        XCTAssertFalse(s.change("改") { $0.todayDay += 1 })
        XCTAssertEqual(model.ledger, before)
    }

    /// 0.3.0 起默认是新界面：启动参数和偏好都没设就是新界面；偏好里存过、启动参数写了的照它们来，随时能切回旧界面。
    func testNewLookIsTheDefault() {
        let name = "xiaxia-test-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        defer { d.removePersistentDomain(forName: name) }
        XCTAssertTrue(V3Launch.newLook(args: ["app"], defaults: d), "什么都没设：新界面")
        d.set(false, forKey: V3Launch.newLookKey)
        XCTAssertFalse(V3Launch.newLook(args: ["app"], defaults: d), "设置里点过「下次用旧界面」：旧界面")
        XCTAssertTrue(V3Launch.newLook(args: ["app", "-XiaxiaNewLook", "1"], defaults: d), "启动参数说了算")
        d.set(true, forKey: V3Launch.newLookKey)
        XCTAssertTrue(V3Launch.newLook(args: ["app"], defaults: d), "旧界面里点过「下次用新界面」：新界面")
        XCTAssertFalse(V3Launch.newLook(args: ["app", "-XiaxiaNewLook", "0"], defaults: d))
        XCTAssertTrue(V3Launch.newLook(args: ["app", "-XiaxiaNewLook"], defaults: d))
    }

    func testSwitchingBackFromLegacyInterfacePreferenceTakesEffectImmediately() {
        let suite = "xiaxia-look-test-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: "xiaxia.ui.newLook")

        let interface = LedgerInterface(args: ["app"], defaults: defaults)
        let changed = expectation(description: "Root view is notified when the interface changes")
        withObservationTracking {
            XCTAssertFalse(interface.usesNewLook)
        } onChange: {
            changed.fulfill()
        }
        interface.usesNewLook = true
        wait(for: [changed], timeout: 1)
        XCTAssertTrue(interface.usesNewLook)
        XCTAssertTrue(LedgerInterface(args: ["app"], defaults: defaults).usesNewLook)

        interface.usesNewLook = false
        XCTAssertFalse(interface.usesNewLook)
        XCTAssertFalse(LedgerInterface(args: ["app"], defaults: defaults).usesNewLook)

        let launchedInOldLook = LedgerInterface(args: ["app", "-XiaxiaNewLook", "0"], defaults: defaults)
        launchedInOldLook.usesNewLook = true
        XCTAssertTrue(launchedInOldLook.usesNewLook)
    }

    func testMacWindowSwitchesBothWaysWithTheSameLedger() {
        let suite = "xiaxia-look-window-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let interface = LedgerInterface(args: ["app"], defaults: defaults)
        let model = LedgerModel(store: InMemoryLedgerStore(makeReportLedger(today: .today)))
        let ledger = model.ledger
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 720),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.titleVisibility = .visible
        window.contentView = NSHostingView(rootView: LedgerWindowContent(model: model, interface: interface))
        defer { window.contentView = nil }

        func waitForTitle(_ visibility: NSWindow.TitleVisibility) {
            let deadline = Date().addingTimeInterval(2)
            repeat {
                window.contentView?.layoutSubtreeIfNeeded()
                if window.titleVisibility == visibility { return }
                RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            } while Date() < deadline
            XCTAssertEqual(window.titleVisibility, visibility)
        }

        waitForTitle(.hidden)
        interface.usesNewLook = false
        waitForTitle(.visible)
        interface.usesNewLook = true
        waitForTitle(.hidden)
        XCTAssertEqual(model.ledger, ledger)
    }

    /// 新界面第一次打开正式账本：每个目标各开一个存钱罐。先备份、只做一次、带作者、能撤销；没备份成就不做。
    func testGoalAccountsMigrateOnceWithBackupAndUndo() throws {
        // 一本存在临时文件夹里的示例账本（不是内存里的）：这样才有文件可备份
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("xiaxia-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("ledger.sqlite")
        let store = SQLiteLedgerStore(url: file)
        try store.save(DemoData.make())
        let model = LedgerModel(store: store)
        let waiting = model.ledger.goalsWithoutOwnAccount.count
        XCTAssertGreaterThan(waiting, 0, "示例账本里有还没有自己账户的目标")
        let saved = Plans.goals(model.ledger).map { $0.saved }
        func total(_ l: Ledger) -> Money { l.accountBalances().values.map(\.base).reduce(.zero, +) }
        let sum = total(model.ledger)
        let s = V3State(model: model)

        // 没备份成：不做，账本文件和内存里的都不动
        let before = model.ledger
        XCTAssertEqual(s.migrateGoalAccountsIfNeeded(backup: { _ in nil }), .backupFailed)
        XCTAssertEqual(model.ledger, before)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent(LedgerBackup.folderName).path))

        // 正常：先备份（备份的是改之前的那一份），再做
        var backedUp: URL?
        let r = s.migrateGoalAccountsIfNeeded(backup: { url in backedUp = try? LedgerBackup.make(of: url, label: "测试"); return backedUp })
        XCTAssertEqual(r, .done(waiting))
        let copy = try XCTUnwrap(backedUp)
        XCTAssertEqual(copy.deletingLastPathComponent().lastPathComponent, LedgerBackup.folderName)
        XCTAssertEqual(model.backups.count, 1, "设置的「数据」页里看得到这份备份，能从它恢复")
        XCTAssertEqual(try SQLiteLedgerStore(url: copy).load().goalsWithoutOwnAccount.count, waiting, "备份里是迁移之前的样子")
        XCTAssertTrue(model.ledger.goalsWithoutOwnAccount.isEmpty)
        XCTAssertEqual(try store.load().goalsWithoutOwnAccount.count, 0, "存进文件了")
        XCTAssertEqual(Plans.goals(model.ledger).map { $0.saved }, saved, "每个目标存了多少不变")
        XCTAssertEqual(total(model.ledger), sum, "所有账户加起来不变")
        let mine = model.ledger.changes.suffix(from: before.changes.count)
        XCTAssertFalse(mine.isEmpty); XCTAssertTrue(mine.allSatisfy { $0.author == "夏夏账本（升级到新界面）" })

        // 只做一次：再叫一遍什么都不改，也不再备份
        let after = model.ledger
        var again = 0
        XCTAssertEqual(s.migrateGoalAccountsIfNeeded(backup: { _ in again += 1; return nil }), .notNeeded)
        XCTAssertEqual(again, 0); XCTAssertEqual(model.ledger, after)
        XCTAssertEqual(V3State(model: model).migrateGoalAccountsIfNeeded(), .notNeeded, "下次打开也不再做")

        // 能撤销：一次全撤回去
        s.undo()
        XCTAssertEqual(model.ledger.goalsWithoutOwnAccount.count, waiting)
        XCTAssertEqual(model.ledger.accounts.count, before.accounts.count)
        XCTAssertEqual(total(model.ledger), sum)

        // 只在内存里的示例账本：没有文件，不用备份，照做
        let mem = LedgerModel.demo()
        XCTAssertEqual(V3State(model: mem).migrateGoalAccountsIfNeeded(backup: { _ in XCTFail("内存里的账本不该去备份"); return nil }), .done(waiting))
    }

    func testNoSecretStashAndTwoBlocks() {
        let s = V3State()
        XCTAssertFalse(s.book.accounts.contains { $0.kind == .secret }, "示例里没有私房钱了")
        XCTAssertFalse(s.book.accounts.contains { $0.name.contains("私房") || $0.note.contains("应急") || $0.label.contains("应急") })
        // 两块：存在目标里 + 日常能用 = 一共有
        XCTAssertEqual(s.book.sum(.goal) + (s.book.totals.have - s.book.sum(.goal)), s.book.totals.have)
        XCTAssertEqual(s.book.usualMonthlySpend, eur("1822"), "固定要付 892 + 平时每天 31 × 30")
        XCTAssertEqual(s.book.handRunway.monthsText, "2,2", "手里 3.981,61（不含目标里的 519）÷ 1.822")
    }

    func testRecordThenUndo() {
        let s = V3State()
        let before = s.book
        s.record(QuickPhrase(name: "咖啡", emoji: "☕", amount: eur("3,20")), account: "现金", place: "Café Nube")
        XCTAssertEqual(s.book.month.left, eur("973,41"))
        XCTAssertEqual(s.book.today.first?.name, "咖啡")
        XCTAssertEqual(s.book.accounts.first { $0.name == "现金" }?.balance, eur("81,80"))
        XCTAssertEqual(s.toast?.canUndo, true)
        XCTAssertEqual(s.ledger.changes.first?.author, "你")
        XCTAssertEqual(s.ledger.changes.first?.kind, .add)
        s.undo()
        XCTAssertEqual(s.book, before)
        XCTAssertEqual(s.ledger.changes.first?.undone, true)
        XCTAssertNil(s.ledger.lastUndoable)
        // 没东西可撤时不出错
        s.undo()
        XCTAssertEqual(s.book, before)
    }

    func testDepositMovesMoneyAndDropsAStar() {
        let s = V3State()
        let net = s.book.totals.net
        XCTAssertTrue(s.deposit().isEmpty)
        XCTAssertEqual(s.book.journey.saved, eur("539"))
        XCTAssertEqual(s.book.bigGoalHome?.balance, eur("539"), "大目标的钱在它自己的存钱罐里")
        XCTAssertEqual(s.book.sum(.goal), eur("734"), "四个存钱罐一共 = 大目标 539 + 小目标 195")
        XCTAssertEqual(s.book.accounts.first { $0.name == "日常卡" }?.balance, eur("1476,61"))
        XCTAssertEqual(s.book.totals.net, net, "自己账户之间挪钱，净剩不变")
        XCTAssertEqual(s.starDrops, 1)
        // 存够这一站：到 700 那一站
        let reached = s.deposit(s.book.journey.remainingToNext)
        XCTAssertEqual(reached.map(\.target), [eur("700")])
        let letter = s.arrivalLetter(for: reached[0])
        XCTAssertTrue(letter.tag.contains("700"))
        XCTAssertFalse(letter.paragraphs.isEmpty)
    }

    func testHalfGoesToEmergencyWhenAgreed() {
        let s = V3State()
        s.change("好，以后存钱自动对半分") { $0.splitWithEmergency = true }
        s.deposit(eur("20"))
        XCTAssertEqual(s.book.journey.saved, eur("539"), "应急钱去掉以后不再对半分：存多少进多少")
        XCTAssertEqual(s.book.sum(.emergency), eur("2400"))
    }

    func testAddAccountChangesTotals() {
        let s = V3State()
        s.addAccount(emoji: "🤝", name: "跟朋友借的", note: "欠的钱", balance: eur("300"), kind: .debt)
        XCTAssertEqual(s.book.totals.owe, eur("2140"))
        XCTAssertEqual(s.book.totals.net, eur("2675,61"))
        s.addAccount(emoji: "🧑", name: "借给小王", note: "别人欠我", balance: eur("50"), kind: .lent)
        XCTAssertEqual(s.book.totals.have, eur("4865,61"), "借出去的也是自己的钱：再借出 50，一共有多 50")
    }

    func testOnboardingStepsGoStraightIn() {
        let s = V3State()
        XCTAssertEqual(s.onboardingStep, 0)
        for _ in 0..<4 { s.nextStep() }
        XCTAssertEqual(s.onboardingStep, 4)
        s.previousStep()
        XCTAssertEqual(s.onboardingStep, 3)
        s.nextStep(); s.nextStep()
        XCTAssertNil(s.onboardingStep)
        XCTAssertNil(s.moment, "直接进总览")

        let t = V3State()
        t.ai = "Claude"
        for _ in 0..<5 { t.nextStep() }
        XCTAssertNil(t.moment, "连了 AI 也直接进总览，不再先定目标")
        XCTAssertEqual(t.page, .overview)
        let b = V3State()
        b.mode = .biz
        for _ in 0..<5 { b.nextStep() }
        XCTAssertEqual(b.page, .bizHome, "只管生意的进生意首页")
    }

    func testMonthNames() {
        XCTAssertEqual(V3State.monthName(after: 1), "12 月")
        XCTAssertEqual(V3State.monthName(after: 5), "明年 4 月")
        XCTAssertEqual(V3State.monthName(after: 14), "2028 年 1 月")
    }

    func testRulesComeFromTheCoreAndFailuresSayWhy() {
        let s = V3State()
        let before = s.book
        // 存的比账户里的多：什么都不变，底下说清为什么
        XCTAssertTrue(s.deposit(eur("5000")).isEmpty)
        XCTAssertEqual(s.book, before)
        XCTAssertEqual(s.toast?.isError, true)
        XCTAssertEqual(s.toast?.canUndo, false)
        XCTAssertEqual(s.starDrops, 0)
        XCTAssertNil(s.ledger.lastUndoable)
    }

    func testDeleteRecategorizeAndUndoFromTheLog() {
        let s = V3State()
        let start = s.book
        let lumi = s.book.entries.first { $0.place == "Super Lumi" }!
        XCTAssertTrue(s.change("归好了", kind: .categorize) { try $0.recategorize(entry: lumi.id, emoji: "🛒", name: "超市", always: true) })
        XCTAssertEqual(s.book.entries.first { $0.id == lumi.id }?.name, "超市")
        let afterFirst = s.book
        let coffee = s.book.today.first { $0.name == "咖啡" }!
        XCTAssertTrue(s.change("删掉了", kind: .remove) { try $0.delete(entry: coffee.id) })
        XCTAssertEqual(s.book.month.left, eur("979,81"))
        XCTAssertEqual(s.book.account("现金")?.balance, eur("88,20"))
        s.undo()
        XCTAssertEqual(s.book, afterFirst)
        // 在改动记录里撤销更早的一条：它后面的也一起撤回
        s.record(QuickPhrase(name: "打车", emoji: "🚕", amount: eur("15")), account: "日常卡")
        let first = s.ledger.changes.first { $0.kind == .categorize && !$0.undone && s.ledger.canUndo($0.id) }!
        s.undo(change: first.id)
        XCTAssertEqual(s.book, start)
    }

    func testUndoMemoryDeletionFromFileBackedChangeLogAfterReopening() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SQLiteLedgerStore(url: dir.appendingPathComponent("ledger.sqlite"))
        var ledger = Ledger.fresh
        try ledger.remember(kind: .topic, title: "花店营业时间", text: "周五下午开门", author: "测试")
        try ledger.remember(kind: .topic, title: "纸袋", text: "小号放在柜台", author: "测试")
        let first = ledger.memories[0].id
        let second = ledger.memories[1].id
        try store.save(ledger)
        let writer = LedgerModel(store: store)
        let writing = V3State(model: writer)
        XCTAssertTrue(writing.change("删掉了", kind: .remove) { try $0.removeMemo(first) })
        XCTAssertTrue(writing.change("删掉了", kind: .remove) { try $0.removeMemo(second) })
        XCTAssertTrue(writer.ledger.memories.isEmpty)

        let model = LedgerModel(store: store)
        let state = V3State(model: model)
        let deletions = Array(state.changeHistory.prefix(2))
        XCTAssertTrue(deletions.allSatisfy { state.canUndoFromLog($0.id) })
        let older = try XCTUnwrap(deletions.last)
        state.undo(change: older.id)
        XCTAssertEqual(state.book.memos.map(\.id), [first])
        XCTAssertEqual(try store.load().memories.map(\.id), [first])
        XCTAssertTrue(state.changeHistory.first { $0.id == older.id }?.undone == true)
        XCTAssertFalse(state.canUndoFromLog(older.id))

        let newer = try XCTUnwrap(deletions.first)
        state.undo(change: newer.id)
        XCTAssertEqual(Set(try store.load().memories.map(\.id)), Set([first, second]))
        XCTAssertFalse(state.canUndoFromLog(newer.id))
        XCTAssertFalse(state.canUndoFromLog(try XCTUnwrap(state.changeHistory.first?.id)))
    }

    func testChangeLogHidesUndoWhenLaterChangeTouchesTheSameMemory() throws {
        let model = LedgerModel(store: InMemoryLedgerStore(.fresh))
        let first = try model.edit { try $0.remember(kind: .topic, title: "纸袋", text: "放在柜台", author: "测试") }
        let second = try model.edit { try $0.remember(kind: .topic, title: "纸袋", text: "小号已经用完", author: "测试") }
        let state = V3State(model: model)
        XCTAssertFalse(state.canUndoFromLog(first.id))
        XCTAssertTrue(state.canUndoFromLog(second.id))
        state.undo(change: second.id)
        XCTAssertTrue(state.canUndoFromLog(first.id))
    }

    func testShopDayFixedCostAndTransfer() {
        let s = V3State()
        let shop = s.book.account("小店账户")!.balance
        XCTAssertTrue(s.change("记好了") { try $0.recordShopDay(18, cash: self.eur("74"), card: self.eur("112")) })
        XCTAssertEqual(s.book.shopDays.first { $0.day == 18 }?.total, eur("186"))
        XCTAssertEqual(s.book.account("小店账户")?.balance, shop + eur("112"), "刷卡的进店的银行卡")
        XCTAssertEqual(s.book.account("店里现金")?.balance, eur("314"), "现金进店里现金")
        // 改同一天：只算差的
        XCTAssertTrue(s.change("改好了") { try $0.recordShopDay(18, cash: self.eur("74"), card: self.eur("100")) })
        XCTAssertEqual(s.book.account("小店账户")?.balance, shop + eur("100"))
        XCTAssertFalse(s.change("记好了") { try $0.recordShopDay(25, cash: self.eur("10"), card: .zero) }, "还没到的日子记不了")
        XCTAssertEqual(s.book.fixedTotal, eur("1790"))
        XCTAssertTrue(s.change("加好了") { try $0.addFixedCost(name: "店面保险", amount: self.eur("35"), day: 12, account: "店里现金") })
        XCTAssertEqual(s.book.fixedTotal, eur("1825"))
        let net = s.book.totals.net
        XCTAssertTrue(s.change("转好了") { try $0.transferBetweenSides(self.eur("300"), toHome: true, shopAccount: "小店账户", homeAccount: "日常卡") })
        XCTAssertEqual(s.book.totals.net, net + eur("300"), "店里拿回家 300：生活这边多 300")
        XCTAssertEqual(s.book.account("小店账户")?.balance, shop + eur("100") - eur("300"), "店里少 300")
    }

    func testMemoryCategoriesAndAccounts() {
        let s = V3State()
        let n = s.book.memos.count
        XCTAssertTrue(s.change("记下了") { try $0.remember(.rule, topic: "转给妈妈的钱", line: "明年 1 月起每月多转 50 €") })
        XCTAssertEqual(s.book.memos.count, n, "已经有这个话题：加在它下面，不另开一条")
        XCTAssertEqual(s.book.memos.first { $0.topic == "转给妈妈的钱" }?.lines.count, 2)
        let cafe = s.book.memos.first { $0.topic == "Café Nube" }!
        XCTAssertTrue(s.change("删掉了") { try $0.removeMemo(cafe.id) })
        s.undo()
        XCTAssertNotNil(s.book.memos.first { $0.id == cafe.id }, "删掉能撤销")
        // 彻底忘掉：撤销也回不来
        XCTAssertTrue(s.change("改了别的") { try $0.renameBook(.biz, to: "花店") })
        s.forget(memo: cafe.id)
        s.undo()
        XCTAssertNil(s.book.memos.first { $0.id == cafe.id })
        XCTAssertEqual(s.book.shopName, "晴空小花店")

        // 分类改成已有的名字 = 并成一个，流水一起改
        XCTAssertTrue(s.change("并好了") { try $0.editCategory("咖啡", newName: "餐饮", emoji: "☕") })
        XCTAssertFalse(s.book.categories.contains { $0.name == "咖啡" })
        XCTAssertEqual(s.book.today.first { $0.place == "Café Nube" }?.name, "餐饮")

        // 账户：改名流水跟着改；有流水的不能删
        XCTAssertTrue(s.change("存好了") { try $0.editAccount("现金", newName: "钱包", balance: self.eur("90"), secret: false) })
        XCTAssertEqual(s.book.today.first { $0.place == "Café Nube" }?.account, "钱包")
        XCTAssertFalse(s.change("删掉了") { try $0.removeAccount("钱包") })
        XCTAssertEqual(s.toast?.isError, true)
    }

    func testDeleteEverythingKeepsABackupAndEmptyBookDoesNotBreak() {
        let s = V3State()
        let before = s.book
        let backups = s.backups.count
        s.deleteEverything()
        XCTAssertTrue(s.book.isEmpty)
        XCTAssertEqual(s.backups.count, backups + 1)
        XCTAssertEqual(s.book.totals.net, .zero)
        XCTAssertFalse(s.book.memos.isEmpty, "记忆不删")
        // 空账本上常用的数都能算，不出错
        _ = s.book.journey.remainingToNext; _ = s.book.journey.position; _ = s.book.journey.overallFraction
        _ = s.book.journey.monthsToFinish(); _ = s.book.runway.monthsText; _ = s.book.month.perDay; _ = s.book.dailyBreakEven
        XCTAssertFalse(s.depositAndCelebrate(eur("20")), "空账本里存不了，但不崩")
        s.restore(s.backups[0].id)
        XCTAssertEqual(s.book, before)
    }

    func testInMemoryDemoWipeReportsThatItHasNoBackup() {
        let model = LedgerModel.demo()
        let state = V3State(model: model)
        XCTAssertEqual(state.settingsLedgerLabel, "示例账本")
        XCTAssertEqual(model.wipeBackupNotice, tr("这个账本无法备份，删除后无法恢复。"))
        state.wipeEverything()
        XCTAssertTrue(model.ledger.transactions.isEmpty)
        XCTAssertTrue(model.backups.isEmpty)
        XCTAssertEqual(state.toast?.text, "已删除全部数据。示例账本没有备份")
    }

    func testWipeAndRestoreFileBackedDemo() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SQLiteLedgerStore(url: dir.appendingPathComponent("ledger.sqlite"))
        try store.save(DemoData.make())
        let model = LedgerModel(store: store)
        let state = V3State(model: model)
        let before = model.ledger
        XCTAssertEqual(state.settingsLedgerLabel, "示例账本")
        XCTAssertEqual(model.wipeBackupNotice, tr("删之前自动备份，删错了能在这一页恢复。"))

        state.wipeEverything()
        XCTAssertTrue(model.ledger.wipeCount(.everything).isEmpty)
        let backup = try XCTUnwrap(model.backups.first)
        state.restoreBackup(backup)
        XCTAssertEqual(model.ledger.transactions, before.transactions)
        XCTAssertEqual(try store.load().memories, before.memories)
        XCTAssertEqual(model.backups.count, 2)

        try FileManager.default.removeItem(at: backup.url)
        state.restoreBackup(backup)
        XCTAssertEqual(state.toast?.isError, true)
        XCTAssertEqual(try store.load().transactions, before.transactions)
    }

    func testLegacyJSONLedgerCanBeRestoredAfterWipe() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let legacy = JSONFileLedgerStore(url: dir.appendingPathComponent("old/ledger.json"))
        let primary = SQLiteLedgerStore(url: dir.appendingPathComponent("new/ledger.sqlite"))
        try legacy.save(Ledger(books: [], accounts: [Account(id: "fake", name: "测试账户", kind: .bank)], transactions: [], changes: []))
        let store = MigratingStore(primary: primary, legacy: legacy)
        let model = LedgerModel(store: store)
        let before = model.ledger

        try model.wipe(.everything)
        let backup = try XCTUnwrap(model.backups.first)
        XCTAssertEqual(backup.url.deletingLastPathComponent().resolvingSymlinksInPath(),
                       LedgerBackup.folder(for: primary.url).resolvingSymlinksInPath())
        XCTAssertEqual(backup.url.pathExtension, "json")
        try model.restore(backup)
        XCTAssertEqual(try primary.load().accounts, before.accounts)
    }

    func testSubscriptionCycleInstallmentQueuedGoalAndCapitalTotal() {
        let s = V3State()
        let monthly = s.book.subscriptionsMonthly
        XCTAssertTrue(s.change("加好了") { try $0.addSubscription(name: "域名", amount: self.eur("24"), note: "每年扣", forWork: true, cycle: 3) })
        XCTAssertEqual(s.book.subscriptionsMonthly, monthly + eur("2"), "一年 24 € 折成每月 2 €")
        let owe = s.book.totals.owe
        XCTAssertTrue(s.change("记上了") { try $0.addInstallment(name: "新冰箱", total: self.eur("600"), periods: 12, paid: 2, day: 8) })
        XCTAssertEqual(s.book.totals.owe, owe + eur("500"))
        XCTAssertEqual(s.book.upcoming.last?.amount, eur("50"))
        XCTAssertFalse(s.change("记上了") { try $0.addInstallment(name: "沙发", total: self.eur("600"), periods: 12, paid: 12, day: 8) })
        XCTAssertTrue(s.change("存成目标了") { try $0.queueGoal(name: "攒够 6 个月底气", total: self.eur("5160")) })
        XCTAssertEqual(s.book.nextGoals.first?.note, "排在「换新电脑」后面")
        XCTAssertEqual(s.book.journey.name, "换新电脑", "现在这条路不动")
        s.undo()
        XCTAssertTrue(s.book.nextGoals.isEmpty)
        XCTAssertTrue(s.change("存好了") { try $0.setCapitalTotal(self.eur("32000")) })
        XCTAssertEqual(s.book.capitalTotal, eur("32000"))
    }

    func testWhichSidesShow() {
        // 三种选择各自的导航清单
        let s = V3State()
        XCTAssertEqual(s.book.visiblePages, TrialBook.lifePages + TrialBook.bizPages)
        s.mode = .life
        XCTAssertEqual(s.book.visiblePages, TrialBook.lifePages)
        XCTAssertNil(s.ledger.lastUndoable, "引导里选的只是设初值，不留记录")
        s.go(.payback)
        XCTAssertEqual(s.page, .overview, "关着的那边去不了")
        s.mode = .biz
        XCTAssertEqual(s.book.visiblePages, TrialBook.bizPages)
        XCTAssertEqual(s.side, .biz)
        XCTAssertEqual(s.page, .bizHome, "正停在被关掉的那边：跳到还开着的那边第一页")

        // 至少开一个：最后一个关不掉，什么都不变
        XCTAssertFalse(s.setSides(life: false, biz: false))
        XCTAssertEqual(s.mode, .biz)
        XCTAssertThrowsError(try { var b = s.book; try b.setSides(life: false, biz: false) }())

        // 关了再开，数据还在；设置里改的能撤销
        let shop = s.book.shopDays, entries = s.book.entries
        XCTAssertTrue(s.setSides(life: true, biz: false))
        XCTAssertEqual(s.page, .overview)
        XCTAssertEqual(s.book.shopDays, shop)
        XCTAssertTrue(s.setSides(life: true, biz: true))
        XCTAssertEqual(s.book.shopDays, shop)
        XCTAssertEqual(s.book.entries, entries)
        s.undo()
        XCTAssertEqual(s.mode, .life)
    }

    /// 只用编的假密钥和内存里的假钥匙串，不碰真的钥匙串。
    func testOwnAPIKeySaveSwapDelete() {
        let s = V3State()
        let store = MemorySecretStore()
        s.keyStore = store
        XCTAssertNil(s.apiProvider)
        XCTAssertFalse(s.saveAPIKey("   ", provider: .anthropic))
        XCTAssertEqual(s.toast?.isError, true)
        XCTAssertTrue(s.saveAPIKey(" sk-demo-000 ", provider: .anthropic))
        XCTAssertEqual(s.apiProvider, .anthropic)
        XCTAssertEqual(s.ai, V3State.aiOwnAPI)
        XCTAssertEqual(store.peek("anthropic"), "sk-demo-000")
        // 密钥不进账本、不进改动记录、不进提示条
        XCTAssertNil(s.ledger.lastUndoable)
        XCTAssertFalse(s.ledger.changes.contains { $0.summary.contains("sk-demo") })
        XCTAssertFalse(s.toast?.text.contains("sk-demo") ?? true)
        // 换一家：原来那家的删掉
        XCTAssertFalse(s.saveAPIKey("sk-demo-111", provider: .custom, address: "http://example.com"), "自定义地址要 https")
        XCTAssertTrue(s.saveAPIKey("sk-demo-111", provider: .custom, address: "https://api.example.com/v1"))
        XCTAssertEqual(s.apiProvider, .custom)
        XCTAssertNil(store.peek("anthropic"))
        s.deleteAPIKey()
        XCTAssertNil(s.apiProvider)
        XCTAssertNil(store.peek("custom"))
        XCTAssertNil(s.ai)
    }

    func testNavOrderAndBuyFlow() {
        XCTAssertEqual(V3State.Page.life.map(\.rawValue), ["overview", "transactions", "spending", "wealth", "debts", "subscriptions", "goals", "trends", "monthly"])
        XCTAssertEqual(V3State.Page.biz.map(\.rawValue), ["bizHome", "sales", "shopFlow", "shopWealth", "fixed", "stock", "bizDebts", "payback", "checkup"])
        XCTAssertNil(V3State.Page(rawValue: "think"), "「花钱前想想」那一页没有了")
        // 先放着想想 → 进想要清单；不要了 → 钱进目标；都能撤销
        let s = V3State()
        let n = s.book.wanted.count, saved = s.book.journey.saved
        XCTAssertTrue(s.change("放进想要清单了") { try $0.addWanted(name: "降噪耳机", price: self.eur("279")) })
        XCTAssertEqual(s.book.wanted.count, n + 1)
        let w = s.book.wanted.first { $0.name == "降噪耳机" }!
        s.resist(wanted: w)
        XCTAssertEqual(s.book.journey.saved, saved + eur("279"))
        s.undo(); s.undo()
        XCTAssertEqual(s.book.wanted.count, n)
        XCTAssertEqual(s.book.journey.saved, saved)
    }

    func testEmergencyIsASetting() {
        let s = V3State()
        XCTAssertEqual(s.book.emergencyAccounts.map(\.name), ["储蓄"], "示例里默认是储蓄，但只是数据")
        XCTAssertTrue(s.change("设好了") { try $0.setEmergency(accounts: ["储蓄", "现金"], months: 6) })
        XCTAssertEqual(s.book.sum(.emergency), eur("2485"))
        XCTAssertEqual(s.book.emergencyGoalMonths, 6)
        XCTAssertFalse(s.change("设好了") { try $0.setEmergency(accounts: ["换新电脑 存钱罐"], months: 3) })
        s.undo()
        XCTAssertEqual(s.book.emergencyAccounts.map(\.name), ["储蓄"])
    }

    func testAccountListsComeFromOnePlace() {
        let s = V3State()
        XCTAssertEqual(s.book.accounts(for: .pay).map(\.name), ["日常卡", "现金", "信用卡"], "能付钱的：日常的账户加信用卡；储蓄、目标罐、分期不行")
        // 新加一张卡以后，付钱、收钱、转出、转入各处都能选到
        XCTAssertTrue(s.addAccount(emoji: "💳", name: "新开的卡", note: "", balance: eur("300"), kind: .own))
        for use in [TrialBook.AccountUse.pay, .receive, .moveOut, .moveIn] {
            XCTAssertTrue(s.book.accounts(for: use).contains { $0.name == "新开的卡" }, "\(use)")
        }
        XCTAssertEqual(s.book.accounts(for: .pay, side: .biz).map(\.name), ["小店账户", "店里现金", "店的信用卡"], "店里能付钱的：店的账户加店的信用卡；贷款不行")
        // 刷信用卡：欠的变多，删掉这笔欠的变回去
        let owed = s.book.account("信用卡")!.balance
        XCTAssertTrue(s.change("记好了") { try $0.record(name: "超市", emoji: "🛒", amount: self.eur("40"), account: "信用卡") })
        XCTAssertEqual(s.book.account("信用卡")?.balance, owed + eur("40"))
        s.undo()
        XCTAssertEqual(s.book.account("信用卡")?.balance, owed)
    }

    func testTransferReadsAsFromTo() {
        let s = V3State()
        let net = s.book.totals.net
        XCTAssertTrue(s.change("转好了") { try $0.transfer(self.eur("100"), from: "日常卡", to: "储蓄") })
        XCTAssertEqual(s.book.account("储蓄")?.balance, eur("2500"))
        XCTAssertEqual(s.book.totals.net, net, "自己账户之间转，净剩不变")
        XCTAssertTrue(s.change("转好了") { try $0.transfer(self.eur("640"), from: "日常卡", to: "信用卡") }, "转给信用卡就是还款")
        XCTAssertEqual(s.book.account("信用卡")?.balance, .zero)
        let saved = s.book.journey.saved
        XCTAssertTrue(s.change("转好了") { try $0.transfer(self.eur("20"), from: "现金", to: "换新电脑 存钱罐") }, "转进目标的账户就是存一笔")
        XCTAssertEqual(s.book.journey.saved, saved + eur("20"))
        XCTAssertFalse(s.change("转好了") { try $0.transfer(self.eur("20"), from: "现金", to: "现金") }, "从和到不能是同一个")
        XCTAssertFalse(s.change("转好了") { try $0.transfer(self.eur("20"), from: "换新电脑 存钱罐", to: "现金") }, "目标罐里的钱不能这样转出来")
    }

    func testSpendSlices() {
        let b = V3State().book
        XCTAssertEqual(b.spendSliceTotal, b.month.spentTotal, "圆环和大数是同一个口径")
        XCTAssertEqual(b.spendSlices().first?.name, "房租")
        XCTAssertEqual(b.spendSlices(limit: 3).map(\.name), ["房租", "手机分期", "其他"])
        XCTAssertEqual(b.spendSlices(limit: 3).map(\.amount).reduce(.zero, +), b.spendSliceTotal)
    }

    /// 试用版的示例数据全是编的：不能出现真实的店名、银行、商户（和正式版示例数据同一张拦截单）。
    func testDemoDataHasNoRealNames() {
        let s = V3State()
        let b = s.book
        var words: [String] = [b.lifeName, b.shopName]
        words += b.accounts.flatMap { [$0.name, $0.note, $0.short] }
        words += (b.entries + b.upcoming).flatMap { [$0.name, $0.meta, $0.place, $0.account, $0.note, $0.tag] }
        words += (b.subscriptions + b.wanted + b.fixedCosts + b.purchases + b.stockEstimates + b.capital + b.shopDebts).flatMap { [$0.name, $0.note, $0.tag] }
        words += b.memos.flatMap { [$0.topic, $0.source] + $0.lines }
        words += b.letters.flatMap { [$0.title, $0.quote, $0.headline] + $0.paragraphs }
        words += b.spendByCategory.map(\.name) + b.categories.map(\.name) + [b.journey.name, b.journey.why]
        words += s.ledger.changes.flatMap { [$0.summary, $0.author] }
        words += s.aiLinks.map(\.note) + s.backups.map(\.title)
        let all = words.joined(separator: "\n").lowercased()
        for word in ["miora", "caixa", "imagin", "revolut", "mercadona", "glovo", "amazon", "netflix", "spotify", "美甲", "甲油"] {
            XCTAssertFalse(all.contains(word), "示例数据里出现了「\(word)」")
        }
    }

    func testOneBigGoalAndUpToThreeSmallOnes() {
        let s = V3State()
        XCTAssertEqual(s.book.smallGoals.count, 3)
        XCTAssertFalse(s.book.canAddSmallGoal)
        XCTAssertFalse(s.change("加上了") { try $0.addSmallGoal(name: "第四个", target: self.eur("50")) }, "最多 3 个小目标")
        XCTAssertTrue(s.toast?.text.contains("目标不在多") ?? false)
        // 存进小目标：钱从账户进目标罐，大目标不动
        let shoes = s.book.smallGoals.first { $0.name == "新跑鞋" }!
        let saved = s.book.journey.saved
        XCTAssertTrue(s.change("存好了") { try $0.depositSmall(shoes.id, amount: self.eur("35"), from: "日常卡") })
        XCTAssertNil(s.book.smallGoals.first { $0.id == shoes.id }, "存够了：从小目标里拿走")
        XCTAssertEqual(s.book.finishedGoals.first?.name, "新跑鞋", "收进走完的路")
        XCTAssertEqual(s.book.finishedGoals.first?.total, eur("95"))
        XCTAssertEqual(s.book.sum(.goal), s.book.goalMoney, "目标罐 = 还在走的目标已存之和")
        XCTAssertEqual(s.book.journey.saved, saved)
        XCTAssertTrue(s.book.canAddSmallGoal, "存够了的不算，位置空出来了")
        // 设成大目标：原来的大目标变成小目标
        let trip = s.book.smallGoals.first { $0.name == "周末短途旅行" }!
        XCTAssertTrue(s.change("换好了") { try $0.promoteSmallGoal(trip.id) })
        XCTAssertEqual(s.book.journey.name, "周末短途旅行")
        XCTAssertEqual(s.book.journey.saved, eur("120"))
        XCTAssertTrue(s.book.smallGoals.contains { $0.name == "换新电脑" && $0.saved == saved })
        s.undo()
        XCTAssertEqual(s.book.journey.name, "换新电脑")
        // 删小目标：存的钱回日常卡
        let daily = s.book.account("日常卡")!.balance
        let gift = s.book.smallGoals.first { $0.name == "给妈妈的生日礼物" }!
        XCTAssertTrue(s.change("删掉了") { try $0.removeSmallGoal(gift.id) })
        XCTAssertEqual(s.book.account("日常卡")?.balance, daily + eur("15"))
    }

    func testHoldBackAndSavedPhraseDoNotAssumeCoffee() {
        let s = V3State()
        XCTAssertNil(s.book.smallHabit, "示例流水里没有买过 3 次以上的小东西：不瞎猜")
        XCTAssertEqual(s.book.savedPhrase(eur("86")), "等于少花 3 天的零花")
        // 常买奶茶的人，说的就是奶茶
        s.patch { b in
            for d in [1, 3, 5, 8] { _ = try? b.record(name: "奶茶", emoji: "🧋", amount: self.eur("4,50"), account: "现金", place: "茶铺", daysAgo: d) }
        }
        XCTAssertEqual(s.book.smallHabit?.name, "茶铺")
        XCTAssertEqual(s.book.savedPhrase(eur("18")), "等于少买 4 次茶铺")
        let saved = s.book.journey.saved, resisted = s.book.journey.resisted
        XCTAssertTrue(s.change("算你忍住一次") { try $0.holdBack(name: "", amount: self.eur("4,50")) })
        XCTAssertEqual(s.book.journey.saved, saved + eur("4,50"))
        XCTAssertEqual(s.book.journey.resisted, resisted + 1)
        XCTAssertEqual(s.book.wanted.first?.tag, "忍住了")
    }

    func testShopWorthAndShopAccounts() {
        let s = V3State()
        let w = s.book.shopWorth
        XCTAssertEqual(w.cash, eur("3919,39"), "店的银行卡 + 店里现金")
        XCTAssertEqual(w.stock, eur("2600"))
        XCTAssertEqual(w.owedToShop, eur("85"))
        XCTAssertEqual(w.owes, eur("8900"), "贷款 8.400 + 信用卡 180 + 欠供货商 320")
        XCTAssertEqual(w.net, eur("-2295,61"))
        XCTAssertEqual(w.monthsText, "2,2")
        XCTAssertEqual(s.book.totals.have, eur("4815,61"), "生活家底的「一共有」不含店里的钱")
        XCTAssertEqual(s.book.totals.owe, eur("1840"), "店里欠的不算进生活的欠款")
        // 店里新加一张卡：家底、记账选账户、两边转钱都看得到
        XCTAssertTrue(s.change("加好了") { try $0.addShopAccount(emoji: "🏪", name: "店的第二张卡", balance: self.eur("500"), owes: false) })
        XCTAssertEqual(s.book.shopWorth.cash, eur("4419,39"))
        XCTAssertTrue(s.book.accounts(for: .pay, side: .biz).contains { $0.name == "店的第二张卡" })
        XCTAssertTrue(s.book.accounts(for: .receive, side: .biz).contains { $0.name == "店的第二张卡" })
        XCTAssertFalse(s.book.accounts(for: .pay, side: .life).contains { $0.name == "店的第二张卡" }, "店的卡不出现在生活的记一笔里")
        XCTAssertTrue(s.change("加好了") { try $0.addShopAccount(emoji: "🏦", name: "设备贷款", balance: self.eur("1000"), owes: true) })
        XCTAssertEqual(s.book.shopWorth.owes, eur("9900"))
        // 能删（没流水的），至少留一个放钱的
        XCTAssertTrue(s.change("删掉了") { try $0.removeAccount("店的第二张卡") })
        s.undo()
        XCTAssertNotNil(s.book.account("店的第二张卡"))
    }

    /// 用假的验证器，不弹系统的框。
    func testLockTurnsOnLocksAndUnlocks() async {
        let s = V3State()
        XCTAssertFalse(s.lockPolicy.enabled, "默认不上锁")
        s.lockIfNeeded(.launch)
        XCTAssertFalse(s.locked)
        // 验证没过：开关不变
        s.authenticator = V3FakeAuthenticator(ok: false)
        let refused = await s.setLock(enabled: true)
        XCTAssertFalse(refused)
        XCTAssertFalse(s.lockPolicy.enabled)
        s.authenticator = V3FakeAuthenticator(ok: true)
        let turnedOn = await s.setLock(enabled: true)
        XCTAssertTrue(turnedOn)
        s.setLock(grace: 60)
        // 启动就锁；锁上时小窗、聊天都收起来
        s.showAdd = true; s.chatOpen = true
        s.lockIfNeeded(.launch)
        XCTAssertTrue(s.locked)
        XCTAssertFalse(s.showAdd)
        XCTAssertFalse(s.chatOpen)
        // 验证失败或取消：停在锁屏
        s.authenticator = V3FakeAuthenticator(ok: false)
        await s.unlock()
        XCTAssertTrue(s.locked)
        s.authenticator = V3FakeAuthenticator(ok: true)
        await s.unlock()
        XCTAssertFalse(s.locked)
        // 离开不到 1 分钟不锁，超过才锁
        s.awaySince = Date().addingTimeInterval(-20); s.appCameBack()
        XCTAssertFalse(s.locked)
        s.awaySince = Date().addingTimeInterval(-90); s.appCameBack()
        XCTAssertTrue(s.locked)
    }

    func testGoingToBizSwitchesSide() {
        let s = V3State()
        s.go(.payback)
        XCTAssertEqual(s.side, .biz)
        s.switchSide(.life)
        XCTAssertEqual(s.page, .overview)
    }
}
#endif
