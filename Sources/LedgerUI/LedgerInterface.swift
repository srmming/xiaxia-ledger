import Foundation
import Observation

@MainActor @Observable
final class LedgerInterface {
    nonisolated static let preferenceKey = "xiaxia.ui.newLook"
    private let defaults: UserDefaults

    var usesNewLook: Bool {
        didSet { defaults.set(usesNewLook, forKey: Self.preferenceKey) }
    }

    init(args: [String] = ProcessInfo.processInfo.arguments, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let launchChoice = Self.launchChoice(args)
        usesNewLook = launchChoice ?? Self.savedChoice(defaults)
        #if os(iOS)
        if let launchChoice { defaults.set(launchChoice, forKey: Self.preferenceKey) }
        #endif
    }

    nonisolated static func launchChoice(_ args: [String]) -> Bool? {
        guard let flag = args.firstIndex(of: "-XiaxiaNewLook") else { return nil }
        return flag + 1 >= args.count || args[flag + 1] != "0"
    }

    nonisolated static func savedChoice(_ defaults: UserDefaults) -> Bool {
        defaults.object(forKey: preferenceKey) == nil || defaults.bool(forKey: preferenceKey)
    }
}
