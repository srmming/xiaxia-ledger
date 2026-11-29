#if os(macOS)
@testable import FinanceCore
import Foundation
import XCTest

/// 对话栏在后台调用本机 AI 命令行：参数、环境、输出解析、给 AI 的话。
final class ChatRunnerTests: XCTestCase {
    func testArguments() {
        let c = ChatEngine.claude.arguments(prompt: "午饭 12 欧", resume: "abc")
        XCTAssertEqual(Array(c.prefix(2)), ["-p", "午饭 12 欧"])
        XCTAssertTrue(c.contains("--allowedTools") && c.contains("mcp__xiaxia-ledger"))
        XCTAssertEqual(Array(c.suffix(2)), ["--resume", "abc"])
        XCTAssertFalse(ChatEngine.claude.arguments(prompt: "x", resume: nil).contains("--resume"))
        XCTAssertEqual(ChatEngine.codex.arguments(prompt: "x", resume: nil), ["exec", "--skip-git-repo-check", "x"])
        XCTAssertEqual(ChatEngine.hermes.arguments(prompt: "x", resume: nil), ["-z", "x", "-t", "xiaxia-ledger"])
    }

    /// 选了模型才加参数；没选（跟随默认）不加，用的就是用户在那个 AI 里自己设的模型。
    func testModelChoice() throws {
        let c = ChatEngine.claude.arguments(prompt: "x", resume: nil, model: "sonnet")
        let i = try XCTUnwrap(c.firstIndex(of: "--model"))
        XCTAssertEqual(c[i + 1], "sonnet")
        XCTAssertFalse(ChatEngine.claude.arguments(prompt: "x", resume: nil).contains("--model"))
        XCTAssertEqual(ChatEngine.codex.arguments(prompt: "x", resume: nil, model: "some-model"),
                       ["exec", "--skip-git-repo-check", "--model", "some-model", "x"])
        XCTAssertEqual(ChatEngine.hermes.arguments(prompt: "x", resume: nil, model: "y"), ["-z", "x", "-t", "xiaxia-ledger"])
        XCTAssertEqual(ChatEngine.claude.models().map(\.id), ["fable", "opus", "sonnet", "haiku"])

        // 读各家自己的设置：默认模型、Codex 用过的模型（假的主目录，名字都是编的）。
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("chat-model-\(UUID().uuidString)")
        let fm = FileManager.default
        for d in [".claude", ".codex", ".hermes"] { try fm.createDirectory(at: home.appendingPathComponent(d), withIntermediateDirectories: true) }
        defer { try? fm.removeItem(at: home) }
        XCTAssertNil(ChatEngine.claude.defaultModel(home: home.path))
        try Data(#"{"model": "claude-sonnet-9"}"#.utf8).write(to: home.appendingPathComponent(".claude/settings.json"))
        XCTAssertEqual(ChatEngine.claude.defaultModel(home: home.path), "Sonnet")
        try Data("model = \"model-a\"\nmodel_reasoning_effort = \"high\"\n\n[profiles.fast]\nmodel = 'model-b'\n[profiles.again]\nmodel = \"model-a\"\n".utf8)
            .write(to: home.appendingPathComponent(".codex/config.toml"))
        XCTAssertEqual(ChatEngine.codex.defaultModel(home: home.path), "model-a")
        XCTAssertEqual(ChatEngine.codex.configuredEffort(home: home.path), .high)
        XCTAssertEqual(ChatEngine.codex.models(home: home.path).map(\.id), ["model-b"])   // model-a 就是默认，不再列
        try Data("model:\n  default: model-h\n  provider: x\ntoolsets: []\n".utf8).write(to: home.appendingPathComponent(".hermes/config.yaml"))
        XCTAssertEqual(ChatEngine.hermes.defaultModel(home: home.path), "model-h")
        XCTAssertTrue(ChatEngine.hermes.models(home: home.path).isEmpty)
    }

    func testCodexCatalogExposesVisibleModelsAndTheirEfforts() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let config = home.appendingPathComponent(".codex")
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try "model = \"example\"\n[profiles.custom]\nmodel = \"personal\"\n".write(
            to: config.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8
        )
        let cache = """
        {"models":[
          {"slug":"example","display_name":"Example","visibility":"list",
           "supported_reasoning_levels":[{"effort":"high"},{"effort":"ultra"},{"effort":"unrecognized"}]},
          {"slug":"hidden","display_name":"Hidden","visibility":"hide"}
        ]}
        """
        try cache.write(to: config.appendingPathComponent("models_cache.json"), atomically: true, encoding: .utf8)
        let available = ChatEngine.codex.models(home: home.path, includeCatalog: true)
        XCTAssertEqual(available.map(\.id), ["example", "personal"])
        XCTAssertEqual(available.first?.name, "Example")
        XCTAssertEqual(ChatEngine.codex.efforts(model: nil, home: home.path), [.high, .ultra])
        XCTAssertTrue(ChatEngine.codex.efforts(model: "personal", home: home.path).isEmpty)
        XCTAssertEqual(ChatEngine.claude.arguments(prompt: "test", resume: nil, effort: .high).suffix(2), ["--effort", "high"])
        XCTAssertFalse(ChatEngine.hermes.arguments(prompt: "test", resume: nil, effort: .high).contains("--effort"))
    }

