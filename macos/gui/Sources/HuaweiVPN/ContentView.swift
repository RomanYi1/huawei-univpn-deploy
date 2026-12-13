import SwiftUI
import Combine
struct ContentView: View {
    @EnvironmentObject var store: VPNStore
    @State private var editing: Profile?
    @State private var adding = false
    @State private var confirmDelete = false
    private let timer = Timer.publish(every: 5, on: .main, in: .common).autoconnect()
    var body: some View {
        NavigationSplitView {
            List(selection: $store.selection) {
                Section("我的连接") {
                    ForEach(store.profiles) { p in
                        HStack(spacing: 10) {
                            Image(systemName: store.isConnected(p) ? "checkmark.shield.fill" : "shield")
                                .foregroundStyle(store.isConnected(p) ? Color.green : Color.secondary)
                            VStack(alignment:.leading,spacing:3) {
                                Text(p.name).font(.headline)
                                Text(store.busyID == p.id ? "操作中" : store.isConnected(p) ? "已连接" : "未连接")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }.padding(.vertical,5).tag(p.id)
                    }
                }
            }
            .navigationSplitViewColumnWidth(min:200,ideal:220,max:280)
        } detail: {
            if let p = store.selected {
                ScrollView {
                    VStack(alignment:.leading,spacing:24) {
                        HStack(alignment:.center) {
                            Image(systemName:"network.badge.shield.half.filled").font(.system(size:40)).foregroundStyle(.tint)
                            VStack(alignment:.leading,spacing:5) {
                                Text(p.name).font(.largeTitle.bold())
                                Label(store.isConnected(p) ? "已连接" : "未连接",systemImage:store.isConnected(p) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(store.isConnected(p) ? Color.green : Color.secondary)
                            }
                            Spacer()
                        }
                        GroupBox {
                            Grid(alignment:.leading,horizontalSpacing:28,verticalSpacing:14) {
                                GridRow { Text("服务器").foregroundStyle(.secondary); Text("\(p.host):\(p.port)").textSelection(.enabled) }
                                GridRow { Text("用户名").foregroundStyle(.secondary); Text(p.username.isEmpty ? "未配置，请点击右上角“配置账号”" : p.username).textSelection(.enabled) }
                                GridRow { Text("内网首页").foregroundStyle(.secondary); Text(p.homepage.isEmpty ? "未设置，可在浏览器中自行输入" : p.homepage).lineLimit(2).textSelection(.enabled) }
                                GridRow { Text("访问方式").foregroundStyle(.secondary); Text(p.localAccess ? (store.hostStates[p.id] == true ? "本机所有应用 · 已启用" : "本机直连 · 尚未启用") : "专用内网浏览器") }
                                if p.localAccess { GridRow { Text("内网网段").foregroundStyle(.secondary); Text(p.routes.joined(separator:"、")).lineLimit(3).textSelection(.enabled) } }
                                GridRow { Text("服务器身份").foregroundStyle(.secondary); Label(p.pin.isEmpty ? "尚未核对" : "已保存信任指纹",systemImage:"lock.shield").foregroundStyle(.secondary) }
                            }.padding(14).frame(maxWidth:.infinity,alignment:.leading)
                        }
                        HStack(spacing:12) {
                            if store.isConnected(p) {
                                Button("断开连接") { Task { await store.operate("stop",profile:p) } }.controlSize(.large)
                                if p.localAccess && store.hostStates[p.id] != true {
                                    Button("启用本机直连") { Task { await store.operate("host-enable",profile:p) } }.controlSize(.large)
                                }
                                Button("打开内网浏览器") { Task { await store.operate("browser",profile:p) } }.buttonStyle(.borderedProminent).controlSize(.large)
                            } else {
                                Button("连接") { Task { await connect(p) } }.buttonStyle(.borderedProminent).controlSize(.large)
                            }
                            if store.busy { ProgressView().controlSize(.small) }
                        }.disabled(store.busy)
                        if store.busy { Text(store.activity).font(.callout).foregroundStyle(.secondary) }
                        else { Text(store.notice).font(.callout).foregroundStyle(.secondary).textSelection(.enabled) }
                        GroupBox("连接记录") {
                            ScrollView {
                                Text(store.logText).font(.system(.caption,design:.monospaced)).textSelection(.enabled)
                                    .frame(maxWidth:.infinity,alignment:.topLeading).padding(10)
                            }.frame(height:135)
                        }
                        Text("开启本机直连后，所有客户端均可访问配置的内网网段；其他流量保持原线路。关闭窗口不会断开连接，请使用“断开连接”清理路由。")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    }.padding(28)
                }
            } else {
                ContentUnavailableView("添加你的 VPN 连接",systemImage:"network",description:Text("保存服务器和账号后，由你自主选择何时连接。"))
            }
        }
        .frame(minWidth:800,minHeight:600)
        .toolbar {
            ToolbarItemGroup {
                Button { store.runtime.presented = true } label: { Label("运行环境", systemImage: "gearshape") }
                    .disabled(store.busy)
                Button { Task { await store.refresh() } } label: { Label("刷新状态",systemImage:"arrow.clockwise") }
                Button { editing = store.selected } label: { Label("配置账号",systemImage:"square.and.pencil") }
                    .disabled(store.selected == nil || store.busy || store.selected.map {store.isConnected($0)} == true)

            }
        }
        .modifier(RuntimeSetupSheet(setup: store.runtime, onDismiss: { Task { if store.runtime.ready("bundle") { await store.load() } } }))
        .sheet(isPresented:$adding) { ProfileEditor(profile:Profile(),isNew:true) { saved in Task { await store.load(); store.selection = saved.id } } }
        .sheet(item:$editing) { p in ProfileEditor(profile:p,isNew:false) { saved in Task { await store.load(); store.selection = saved.id } } }
        .alert("删除连接配置？",isPresented:$confirmDelete) {
            Button("删除",role:.destructive) { if let p=store.selected { Task { await store.delete(p) } } }
            Button("取消",role:.cancel) {}
        } message: { Text("只删除选中的配置，不影响其他连接；钥匙串中的原密码会保留。") }
        .alert("连接提示",isPresented:Binding(get:{store.error != nil},set:{if !$0 {store.error=nil}})) {
            if store.error?.contains("账号") == true {
                Button("去配置") { store.error=nil; editing=store.selected }
            }
            Button("好") { store.error=nil }
        } message: { Text(store.error ?? "") }
        .task {
            await store.runtime.refresh()
            if !store.runtime.canConnect {
                store.runtime.presented = true
                if !store.runtime.ready("bundle") { await store.runtime.perform("prepare") }
            }
            if store.runtime.ready("bundle") { await store.load() }
        }
        .onReceive(timer) { _ in Task { await store.refresh() } }
        .onChange(of:store.selection) { _,_ in Task { await store.logs() } }
    }
    private func connect(_ profile: Profile) async {
        guard !store.runtime.working, !store.busy else { return }
        await store.runtime.refresh()
        guard !store.runtime.working, !store.busy else { return }
        guard store.runtime.canConnect else {
            store.runtime.presented = true
            return
        }
        await store.operate("connect", profile: profile)
    }

}


private struct RuntimeSetupSheet: ViewModifier {
    @ObservedObject var setup: RuntimeSetup
    let onDismiss: () -> Void

    func body(content: Content) -> some View {
        content.sheet(isPresented: $setup.presented, onDismiss: onDismiss) {
            RuntimeSetupView(setup: setup)
        }
    }
}
