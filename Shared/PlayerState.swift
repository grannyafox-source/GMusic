import ActivityKit
import Foundation

/// What the widgets and the Live Activity know about the player.
struct PlayerState: Codable, Hashable {
    var songID: String
    var title: String
    var artist: String
    var isPlaying: Bool
    /// The moment the song would have started if it had played straight through. Lets the system move the progress bar by itself.
    var started: Date
    var position: Double
    var duration: Double
    var line: String?
    var nextLine: String?

    var span: ClosedRange<Date> { started...max(started.addingTimeInterval(1), started.addingTimeInterval(duration)) }
}

struct PlayerActivity: ActivityAttributes {
    typealias ContentState = PlayerState
}

/// The small folder that the app and its widgets share through an App Group.
enum SharedStore {
    struct TimedLine: Codable, Hashable { var time: Double; var text: String }
    struct Snapshot: Codable { var state: PlayerState; var lines: [TimedLine] }

    static let folder: URL? = groups().lazy.compactMap { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) }.first

    /// Sideloading tools rename the group to fit the user's own Apple account, so the real name is read from the
    /// provisioning profile that was put in the app when it was signed.
    private static func groups() -> [String] {
        var found: [String] = []
        if let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"), let data = try? Data(contentsOf: url),
           let start = data.range(of: Data("<plist".utf8)), let end = data.range(of: Data("</plist>".utf8)),
           let plist = try? PropertyListSerialization.propertyList(from: data[start.lowerBound..<end.upperBound], format: nil) as? [String: Any] {
            found = (plist["Entitlements"] as? [String: Any])?["com.apple.security.application-groups"] as? [String] ?? []
        }
        return found.sorted { $0.contains("gmusic") && !$1.contains("gmusic") } + ["group.com.example.gmusic"]
    }

    static func write(_ snapshot: Snapshot) { if let folder { try? JSONEncoder().encode(snapshot).write(to: folder.appending(path: "now.json"), options: .atomic) } }
    static func read() -> Snapshot? { folder.flatMap { try? Data(contentsOf: $0.appending(path: "now.json")) }.flatMap { try? JSONDecoder().decode(Snapshot.self, from: $0) } }
    static func artFile(_ songID: String) -> URL? { folder?.appending(path: "art-\(songID.filter { $0.isLetter || $0.isNumber || $0 == "-" }).jpg") }
}
