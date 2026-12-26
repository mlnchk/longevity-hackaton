import Foundation

/// Загрузка дорожек с серверов Overpass. Всегда заканчивается за `timeout` секунд: ответом или ошибкой.
public enum PathLoader {
    public typealias Fetch = @Sendable (_ server: URL, _ query: String) async throws -> Data
    public struct Failed: Error {}
    static let servers = ["https://overpass-api.de/api/interpreter", "https://overpass.kumi.systems/api/interpreter"].map { URL(string: $0)! }

    /// Второй сервер подключается, если первый молчит `patience` секунд. Побеждает первый годный ответ.
    public static func load(around c: GeoPoint, radius: Int, timeout: Double = 14, patience: Double = 4, fetch: @escaping Fetch) async throws -> Data {
        let query = PathNetwork.query(around: c, radius: radius)
        return try await withThrowingTaskGroup(of: Data?.self) { group in
            for (i, s) in servers.enumerated() {
                group.addTask {
                    try await Task.sleep(for: .seconds(Double(i) * patience))
                    guard let d = try? await fetch(s, query), usable(d) else { return nil }
                    return d
                }
            }
            group.addTask { try await Task.sleep(for: .seconds(timeout)); throw Failed() }
            defer { group.cancelAll() }
            var silent = 0
            for try await r in group { if let r { return r }; silent += 1; if silent == servers.count { break } }
            throw Failed()
        }
    }
    /// Перегруженный Overpass отвечает кодом 200, пустым списком и примечанием об ошибке. Это не «дорожек нет».
    private static func usable(_ d: Data) -> Bool {
        struct Reply: Decodable { struct Item: Decodable {}; let elements: [Item]; let remark: String? }
        guard let r = try? JSONDecoder().decode(Reply.self, from: d) else { return false }
        return !r.elements.isEmpty || r.remark == nil
    }
}
