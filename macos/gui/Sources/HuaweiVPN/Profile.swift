import Foundation
struct Profile: Codable, Identifiable, Hashable {
    var id: String
    var name: String = ""
    var host: String = ""
    var port: Int = 443
    var username: String = ""
    var pin: String = ""
    var service: String = "local.netinfo-vpn.accounts"
    var account: String
    var homepage: String = ""
    var localPort: Int = 0
    var routes: [String] = []
    var localAccess: Bool = false
    init() { id = UUID().uuidString.lowercased(); account = UUID().uuidString.lowercased() }
    enum CodingKeys: String, CodingKey { case id,name,host,port,username,pin,service,account,homepage; case localPort = "local_port"; case routes; case localAccess = "local_access" }
}
struct Message: Decodable { var message: String }
struct LogText: Decodable { var text: String }
struct PinResult: Decodable { var pin: String }
struct VPNError: LocalizedError { var text: String; var errorDescription: String? { text } }
