#if os(macOS)
import FinanceCore
import SwiftUI

extension V3State {
    var showsMCPStatus: Bool { model?.usesSampleData == false || mcpAccess != nil }

    func checkMCP() async {
        guard !checkingMCP, let model, !model.usesSampleData else { return }
        guard let command = BundledFin.path, let url = model.ledgerFileURL else {
            mcpAccess = .unreachable
            mcpCheckedAt = Date()
            return
        }
        checkingMCP = true
        defer { checkingMCP = false }
        let result = await Task.detached(priority: .utility) {
            AIConnector.probeMCP(command: command, ledgerURL: url)
        }.value
        guard !Task.isCancelled, model.ledgerFileURL == url else { return }
        mcpAccess = result
        mcpCheckedAt = Date()
    }

    func monitorMCP() async {
        guard model?.usesSampleData == false else {
            mcpAccess = nil
            mcpCheckedAt = nil
            return
        }
        mcpAccess = nil
        mcpCheckedAt = nil
        while !Task.isCancelled {
            await checkMCP()
            do { try await Task.sleep(for: .seconds(mcpAccess == nil ? 1 : 60)) }
            catch { return }
        }
    }

    var mcpStatusTitle: String {
        switch mcpAccess {
        case .readable: "MCP 在线"
        case .permissionDenied: "MCP 权限受限"
        case .missingLedger: "MCP 等待账本"
        case .unreadable: "MCP 账本读不了"
        case .unreachable: "MCP 未响应"
        case nil: checkingMCP ? "MCP 检测中" : "MCP 待检测"
        }
    }

    var mcpStatusDetail: String {
        switch mcpAccess {
        case .readable: "本机 fin mcp 已响应，当前账本可读。"
        case .permissionDenied: "本机 MCP 已响应，但 macOS 拒绝它读取账本。检查账本目录的访问权限后再检测。"
        case .missingLedger: "本机 MCP 已响应。账本可能还没保存，或仍在从 iCloud 下载。"
        case .unreadable: "本机 MCP 已响应，但无法读取当前账本。"
        case .unreachable: "没有收到本机记账服务的回应。重开夏夏账本后再检测。"
        case nil: "检测本机记账服务能否启动和读取当前账本。"
        }
    }

    var mcpStatusTint: Color {
        if mcpAccess == .readable { return V3.green }
        return mcpAccess == nil ? V3.dash : V3.gold
    }
}

struct V3MCPStatusSection: View {
    @Environment(V3State.self) private var state

    var body: some View {
        V3SetGroup(title: "本机 MCP", note: "这里检测这台 Mac。各 AI 会话的调用记录在下方。") {
            V3SetRow(title: state.mcpStatusTitle, sub: state.mcpStatusDetail, detail: state.mcpStatusDetail, line: false) {
                Button(state.checkingMCP ? "检测中…" : "立即检测") {
                    Task { await state.checkMCP() }
                }
                .buttonStyle(.v3(.ghost, .small))
                .disabled(state.checkingMCP)
            }
            if let checked = state.mcpCheckedAt {
                Text("上次检测 \(checked.formatted(date: .abbreviated, time: .shortened))")
                    .font(V3.font(12, .regular))
                    .foregroundStyle(V3.ink2)
            }
        }
    }
}
#endif
