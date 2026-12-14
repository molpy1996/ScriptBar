import Foundation

/// Thin wrapper over /bin/launchctl for the current user's GUI domain.
enum Launchctl {
    static let domain = "gui/\(getuid())"

    @discardableResult
    static func run(_ args: [String]) -> (status: Int32, output: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { return (-1, error.localizedDescription) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    struct Entry { let pid: Int?; let lastExit: Int? }

    /// `launchctl list` → label: (pid, last exit status). One call for every job.
    static func list() -> [String: Entry]? {
        let (status, output) = run(["list"])
        guard status == 0 else { return nil }
        var out: [String: Entry] = [:]
        for line in output.split(separator: "\n").dropFirst() {
            let cols = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard cols.count >= 3 else { continue }
            out[String(cols[2])] = Entry(pid: Int(cols[0]), lastExit: Int(cols[1]))
        }
        return out
    }

    static func bootstrap(_ plist: URL) -> (Int32, String) { run(["bootstrap", domain, plist.path]) }
    static func bootout(_ label: String) -> (Int32, String) { run(["bootout", "\(domain)/\(label)"]) }
    static func kickstart(_ label: String) -> (Int32, String) { run(["kickstart", "-k", "\(domain)/\(label)"]) }
}
