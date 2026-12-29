import Foundation

// MARK: - Local Defaults
/// 可选的本机默认值：两个 App 目录下的 LocalDefaults.json（Git 忽略，仓库里没有）。不放密钥。
struct LocalDefaults: Decodable, Sendable {
    /// 钥匙串里存 API key 用的服务名
    var keychainService: String?
    /// 不显示「AI 译文和语音可能有误」说明
    var hidesAIContentNotice: Bool?

    static let shared: LocalDefaults = {
        guard let url = Bundle.main.url(forResource: "LocalDefaults", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return LocalDefaults() }
        do {
            return try JSONDecoder().decode(LocalDefaults.self, from: data)
        } catch {
            assertionFailure("LocalDefaults.json 格式不对：\(error)")
            return LocalDefaults()
        }
    }()
}
