import AppKit
import SwiftUI

@MainActor
final class RuntimeSetup: ObservableObject {
    @Published private(set) var states: [String: String] = [:]
    @Published private(set) var working = false
    @Published private(set) var output = ""
    @Published private(set) var message = ""
    @Published var presented = false

    let checks = [
        ("brew", "Homebrew"), ("colima", "Colima"), ("docker", "Docker CLI"),
        ("python", "Python 3.13"), ("rosetta", "Rosetta"),
        ("vm", "Netinfo 虚拟机"), ("image", "VPN 运行镜像")
    ]

    func ready(_ key: String) -> Bool { states[key] == "ready" }
    var canConnect: Bool {
        ["colima", "docker", "python", "rosetta", "vm", "image"].allSatisfy(ready)
    }

    func refresh() async {
        await run("status")
    }

    func perform(_ action: String, arguments: [String] = []) async {
        await run(action, arguments: arguments)
    }

    private func run(_ action: String, arguments: [String] = []) async {
        guard !working else { return }
        working = true
        defer { working = false }
        if action != "status" {
            output = ""
            message = "正在处理，请保持窗口打开。"
            do {
                let result = try await Self.execute([action] + arguments) { chunk in
                    await MainActor.run { self.output = String((self.output + chunk).suffix(24_000)) }
                }
                message = result == 0 ? "操作完成，正在重新检查。" : "操作未完成（退出码 \(result)），请查看下面的日志。"
            } catch {
                message = error.localizedDescription
            }
        }

        do {
            let (code, text) = try await Self.readStatus()
            if code != 0 { throw VPNError(text: "运行环境检查失败（退出码 \(code)）。") }
            states = Dictionary(text.split(separator: "\n").compactMap { line in
                let fields = line.split(separator: "=", maxSplits: 1).map(String.init)
                return fields.count == 2 && checks.contains(where: { $0.0 == fields[0] }) ? (fields[0], fields[1]) : nil
            }, uniquingKeysWith: { first, _ in first })
            if message == "操作完成，正在重新检查。" { message = "操作完成。" }
        } catch {
            states = [:]
            message = error.localizedDescription
        }
    }

    nonisolated private static func readStatus() async throws -> (Int32, String) {
        let buffer = RuntimeOutput()
        let code = try await execute(["status"]) { await buffer.append($0) }
        return await (code, buffer.text)
    }

    nonisolated private static func execute(
        _ arguments: [String], onOutput: @escaping @Sendable (String) async -> Void
    ) async throws -> Int32 {
        guard let script = Bundle.main.url(forResource: "runtime", withExtension: "sh") else {
            throw VPNError(text: "应用缺少环境准备组件，请重新安装。")
        }
        return try await Task.detached(priority: .utility) {
            let process = Process()
            let pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = [script.path] + arguments
            process.standardOutput = pipe
            process.standardError = pipe
            process.standardInput = FileHandle.nullDevice
            try process.run()
            while true {
                let data = pipe.fileHandleForReading.availableData
                if data.isEmpty { break }
                await onOutput(String(decoding: data, as: UTF8.self))
            }
            process.waitUntilExit()
            return process.terminationStatus
        }.value
    }
}

private actor RuntimeOutput {
    private(set) var text = ""
    func append(_ value: String) { text += value }
}