    func testAskPassesModelEffortAndLedgerToCodex() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = folder.appendingPathComponent("codex")
        let ledger = folder.appendingPathComponent("fixture.sqlite")
        let fin = folder.appendingPathComponent("示例 App/fin").path
        let source = """
        #!/bin/sh
        printf '%s\\n' "$@" "$XIAXIA_LEDGER_PATH"
        """
        try source.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let run = UUID()
        let guardFile = FileManager.default.temporaryDirectory.appendingPathComponent("xiaxia-chat-\(run.uuidString)/turn.json")
        let reply = await ChatRunner.ask(.codex, prompt: "fixture question", executable: script.path,
                                         fin: fin, model: "example", effort: .high, ledgerPath: ledger.path,
                                         userMessages: ["fixture lunch 4.25"], runID: run, workingDirectory: folder, timeout: 10)
        XCTAssertFalse(FileManager.default.fileExists(atPath: guardFile.path))
        XCTAssertFalse(reply.isError, reply.text)
        XCTAssertEqual(reply.text.components(separatedBy: "\n"), [
            "--ask-for-approval", "never", "exec", "--skip-git-repo-check",
            "-c", #"mcp_servers.xiaxia-ledger.default_tools_approval_mode="approve""#,
            "--ignore-user-config", "--ignore-rules", "--sandbox", "read-only", "--ephemeral",
            "--disable", "plugins", "--disable", "apps", "--disable", "shell_tool", "--disable", "hooks",
            "-c", "mcp_servers.xiaxia-ledger.command=\"\(fin)\"",
            "-c", "mcp_servers.xiaxia-ledger.args=[\"mcp\",\"--ledger\",\"\(ledger.path)\",\"--chat-guard\",\"\(guardFile.path)\"]",
            "--model", "example", "-c", "model_reasoning_effort=\"high\"",
            "fixture question", ledger.path
        ])
    }

    func testPinnedChatToolsHaveNonInteractiveApprovalPolicies() throws {
        let codex = ChatEngine.codex.arguments(prompt: "fixture", resume: nil, fin: "/fixture/fin",
                                                ledgerPath: "/fixture/ledger.json", chatGuardPath: "/fixture/turn.json")
        XCTAssertTrue(zip(codex, codex.dropFirst()).contains { $0 == "--ask-for-approval" && $1 == "never" })
        XCTAssertTrue(codex.contains(#"mcp_servers.xiaxia-ledger.default_tools_approval_mode="approve""#))
        let claude = ChatEngine.claude.arguments(prompt: "fixture", resume: nil, fin: "/fixture/fin",
                                                 ledgerPath: "/fixture/ledger.json", chatGuardPath: "/fixture/turn.json")
        XCTAssertTrue(zip(claude, claude.dropFirst()).contains { $0 == "--permission-mode" && $1 == "dontAsk" })
        XCTAssertTrue(zip(claude, claude.dropFirst()).contains { $0 == "--allowedTools" && $1 == "mcp__xiaxia-ledger__*" })
    }

    func testPinnedCodexIgnoresUserServersAndDisablesAdditionalToolSources() {
        let args = ChatEngine.codex.arguments(prompt: "fixture question", resume: nil, fin: "/fixture/fin", ledgerPath: "/fixture/book.sqlite")
        XCTAssertTrue(args.contains("--ignore-user-config"))
        for feature in ["plugins", "apps", "shell_tool"] {
            XCTAssertTrue(zip(args, args.dropFirst()).contains { $0 == "--disable" && $1 == feature })
        }
    }

    func testClaudeGetsAppFinAsOnlyMCP() throws {
        let a = ChatEngine.claude.arguments(prompt: "x", resume: nil, fin: "/Applications/夏夏账本.app/Contents/MacOS/fin")
        let i = try! XCTUnwrap(a.firstIndex(of: "--mcp-config"))
        let obj = try! JSONSerialization.jsonObject(with: Data(a[i + 1].utf8)) as! [String: [String: [String: Any]]]
        XCTAssertEqual(obj["mcpServers"]?["xiaxia-ledger"]?["command"] as? String, "/Applications/夏夏账本.app/Contents/MacOS/fin")
        XCTAssertEqual(obj["mcpServers"]?["xiaxia-ledger"]?["args"] as? [String], ["mcp"])
        XCTAssertTrue(a.contains("--strict-mcp-config"))
        let tools = try XCTUnwrap(a.firstIndex(of: "--tools"))
        XCTAssertEqual(a[tools + 1], "")
        XCTAssertFalse(ChatEngine.claude.arguments(prompt: "x", resume: nil).contains("--mcp-config"))
    }

    func testCandidatesPreferLocalAndBun() {
        let codex = ChatEngine.candidates(.codex, home: "/Users/someone")
        XCTAssertEqual(codex.first, "/Users/someone/.local/bin/codex")
        XCTAssertLessThan(codex.firstIndex(of: "/Users/someone/.bun/bin/codex")!, codex.firstIndex(of: "/opt/homebrew/bin/codex")!)
        XCTAssertTrue(ChatEngine.candidates(.claude, home: "/h").contains("/h/.claude/local/claude"))
        XCTAssertTrue(ChatEngine.available(home: "/nonexistent-home").allSatisfy { $0.executable(home: "/nonexistent-home") != nil })
    }

    func testEnvironmentKeepsLoginAndPath() {
        let env = ChatEngine.environment(base: ["HOME": "/Users/a", "USER": "a", "SECRET_TOKEN": "x"], home: "/Users/a")
        XCTAssertEqual(env["USER"], "a")
        XCTAssertEqual(env["LOGNAME"], "a")
        XCTAssertNil(env["SECRET_TOKEN"], "别的环境变量不带过去")
        XCTAssertTrue(env["PATH"]!.hasPrefix("/Users/a/.local/bin:"))
    }

    func testParseClaudeJSON() {
        let ok = ChatRunner.parse(.claude, stdout: #"{"type":"result","is_error":false,"result":"记好了：午饭 12,00 €","session_id":"s1"}"#, stderr: "", status: 0)
        XCTAssertEqual(ok.text, "记好了：午饭 12,00 €")
        XCTAssertEqual(ok.sessionID, "s1")
        XCTAssertFalse(ok.isError)
        let login = ChatRunner.parse(.claude, stdout: #"{"is_error":true,"result":"Not logged in · Please run /login"}"#, stderr: "", status: 1)
        XCTAssertTrue(login.isError)
        XCTAssertTrue(login.text.contains("还没登录"))
    }

    func testParsePlainAndFailure() {
        XCTAssertEqual(ChatRunner.parse(.hermes, stdout: "OK\n", stderr: "", status: 0).text, "OK")
        let bad = ChatRunner.parse(.codex, stdout: "", stderr: "a\nb\nenv: node: No such file or directory", status: 127)
        XCTAssertTrue(bad.isError)
        XCTAssertTrue(bad.text.contains("127") && bad.text.contains("node"))
    }

    func testPrompt() {
        let p = ChatRunner.prompt(question: "这笔是什么", voice: "用毒舌的口吻。", aim: "每个月存下 500 €",
                                  where: "用户正在看「流水」页。", history: [(true, "你好"), (false, "你好呀")])
        XCTAssertTrue(p.contains("current_view"))
        XCTAssertTrue(p.contains("毒舌"))
        XCTAssertTrue(p.contains("每个月存下 500 €"))
        XCTAssertTrue(p.contains("用户：你好") && p.contains("夏夏：你好呀"))
        XCTAssertTrue(p.hasSuffix("用户这一句：这笔是什么"))
    }

    func testPromptCarriesPendingEntryAndRecordingRules() {
        let pending = "午饭 12,50 € · 缺账户"
        let prompt = ChatRunner.prompt(question: "现金", voice: "", aim: nil, where: "流水", history: [], pendingEntry: pending)
        XCTAssertTrue(prompt.contains("信息齐全直接记；缺的一次问完；答过的不再问"))
        XCTAssertTrue(prompt.contains("日期默认今天，凌晨说晚饭算昨天"))
        XCTAssertTrue(prompt.contains("待补全的记账信息：\n\(pending)"))
        XCTAssertTrue(prompt.hasSuffix("用户这一句：现金"))
    }

    func testClaudeLaunchPinsLedgerAndCopiesPathIntoMCPEnvironment() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = folder.appendingPathComponent("claude")
        let ledgerPath = folder.appendingPathComponent(#"演示 "2"\book.sqlite"#).path
        let fin = folder.appendingPathComponent("示例 App/fin").path
        try """
        #!/bin/sh
        while [ "$#" -gt 0 ]; do
          if [ "$1" = "--mcp-config" ]; then
            printf '%s' "$2" > config.json
            printf '%s' '{"result":"OK"}'
            exit
          fi
          shift
        done
        exit 1
        """.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let run = UUID()
        let guardFile = FileManager.default.temporaryDirectory.appendingPathComponent("xiaxia-chat-\(run.uuidString)/turn.json")
        let legacy = folder.appendingPathComponent("old.json").path
        let reply = await ChatRunner.ask(.claude, prompt: "fixture question", executable: script.path,
                                         fin: fin, ledgerPath: ledgerPath, legacyLedgerPath: legacy,
                                         userMessages: ["fixture lunch 4.25"], runID: run, workingDirectory: folder, timeout: 10)
        XCTAssertFalse(FileManager.default.fileExists(atPath: guardFile.path))
        XCTAssertFalse(reply.isError, reply.text)
        let data = try Data(contentsOf: folder.appendingPathComponent("config.json"))
        let config = try JSONSerialization.jsonObject(with: data) as? [String: [String: [String: Any]]]
        let server = try XCTUnwrap(config?["mcpServers"]?["xiaxia-ledger"])
        XCTAssertEqual(server["command"] as? String, fin)
        XCTAssertEqual(server["args"] as? [String], ["mcp", "--ledger", ledgerPath, "--legacy-ledger", legacy, "--chat-guard", guardFile.path])
        XCTAssertEqual(server["env"] as? [String: String], ["XIAXIA_LEDGER_PATH": ledgerPath])
    }

    func testHermesRefusesNonDefaultLedgerBeforeLaunching() async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let reply = await ChatRunner.ask(.hermes, prompt: "fixture question", executable: "/usr/bin/true",
                                         ledgerPath: folder.appendingPathComponent("demo.sqlite").path,
                                         workingDirectory: folder, timeout: 10)
        XCTAssertTrue(reply.isError)
        XCTAssertTrue(reply.text.contains("Hermes") && reply.text.contains("默认账本"), reply.text)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testHermesRefusalUsesTheAppLanguage() async {
        let language = L10n.choice
        defer { L10n.choice = language }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        for (choice, prefix) in [(AppLanguage.en, "Hermes only works"), (.es, "Hermes solo funciona")] {
            L10n.choice = choice
            let reply = await ChatRunner.ask(.hermes, prompt: "fixture question", executable: "/usr/bin/true",
                                             ledgerPath: folder.appendingPathComponent("demo.sqlite").path,
                                             workingDirectory: folder, timeout: 10)
            XCTAssertTrue(reply.isError)
            XCTAssertTrue(reply.text.hasPrefix(prefix), reply.text)
        }
    }

    func testChatRefusesMissingPathBeforeLaunching() async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let reply = await ChatRunner.ask(.codex, prompt: "fixture question", executable: "/usr/bin/true",
                                         fin: "/fake/bundled/fin", ledgerPath: nil, workingDirectory: folder, timeout: 10)
        XCTAssertTrue(reply.isError)
        XCTAssertTrue(reply.text.contains("账本路径"), reply.text)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    func testChatRefusesMissingBundledFinBeforeLaunching() async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let reply = await ChatRunner.ask(.claude, prompt: "fixture question", executable: "/usr/bin/true",
                                         ledgerPath: folder.appendingPathComponent("demo.sqlite").path,
                                         workingDirectory: folder, timeout: 10)
        XCTAssertTrue(reply.isError)
        XCTAssertTrue(reply.text.contains("fin"), reply.text)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path))
    }

    /// 日志不能记下提问：三家参数里提问的位置都不一样。
    func testLogRedactsPromptWherever() {
        let q = "系统提示……用户：我这个月花了多少"
        for engine in [ChatEngine.claude, .codex, .hermes] {
            let shown = ChatRunner.redacted(engine.arguments(prompt: q, resume: nil), prompt: q)
            XCTAssertFalse(shown.contains(q), "\(engine) 的日志里有提问原文")
            XCTAssertTrue(shown.contains("<提问>"))
        }
        XCTAssertTrue(ChatRunner.redacted(ChatEngine.hermes.arguments(prompt: q, resume: nil), prompt: q).contains("xiaxia-ledger"))
    }

    func testHermesLaunchPassesThePerRunAuthorToItsConfiguredMCPEnvironment() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let script = home.appendingPathComponent("hermes")
        try "#!/bin/sh\necho \"$XIAXIA_MCP_RUN_AUTHOR\"\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let fixture = try XCTUnwrap(ledgerFileURL(LedgerStores.unoverriddenDefaultStore())).path
        let run = UUID()
        // 假命令仅回显环境变量，不打开默认账本。
        let reply = await ChatRunner.ask(.hermes, prompt: "fixture", executable: script.path, ledgerPath: fixture,
                                         runID: run, workingDirectory: home, timeout: 10)
        XCTAssertEqual(reply.text, ChatRunner.runAuthor(.hermes, runID: run))
    }

    /// 默认路径保持 Hermes 原有用法。假命令只回显，完全不打开这个路径。
    func testHermesStartsOnlyForTheDefaultLedger() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let bin = home.appendingPathComponent(".local/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let script = bin.appendingPathComponent("hermes")
        try "#!/bin/sh\necho \"收到：$2\"\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        XCTAssertEqual(ChatEngine.hermes.executable(home: home.path), script.path)
        let ledgerPath = try XCTUnwrap(ledgerFileURL(LedgerStores.unoverriddenDefaultStore())).path
        let reply = await ChatRunner.ask(.hermes, prompt: "你好", executable: script.path, ledgerPath: ledgerPath,
                                         workingDirectory: home, timeout: 10)
        XCTAssertFalse(reply.isError, reply.text)
        XCTAssertEqual(reply.text, "收到：你好")
    }
}
#endif
