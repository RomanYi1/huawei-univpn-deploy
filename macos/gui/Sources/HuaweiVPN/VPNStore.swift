import SwiftUI
@MainActor final class VPNStore: ObservableObject {
    let runtime = RuntimeSetup()
    @Published var profiles: [Profile] = []
    @Published var selection: String?
    @Published var hostStates: [String:Bool] = [:]
    @Published var states: [String:String] = [:]
    @Published var busy = false
    @Published var busyID: String?
    @Published var activity = ""
    @Published var error: String?
    @Published var logText = "尚无连接记录。"
    @Published var notice = "选择一个连接，按需连接。"
    private var refreshing = false
    var selected: Profile? { profiles.first { $0.id == selection } }
    func isConnected(_ p: Profile) -> Bool { states[p.id] == "connected" }
    func load() async {
        do {
            profiles = try await Backend.call("list", as: [Profile].self)
            if !profiles.contains(where: {$0.id == selection}) { selection = profiles.first?.id }
            await refresh()
        } catch { self.error = error.localizedDescription }
    }
    func refresh() async {
        guard !refreshing else { return }; refreshing = true; defer { refreshing = false }
        if let result = try? await Backend.call("status", as: [String:String].self) { states = result }
        if let hosts = try? await Backend.call("host-status", as: [String:Bool].self) { hostStates = hosts }
        await logs()
    }
    func logs() async {
        guard let id = selection else { logText = "尚无连接记录。"; return }
        if let result = try? await Backend.call("logs", ["id":id], as: LogText.self), selection == id { logText = result.text }
    }
    func operate(_ action: String, profile: Profile) async {
        guard !busy else { return }
        busy = true; busyID = profile.id
        activity = action == "connect" ? "正在连接；如出现钥匙串或本机路由管理员授权，请在本机完成…" : action == "stop" ? "正在注销并断开…" : action == "host-enable" ? "正在启用本机直连，请完成管理员授权…" : "正在打开浏览器…"
        defer { busy = false; busyID = nil; activity = "" }
        do {
            let result = try await Backend.call(action,["id":profile.id],as:Message.self)
            notice = result.message
        } catch { self.error = error.localizedDescription; notice = error.localizedDescription }
        await refresh()
    }
    func delete(_ profile: Profile) async {
        busy = true; defer { busy = false }
        do { let result = try await Backend.call("delete",["id":profile.id],as:Message.self); notice = result.message; await load() }
        catch { self.error = error.localizedDescription }
    }
}
