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
            guard isManagedDirectory(dir) else { return [] }
            let files = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            return files
                .filter { $0.lastPathComponent.hasPrefix(agentPrefix) && $0.pathExtension == "plist" }
                .compactMap { Agent.load(from: $0, enabled: enabled) }
        }
        let jobs = Launchctl.list() ?? [:]
        var found = scan(agentsDir, enabled: true) + scan(disabledDir, enabled: false)
        for i in found.indices {
            if found[i].enabled, let e = jobs[found[i].label] {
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
        lastError = nil
        let source = agent.enabled ? agentsDir : disabledDir
        guard isCurrent(agent, in: source), let jobs = currentJobs() else { return }
        defer { refresh() }

        if on {
            var plist = agent.plistURL
            if !agent.enabled {
                guard jobs[agent.label] == nil else {
                    lastError = "This label is already loaded. Resolve the duplicate before enabling."
                    return
                }
                guard let dest = move(plist, to: agentsDir) else { return }
                plist = dest
            }
            if jobs[agent.label] == nil {
                let (st, out) = Launchctl.bootstrap(plist)
                if st != 0 {
                    let failure = launchError(agent, out)
                    if !agent.enabled, move(plist, to: disabledDir) == nil {
                        lastError = failure + " Could not restore the disabled configuration."
                    } else {
                        lastError = failure
                    }
                }
            }
        } else {
            guard agent.enabled else { return }
            if destination(for: agent.plistURL, in: disabledDir) == nil { return }
            if jobs[agent.label] != nil {
                let (st, out) = Launchctl.bootout(agent.label)
                guard st == 0 else { lastError = launchError(agent, out); return }
            }
            _ = move(agent.plistURL, to: disabledDir)
        }
    }

    func runNow(_ agent: Agent) {
        lastError = nil
        guard agent.enabled else {
            lastError = "Turn this agent on before running it."
            return
        }
        guard isCurrent(agent, in: agentsDir), let jobs = currentJobs() else { return }
        guard let job = jobs[agent.label] else {
            lastError = "This agent is not loaded. Turn it on before running it."
            return
        }
        guard job.pid == nil else {
            lastError = "This agent is already running."
            return
        }
        let (st, out) = Launchctl.kickstart(agent.label)
        if st != 0 { lastError = launchError(agent, out) }
        refresh()
    }

    /// Writes com.victor.<name>.plist for a script and turns it on.
    func add(script: URL, name: String, intervalMinutes: Int, runAtLoad: Bool) {
        lastError = nil
        let slug = name.lowercased()
            .replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        guard !slug.isEmpty else { lastError = "Give it a name"; return }
        guard (0...Int.max / 60).contains(intervalMinutes), Agent.isRegularFile(script) else {
            lastError = "Choose a regular script file and a valid interval."
            return
        }
        guard isManagedDirectory(agentsDir) else { lastError = "LaunchAgents is not a managed directory."; return }
        let label = agentPrefix + slug
        guard let jobs = currentJobs() else { return }
        guard jobs[label] == nil else { lastError = "This agent label is already loaded."; return }
        guard !(agents + archived).contains(where: { $0.label == label }) else {
            lastError = "\(slug) already exists" + (archived.contains { $0.label == label } ? " (archived)" : ""); return
        }

        let dir = script.deletingLastPathComponent()
        let logs = dir.appendingPathComponent("logs")
        let program: [String]
        switch script.pathExtension.lowercased() {
        case "sh", "zsh": program = ["/bin/zsh", script.path]
        case "bash": program = ["/bin/bash", script.path]
        case "py": program = ["/usr/bin/env", "python3", script.path]
        case "js", "mjs": program = ["/usr/bin/env", "node", script.path]
        default: lastError = "Choose a shell, Python or JavaScript script."; return
        }
        do {
            try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
            let values = try logs.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink == false else {
                lastError = "The log folder must be a regular directory."; return
            }
        } catch { lastError = "Could not prepare the log folder: \(error.localizedDescription)"; return }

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
            try data.write(to: url, options: .withoutOverwriting)
        } catch { lastError = "Could not write plist: \(error.localizedDescription)"; return }

        let (st, out) = Launchctl.bootstrap(url)
        if st != 0 { lastError = out.trimmingCharacters(in: .whitespacesAndNewlines) }
        refresh()
    }

    // MARK: archive

    func archive(_ agent: Agent) {
        lastError = nil
        let source = agent.enabled ? agentsDir : disabledDir
        guard isCurrent(agent, in: source),
              destination(for: agent.plistURL, in: archivedDir) != nil,
              let jobs = currentJobs() else { return }
        defer { refresh() }
        if agent.enabled, jobs[agent.label] != nil {
            let (st, out) = Launchctl.bootout(agent.label)
            guard st == 0 else { lastError = launchError(agent, out); return }
        }
        _ = move(agent.plistURL, to: archivedDir)
    }

    func restore(_ agent: Agent) {
        lastError = nil
        guard isCurrent(agent, in: archivedDir) else { return }
        _ = move(agent.plistURL, to: disabledDir)
        refresh()
    }

    func deleteForever(_ agent: Agent) {
        lastError = nil
        guard isCurrent(agent, in: archivedDir) else { return }
        do { try FileManager.default.removeItem(at: agent.plistURL) }
        catch { lastError = "Delete failed: \(error.localizedDescription)" }
        refresh()
    }

    private func currentJobs() -> [String: Launchctl.Entry]? {
        guard let jobs = Launchctl.list() else {
            lastError = "Could not verify launchd status. No action was taken."
            return nil
        }
        return jobs
    }

    private func launchError(_ agent: Agent, _ output: String) -> String {
        "\(agent.name): \(output.trimmingCharacters(in: .whitespacesAndNewlines))"
    }

    private func isManagedDirectory(_ directory: URL) -> Bool {
        let managed = [agentsDir, disabledDir, archivedDir]
        guard managed.contains(where: { $0.standardizedFileURL.path == directory.standardizedFileURL.path }) else {
            return false
        }
        return [agentsDir, directory].allSatisfy {
            guard let v = try? $0.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return false }
            return v.isDirectory == true && v.isSymbolicLink == false
        }
    }

    private func isCurrent(_ agent: Agent, in directory: URL) -> Bool {
        guard isManagedDirectory(directory),
              agent.plistURL.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path,
              let current = Agent.load(from: agent.plistURL, enabled: agent.enabled),
              current.label == agent.label, current.definition == agent.definition else {
            lastError = "The agent configuration changed or is not managed by ScriptBar. Review it and try again."
            return false
        }
        return true
    }

    private func destination(for file: URL, in directory: URL) -> URL? {
        let fm = FileManager.default
        do {
            guard isManagedDirectory(agentsDir) else { throw CocoaError(.fileWriteInvalidFileName) }
            if !isManagedDirectory(directory) {
                try fm.createDirectory(at: directory, withIntermediateDirectories: false)
            }
            guard isManagedDirectory(directory) else { throw CocoaError(.fileWriteInvalidFileName) }
            let dest = directory.appendingPathComponent(file.lastPathComponent)
            guard !fm.fileExists(atPath: dest.path),
                  (try? fm.destinationOfSymbolicLink(atPath: dest.path)) == nil else {
                lastError = "A configuration already exists at the destination. Nothing was replaced."
                return nil
            }
            return dest
        } catch {
            lastError = "Could not prepare the destination: \(error.localizedDescription)"
            return nil
        }
    }

    @discardableResult
    private func move(_ file: URL, to directory: URL) -> URL? {
        guard let dest = destination(for: file, in: directory) else { return nil }
        do {
            try FileManager.default.moveItem(at: file, to: dest)
            return dest
        } catch {
            lastError = "Move failed: \(error.localizedDescription)"
            return nil
        }
    }
}
