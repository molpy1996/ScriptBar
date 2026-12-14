import Foundation
import Observation

@MainActor
@Observable
final class AgentStore {

    let agentsDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents")
    var disabledDir: URL { agentsDir.appendingPathComponent("disabled") }
    var archivedDir: URL { agentsDir.appendingPathComponent("archived") }

    var agents: [Agent] = []
    var archived: [Agent] = []
    var lastError: String?

    var onCount: Int { agents.filter { $0.loaded }.count }

    init() {
        refresh()
        Task { [weak self] in
            while true {
                try? await Task.sleep(for: .seconds(5))
                self?.refresh()
            }
        }
    }

    func refresh() {
        let fm = FileManager.default
        func scan(_ dir: URL, enabled: Bool) -> [Agent] {
            let files = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            return files
                .filter { $0.lastPathComponent.hasPrefix(agentPrefix) && $0.pathExtension == "plist" }
                .compactMap { Agent.load(from: $0, enabled: enabled) }
        }
        let jobs = Launchctl.list()
        var found = scan(agentsDir, enabled: true) + scan(disabledDir, enabled: false)
        for i in found.indices {
            if let e = jobs[found[i].label] {
                found[i].loaded = true
                found[i].pid = e.pid
                found[i].lastExit = e.lastExit
            }
        }
        found.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        if found != agents { agents = found }
        let arch = scan(archivedDir, enabled: false)
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        if arch != archived { archived = arch }
    }

    // MARK: actions

    func setOn(_ agent: Agent, _ on: Bool) {
        let fm = FileManager.default
        lastError = nil
        if on {
            var plist = agent.plistURL
            if !agent.enabled {
                let dest = agentsDir.appendingPathComponent(plist.lastPathComponent)
                do { try fm.moveItem(at: plist, to: dest); plist = dest }
                catch { lastError = "Move failed: \(error.localizedDescription)"; return }
            }
            if !agent.loaded {
                let (st, out) = Launchctl.bootstrap(plist)
                if st != 0 { lastError = "\(agent.name): \(out.trimmingCharacters(in: .whitespacesAndNewlines))" }
            }
        } else {
            if agent.loaded {
                let (st, out) = Launchctl.bootout(agent.label)
                if st != 0 { lastError = "\(agent.name): \(out.trimmingCharacters(in: .whitespacesAndNewlines))" }
            }
            if agent.enabled {
                try? fm.createDirectory(at: disabledDir, withIntermediateDirectories: true)
                let dest = disabledDir.appendingPathComponent(agent.plistURL.lastPathComponent)
                try? fm.removeItem(at: dest)
                do { try fm.moveItem(at: agent.plistURL, to: dest) }
                catch { lastError = "Move failed: \(error.localizedDescription)" }
            }
        }
        refresh()
    }

    func runNow(_ agent: Agent) {
        if !agent.loaded { setOn(agent, true) }
        let (st, out) = Launchctl.kickstart(agent.label)
        lastError = st == 0 ? nil : "\(agent.name): \(out.trimmingCharacters(in: .whitespacesAndNewlines))"
        refresh()
    }

    /// Writes com.victor.<name>.plist for a script and turns it on.
    func add(script: URL, name: String, intervalMinutes: Int, runAtLoad: Bool) {
        lastError = nil
        let slug = name.lowercased()
            .replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        guard !slug.isEmpty else { lastError = "Give it a name"; return }
        let label = agentPrefix + slug
        guard !(agents + archived).contains(where: { $0.label == label }) else {
            lastError = "\(slug) already exists" + (archived.contains { $0.label == label } ? " (archived)" : ""); return
        }

        let dir = script.deletingLastPathComponent()
        let logs = dir.appendingPathComponent("logs")
        try? FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)

        let program: [String]
        switch script.pathExtension.lowercased() {
        case "sh", "zsh": program = ["/bin/zsh", script.path]
        case "bash": program = ["/bin/bash", script.path]
        case "py": program = ["/usr/bin/env", "python3", script.path]
        case "js", "mjs": program = ["/usr/bin/env", "node", script.path]
        default: program = [script.path]
        }

        var dict: [String: Any] = [
            "Label": label,
            "ProgramArguments": program,
            "WorkingDirectory": dir.path,
            "RunAtLoad": runAtLoad,
            "StandardOutPath": logs.appendingPathComponent("\(slug).out").path,
            "StandardErrorPath": logs.appendingPathComponent("\(slug).err").path,
            "EnvironmentVariables": ["PATH": "\(NSHomeDirectory())/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"],
        ]
        if intervalMinutes > 0 { dict["StartInterval"] = intervalMinutes * 60 }

        let url = agentsDir.appendingPathComponent("\(label).plist")
        do {
            let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
            try data.write(to: url)
        } catch { lastError = "Could not write plist: \(error.localizedDescription)"; return }

        let (st, out) = Launchctl.bootstrap(url)
        if st != 0 { lastError = out.trimmingCharacters(in: .whitespacesAndNewlines) }
        refresh()
    }

    // MARK: archive

    /// Stops the agent and moves its plist to LaunchAgents/archived/. The script file is untouched.
    func archive(_ agent: Agent) {
        lastError = nil
        if agent.loaded {
            let (st, out) = Launchctl.bootout(agent.label)
            if st != 0 { lastError = "\(agent.name): \(out.trimmingCharacters(in: .whitespacesAndNewlines))"; refresh(); return }
        }
        move(agent.plistURL, to: archivedDir)
        refresh()
    }

    /// Brings an archived agent back, switched off.
    func restore(_ agent: Agent) {
        lastError = nil
        move(agent.plistURL, to: disabledDir)
        refresh()
    }

    /// Removes the archived plist for good. Never deletes the script itself.
    func deleteForever(_ agent: Agent) {
        lastError = nil
        do { try FileManager.default.removeItem(at: agent.plistURL) }
        catch { lastError = "Delete failed: \(error.localizedDescription)" }
        refresh()
    }

    private func move(_ file: URL, to dir: URL) {
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(file.lastPathComponent)
        try? fm.removeItem(at: dest)
        do { try fm.moveItem(at: file, to: dest) }
        catch { lastError = "Move failed: \(error.localizedDescription)" }
    }
}
