import Foundation
import Security
struct Envelope<T: Decodable>: Decodable { var ok: Bool; var data: T?; var error: String? }
enum Backend {
    static func call<T: Decodable>(_ action: String, _ input: [String:String] = [:], as type: T.Type) async throws -> T {
        try await request(action, input: JSONEncoder().encode(input), as: type)
    }
    static func save(_ profile: Profile) async throws -> Profile {
        try await request("save", input: JSONEncoder().encode(profile), as: Profile.self)
    }
    static func probe(host: String, port: Int) async throws -> PinResult {
        try await request("probe", input: JSONSerialization.data(withJSONObject: ["host":host,"port":port]), as: PinResult.self)
    }
    static func request<T: Decodable>(_ action: String, input: Data, as type: T.Type) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let process = Process(), stdout = Pipe(), stdin = Pipe()
                    guard let script = Bundle.main.url(forResource: "backend", withExtension: "py") else { throw VPNError(text: "应用组件缺失，请重新安装。") }
                    let python = FileManager.default.homeDirectoryForCurrentUser
                        .appendingPathComponent("Library/Application Support/Netinfo VPN/Dependencies/runtime-1/python/bin/python3.13")
                    guard FileManager.default.isExecutableFile(atPath: python.path) else {
                        throw VPNError(text: "请先在“运行环境”中安装依赖。")
                    }
                    process.executableURL = python
                    process.arguments = ["-E", "-s", "-B", script.path, action]
                    process.standardOutput = stdout; process.standardInput = stdin
                    process.standardError = FileHandle.nullDevice
                    try process.run()
                    try stdin.fileHandleForWriting.write(contentsOf: input)
                    try stdin.fileHandleForWriting.close()
                    let bytes = stdout.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    guard let response = try? JSONDecoder().decode(Envelope<T>.self, from: bytes) else { throw VPNError(text:"本机服务没有返回有效结果，请检查运行环境。") }
                    guard response.ok, let value = response.data else { throw VPNError(text:response.error ?? "操作失败。") }
                    continuation.resume(returning: value)
                } catch { continuation.resume(throwing: error) }
            }
        }
    }
}
enum PasswordStore {
    static func add(_ password: String, account: String) throws {
        let query: [String:Any] = [kSecClass as String:kSecClassGenericPassword,
            kSecAttrService as String:"local.netinfo-vpn.accounts", kSecAttrAccount as String:account,
            kSecAttrLabel as String:"Netinfo VPN 登录密码", kSecValueData as String:Data(password.utf8)]
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw VPNError(text:"保存到钥匙串失败（\(status)）。配置未修改。") }
    }
    static func removeNew(account: String) {
        SecItemDelete([kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:"local.netinfo-vpn.accounts",kSecAttrAccount as String:account] as CFDictionary)
    }
}
