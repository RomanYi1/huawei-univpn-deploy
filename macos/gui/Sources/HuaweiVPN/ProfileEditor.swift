import SwiftUI
struct ProfileEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var profile: Profile
    let isNew: Bool
    var onSave: (Profile)->Void
    @State private var password = ""
    @State private var routesText = ""
    @State private var portText = ""
    @State private var originalUser = ""
    @State private var working = false
    @State private var error = ""
    @State private var candidate = ""
    @State private var askTrust = false
    var body: some View {
        VStack(alignment:.leading,spacing:18) {
            Text(isNew ? "新增连接" : "配置 Netinfo").font(.title2.bold())
            Form {
                Section("连接信息") {
                    TextField("连接名称",text:$profile.name)
                    TextField("服务器地址",text:$profile.host,prompt:Text("IP 地址或域名"))
                    TextField("端口",text:$portText)
                }
                Section("账号") {
                    TextField("用户名",text:$profile.username)
                    SecureField((isNew || originalUser.isEmpty) ? "密码（必填）" : "新密码（留空则保留）",text:$password)
                    Text("密码仅保存在本机钥匙串中。").font(.caption).foregroundStyle(.secondary)
                }
                Section("访问设置") {
                    Toggle("本机应用直连（按网段分流）",isOn:$profile.localAccess)
                    if profile.localAccess {
                        VStack(alignment:.leading) {
                            Text("内网 IP / 网段，每行一条").font(.caption)
                            TextEditor(text:$routesText).font(.system(.body,design:.monospaced)).frame(height:65)
                            Text("例如 10.20.0.10 或 10.20.0.0/24。仅填写实际需要的内网范围；启用时需要 Mac 管理员授权，断开后自动清理。").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    TextField("内网首页（可选）",text:$profile.homepage,prompt:Text("https://…"))
                }
                Section("服务器身份") {
                    HStack {
                        Label(profile.pin.isEmpty ? "尚未信任" : "已保存信任指纹",systemImage:profile.pin.isEmpty ? "questionmark.shield" : "lock.shield")
                        Spacer()
                        Button("读取并核对证书") { Task { await probe() } }.disabled(working || profile.host.isEmpty)
                    }
                    if !profile.pin.isEmpty { Text(profile.pin).font(.system(.caption2,design:.monospaced)).foregroundStyle(.secondary).textSelection(.enabled) }
                    Text("修改服务器地址或端口后，需要重新核对证书。首次信任请向网管核对，之后指纹变化将阻止连接。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }.formStyle(.grouped)
            if !error.isEmpty { Text(error).foregroundStyle(.red).font(.callout).fixedSize(horizontal:false,vertical:true) }
            HStack {
                if working { ProgressView().controlSize(.small);Text("正在处理…").foregroundStyle(.secondary) }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction).disabled(working)
                Button("保存") { Task { await save() } }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(working)
            }
        }.padding(24).frame(width:600,height:760)
        .onAppear { portText=String(profile.port);originalUser=profile.username;routesText=profile.routes.joined(separator:"\n") }
        .onChange(of:profile.host) { _,_ in profile.pin="" }
        .onChange(of:portText) { old,new in if !old.isEmpty && old != new {profile.pin=""} }
        .alert("信任此服务器证书？",isPresented:$askTrust) {
            Button("信任此证书") { profile.pin=candidate }
            Button("取消",role:.cancel) {}
        } message: { Text("\(profile.host):\(portText)\n\n公钥指纹：\n\(candidate)\n\n读取证书不能单独证明服务器身份。请确认这是你的 VPN 服务器。") }
    }
    func probe() async {
        working=true;error="";defer {working=false}
        do { let result=try await Backend.probe(host:profile.host,port:Int(portText) ?? 0);candidate=result.pin;askTrust=true }
        catch {self.error=error.localizedDescription}
    }
    func save() async {
        if profile.username.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {error="请填写自己的账号和密码。";return}
        if (isNew || originalUser.isEmpty || profile.username != originalUser) && password.isEmpty {error="新增账号或修改用户名时，请填写密码。";return}
        if profile.pin.isEmpty {error="请先读取并核对服务器证书。";return}
        working=true;error="";defer {working=false}
        var savedAccount: String?
        do {
            var value=profile;value.port=Int(portText) ?? 0
            value.routes=routesText.split(whereSeparator: { $0.isWhitespace || $0 == "," }).map(String.init)
            if !password.isEmpty {
                let account=UUID().uuidString.lowercased()
                try PasswordStore.add(password,account:account);savedAccount=account
                value.service="local.netinfo-vpn.accounts";value.account=account
            }
            let saved=try await Backend.save(value)
            password="";onSave(saved);dismiss()
        } catch {
            if let account=savedAccount {PasswordStore.removeNew(account:account)}
            self.error=error.localizedDescription
        }
    }
}
