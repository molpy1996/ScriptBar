import Foundation

let agentPrefix = "com.victor."

/// One of Victor's scripts, backed by a LaunchAgent plist labeled com.victor.*.
struct Agent: Identifiable, Equatable {
    let label: String
    let definition: Data
    let plistURL: URL
    let program: [String]
    let interval: Int?          // StartInterval, seconds
    let calendar: Bool          // has StartCalendarInterval
    let keepAlive: Bool
    let stdoutPath: String?
    let stderrPath: String?
    let workingDirectory: String?

    var enabled: Bool           // plist sits in ~/Library/LaunchAgents (not disabled/)
    var loaded = false          // listed by launchctl
    var pid: Int? = nil
    var lastExit: Int? = nil

    var id: String { label }

    var name: String {
        label.hasPrefix(agentPrefix) ? String(label.dropFirst(agentPrefix.count)) : label
    }

    /// The script file itself: the last argument that looks like a path.
    var scriptPath: String? {
        program.last(where: { $0.hasPrefix("/") || $0.hasPrefix("~") })
    }

    var schedule: String {
        if keepAlive { return "always on" }
        if calendar { return "on a calendar" }
        guard let s = interval else { return "at load" }
        if s % 86400 == 0 { return "every \(s / 86400)d" }
        if s % 3600 == 0 { return "every \(s / 3600)h" }
        if s % 60 == 0 { return "every \(s / 60)m" }
        return "every \(s)s"
    }

    enum Status { case running, waiting, failed, off }

    var status: Status {
        if !loaded { return .off }
        if pid != nil { return .running }
        if let e = lastExit, e != 0 { return .failed }
        return .waiting
    }

    static func accepts(label: String, filename: String) -> Bool {
        guard label.hasPrefix(agentPrefix), filename == "\(label).plist" else { return false }
        let suffix = label.dropFirst(agentPrefix.count)
        guard !suffix.isEmpty else { return false }
        return suffix.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
                || $0 == 45 || $0 == 46 || $0 == 95
        }
    }

    static func isRegularFile(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else {
            return false
        }
        return values.isRegularFile == true && values.isSymbolicLink == false
    }

    static func load(from url: URL, enabled: Bool) -> Agent? {
        guard isRegularFile(url),
              let data = try? Data(contentsOf: url),
              let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let label = dict["Label"] as? String,
              accepts(label: label, filename: url.lastPathComponent) else { return nil }
        var program = dict["ProgramArguments"] as? [String] ?? []
        if program.isEmpty, let p = dict["Program"] as? String { program = [p] }
        let keepAlive: Bool = {
            if let b = dict["KeepAlive"] as? Bool { return b }
            return dict["KeepAlive"] is [String: Any]
        }()
        return Agent(
            label: label,
            definition: data,
            plistURL: url,
            program: program,
            interval: dict["StartInterval"] as? Int,
            calendar: dict["StartCalendarInterval"] != nil,
            keepAlive: keepAlive,
            stdoutPath: dict["StandardOutPath"] as? String,
            stderrPath: dict["StandardErrorPath"] as? String,
            workingDirectory: dict["WorkingDirectory"] as? String,
            enabled: enabled
        )
    }
}
