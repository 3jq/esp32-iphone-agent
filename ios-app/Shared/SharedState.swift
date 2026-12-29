import Foundation

/// What the app and its broadcast extension share, in their App Group.
enum SharedState {
    struct Report: Codable, Equatable {
        var connected: Bool
        var text: String
        var at: Date
    }

    /// Installers other than Xcode rename the group for the account that signs, so the signature's word comes first.
    private static let group: String? = {
        let groups = signedGroups() + [Bundle.main.object(forInfoDictionaryKey: "AppGroup") as? String].compactMap { $0 }
        return groups.first { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) != nil }
    }()

    private static let defaults: UserDefaults? = group.flatMap { UserDefaults(suiteName: $0) }

    /// False when the app was signed without its App Group: the broadcast could then never learn the pairing.
    static var works: Bool { defaults != nil }

    /// The App Groups in the profile this copy was signed with. TestFlight copies hold none: theirs is in Info.plist.
    private static func signedGroups() -> [String] {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"), let d = try? Data(contentsOf: url)
        else { return [] }
        return groups(inProfile: d)
    }

    /// A profile is a signed envelope around a property list.
    static func groups(inProfile d: Data) -> [String] {
        guard let from = d.range(of: Data("<?xml".utf8)), let to = d.range(of: Data("</plist>".utf8), in: from.lowerBound..<d.endIndex),
            let plist = try? PropertyListSerialization.propertyList(from: Data(d[from.lowerBound..<to.upperBound]), format: nil),
            let entitlements = (plist as? [String: Any])?["Entitlements"] as? [String: Any]
        else { return [] }
        return entitlements["com.apple.security.application-groups"] as? [String] ?? []
    }

    private static func get<T: Decodable>(_ key: String) -> T? {
        defaults?.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }

    private static func set<T: Encodable>(_ key: String, _ value: T?) {
        defaults?.set(value.flatMap { try? JSONEncoder().encode($0) }, forKey: key)
    }

    static var pairing: Pairing? {
        get { get("pairing") }
        set { set("pairing", newValue) }
    }

    /// Written by the extension every 2 s while it runs: an old one means that it does not.
    static var report: Report? {
        get { get("report") }
        set { set("report", newValue) }
    }
}
