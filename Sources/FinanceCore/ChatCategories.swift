import Foundation

/// 聊天用同一套词表识别记账分类和分类查询。结果必须来自账本或界面已有的分类选项。
enum ChatCategories {
    private static let groups: [(categories: [String], words: [String])] = [
        (["餐饮", "Dining", "Restaurants", "Food", "Comida", "Restauración", "Restaurantes"],
         ["午饭", "晚饭", "早饭", "早餐", "夜宵", "外卖", "吃饭", "餐费", "饭钱", "面包", "咖啡", "奶茶",
          "lunch", "dinner", "breakfast", "coffee", "takeaway", "bakery", "comida", "cena", "desayuno", "café", "panadería"]),
        (["超市", "Groceries", "Supermarket", "Supermercado"],
         ["买菜", "groceries", "supermarket", "supermercado"]),
        (["交通", "交通运输", "Transport", "Transportation", "Transporte"],
         ["打车", "公交", "地铁", "加油", "taxi", "bus", "metro", "gasolina"]),
        (["房租", "Rent", "Alquiler"], ["租金", "rent", "alquiler"]),
        (["水电", "水电网", "Utilities", "Suministros"], ["水费", "电费"]),
        (["话费", "通讯", "Phone", "Teléfono"], ["手机费", "teléfono"]),
        (["娱乐", "Entertainment", "Ocio"], ["电影", "cinema", "cine"]),
        (["看病", "医疗", "Health", "Salud"], ["药", "médico", "farmacia"]),
        (["进货", "Stock", "Inventario"], ["进的货", "mercancía"]),
        (["工资", "Salary", "Sueldo", "Nómina"], ["发工资", "salary", "payroll", "nómina"]),
        (["营业收入", "营业额"], ["店里收了"]),
    ]

    static func named(in text: String, choices: [String]) -> String? {
        choices.filter { QuickPhrase.mentions($0, in: text) }
            .sorted { $0.count == $1.count ? $0 < $1 : $0.count > $1.count }.first
    }

    static func matching(_ item: String, suggested: String? = nil, remembered: String? = nil,
                         choices: [String], custom: [String] = []) -> String? {
        func existing(_ candidate: String?) -> String? {
            guard let candidate else { return nil }
            return choices.first { MemorySearch.key($0) == MemorySearch.key(candidate) }
        }
        if let preferred = existing(remembered) ?? existing(named(in: item, choices: custom)) { return preferred }
        if let suggested = existing(suggested) { return suggested }
        for group in groups where (group.categories + group.words).contains(where: { QuickPhrase.mentions($0, in: item) }) {
            if let matched = group.categories.lazy.compactMap({ existing($0) }).first { return matched }
        }
        return named(in: item, choices: choices)
    }

    static func displayName(_ name: String, in language: AppLanguage) -> String {
        if name == "餐饮" { return L10n.string("餐饮", in: language) }
        return name
    }
}

extension Ledger {
    func chatCategoryChoices(income: Bool, business: Bool) -> [String] {
        let used: Set<String> = income
            ? allCategoryNames(income: true)
            : Set(LedgerBridge.categories(of: self).map(\.name))
        let builtIn = income ? TrialBook.incomeCategories.map(\.name) + (business ? ["营业收入"] : [])
            : (business ? TrialBook.shopCategories.map(\.name) : [])
        return Array(used.union(builtIn).subtracting(["还没分", "未分类"])).sorted()
    }

    public func chatCategory(for item: String, suggested: String?, income: Bool, bookID: String?) -> String? {
        ChatCategories.matching(item, suggested: suggested, remembered: placeCategory(for: item),
                                choices: chatCategoryChoices(income: income, business: books.first { $0.id == bookID }?.isBusiness == true),
                                custom: profile.categories.filter { $0.income == income }.map(\.name))
    }

    public func isChatCategory(_ category: String, income: Bool, bookID: String?) -> Bool {
        chatCategoryChoices(income: income, business: books.first { $0.id == bookID }?.isBusiness == true).contains(category)
    }
}
