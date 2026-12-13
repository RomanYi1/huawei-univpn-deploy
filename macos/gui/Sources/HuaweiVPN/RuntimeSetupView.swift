import SwiftUI
import UniformTypeIdentifiers

struct RuntimeSetupView: View {
    @ObservedObject var setup: RuntimeSetup
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("运行环境").font(.title2.bold())
            Text("检测依赖版本并准备 VPN 环境。首次安装请预留至少 6 GB 空间。")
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
                if !setup.ready("bundle") {
                    Button("选择离线包…") { importPackage() }.disabled(setup.working)
                }
                Button("关闭") { dismiss() }.disabled(setup.working)
                Button("自动准备") { Task { await setup.perform("prepare") } }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(setup.working || setup.canConnect)
            }
        }
        .padding(24)
        .frame(width: 560)
        .interactiveDismissDisabled(setup.working)
        .alert("请使用离线依赖包", isPresented: $setup.needsOfflinePackage) {
            Button("选择离线包…") { importPackage() }
            Button("稍后", role: .cancel) {}
        } message: {
            Text("请向团队管理员获取 Netinfo-Dependencies-1-arm64.zip，保存到本地后选择导入。")
        }
    }

    private func importPackage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.zip]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            Task { await setup.perform("prepare", arguments: [url.path]) }
        }
    }

    private func status(_ key: String) -> String {
        switch setup.states[key] {
        case "ready": return "就绪"
        case "missing": return key == "bundle" ? "组件缺失" : "待准备"
        case "stopped": return "未启动"
        case "unknown": return "启动虚拟机后检查"
        default: return "待检查"
        }
    }
}
