import Foundation

// Policy checks only: no calls to launchctl and no use of real LaunchAgents.
@main
struct PolicyTests {
    static func main() throws {
        for label in ["com.victor.hello", "com.victor.A-2_backup.daily"] {
            precondition(Agent.accepts(label: label, filename: "\(label).plist"))
        }
        precondition(!Agent.accepts(label: "com.example.hello", filename: "com.example.hello.plist"))
        precondition(!Agent.accepts(label: "com.victor.hello", filename: "com.victor.world.plist"))
        precondition(!Agent.accepts(label: "com.victor.", filename: "com.victor..plist"))

        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }

        let file = root.appendingPathComponent("com.victor.hello.plist")
        let data = try PropertyListSerialization.data(
            fromPropertyList: ["Label": "com.victor.hello"], format: .xml, options: 0
        )
        try data.write(to: file)
        precondition(Agent.load(from: file, enabled: true)?.label == "com.victor.hello")
        precondition(!Agent.isRegularFile(root))
        let alias = root.appendingPathComponent("alias")
        try fm.createSymbolicLink(at: alias, withDestinationURL: file)
        precondition(!Agent.isRegularFile(alias))
        print("ScriptBar policy checks passed")
    }
}
