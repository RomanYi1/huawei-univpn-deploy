import AppKit
import SwiftUI

struct RuntimeSetupView: View {
    @ObservedObject var setup: RuntimeSetup
    @Environment(\.dismiss) private var dismiss
    @State private var confirmRosetta = false
    @State private var selectedImage: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("运行环境").font(.title2.bold())
            Text("首次使用请按下列步骤准备环境。导入镜像后即可配置账号并连接。")
                .foregroundStyle(.secondary)
            GroupBox {
                Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 10) {
                    ForEach(setup.checks, id: \.0) { key, title in
                        GridRow {
                            Text(title)
                            Label(status(key), systemImage: setup.ready(key) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(setup.ready(key) ? Color.green : Color.secondary)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
            }
            VStack(alignment: .leading, spacing: 10) {
                if !setup.ready("brew") {
                    Link("打开 Homebrew 官方安装页", destination: URL(string: "https://brew.sh/")!)
                }
                HStack {
                    Button("安装命令行依赖") { run("install") }
                        .disabled(!setup.ready("brew") || ["colima", "docker", "python"].allSatisfy(setup.ready))
                    Button("安装 Rosetta") { confirmRosetta = true }.disabled(setup.ready("rosetta"))
                }
                HStack {
                    Button("启动 Netinfo 虚拟机") { run("start") }
                        .disabled(!["colima", "docker", "rosetta"].allSatisfy(setup.ready) || setup.ready("vm"))
                    Button("选择并导入镜像…") { selectImage() }.disabled(!setup.ready("vm"))
                }
            }
            .disabled(setup.working)
            if !setup.output.isEmpty {
                ScrollView {
                    Text(setup.output).font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 130)
            }
            if !setup.message.isEmpty { Text(setup.message).foregroundStyle(.secondary) }
            HStack {
                if setup.working { ProgressView().controlSize(.small) }
                Spacer()
                Button("重新检查") { Task { await setup.refresh() } }.disabled(setup.working)
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction).disabled(setup.working)
            }
        }
        .padding(24)
        .frame(width: 580)
        .interactiveDismissDisabled(setup.working)
        .task { await setup.refresh() }
        .alert("安装 Apple Rosetta", isPresented: $confirmRosetta) {
            Button("同意并安装") { run("rosetta") }
            Button("取消", role: .cancel) {}
        } message: {
            Text("Rosetta 用于在 Apple 芯片 Mac 上运行 VPN 核心。继续即表示你接受 Apple 的 Rosetta 软件许可协议。")
        }
        .alert("导入团队提供的镜像？", isPresented: Binding(get: { selectedImage != nil }, set: {
            if !$0 { selectedImage = nil }
        })) {
            Button("导入镜像") {
                if let selectedImage { run("import", arguments: [selectedImage.path]) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("请先向管理员核对镜像来源和 SHA-256。导入会把所选文件载入 Netinfo 的虚拟机。")
        }
    }

    private func run(_ action: String, arguments: [String] = []) {
        Task { await setup.perform(action, arguments: arguments) }
    }

    private func status(_ key: String) -> String {
        switch setup.states[key] {
        case "ready": return "就绪"
        case "missing": return key == "image" ? "未导入" : "未安装"
        case "stopped": return "未运行或不可达"
        case "unknown": return "启动虚拟机后检查"
        default: return "待检查"
        }
    }

    private func selectImage() {
        let panel = NSOpenPanel()
        panel.title = "选择团队提供的 VPN 镜像"
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK { selectedImage = panel.url }
    }
}
