import SwiftUI
import AppKit
import ServiceManagement

@main
struct ScriptBarApp: App {
    // App is created once, so plain lets work (no @State: its macro needs Xcode).
    let store = AgentStore()
    let draft = AddDraft()

    init() {
        // Tooltips show after ~150 ms instead of the system's ~1 s (ScriptBar only).
        UserDefaults.standard.set(150, forKey: "NSInitialToolTipDelay")
        // Debug: SCRIPTBAR_SNAPSHOT=/path.png renders the menu to an image and quits.
        if let out = ProcessInfo.processInfo.environment["SCRIPTBAR_SNAPSHOT"] {
            let (store, draft) = (self.store, self.draft)
            draft.showArchived = true
            DispatchQueue.main.async { Snapshot.write(MenuView(store: store, draft: draft), to: out) }
        }
    }

    var body: some Scene {
        MenuBarExtra {
            MenuView(store: store, draft: draft)
        } label: {
            HStack(spacing: 2) {
                Image(systemName: "gearshape.2")
                Text("\(store.onCount)")
            }
        }
        .menuBarExtraStyle(.window)
    }
}

/// Lives outside the view so it survives the menu closing while the file picker is open.
@MainActor
@Observable
final class AddDraft {
    var open = false
    var path = ""
    var name = ""
    var minutes = 60
    var runAtLoad = true
    var loginItem: Bool
    var confirmQuit = false
    var showArchived = false
    /// Key of the button waiting for its 2nd click ("archive:<label>", "delete:<label>"), cleared after 3 s.
    var confirming: String?

    /// First click arms, second click (within 3 s) runs the action.
    func confirm(_ key: String, _ action: () -> Void) {
        if confirming == key { confirming = nil; action(); return }
        confirming = key
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            if self?.confirming == key { self?.confirming = nil }
        }
    }
    var hovered: String?

    init() {
        // First launch only: start at login by default (Victor wants it always there).
        // After that the checkbox decides; an existing choice is never overridden.
        let d = UserDefaults.standard
        if !d.bool(forKey: "loginItemDefaulted") {
            try? SMAppService.mainApp.register()
            d.set(true, forKey: "loginItemDefaulted")
        }
        loginItem = SMAppService.mainApp.status == .enabled
    }

    func resetFields() { open = false; path = ""; name = ""; minutes = 60; runAtLoad = true }
}

struct MenuView: View {
    @Bindable var store: AgentStore
    @Bindable var draft: AddDraft

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(store.agents) { agent in
                AgentRow(agent: agent, store: store, ui: draft)
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("My scripts").font(.headline)
                Spacer()
                Text("\(store.onCount) on / \(store.agents.count)")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12).padding(.vertical, 10)

            Divider()

            if store.agents.isEmpty {
                Text("No com.victor.* agents yet.\nAdd a script below.")
                    .font(.callout).foregroundStyle(.secondary)
                    .padding(12)
            } else {
                // In a MenuBarExtra window a bare ScrollView collapses to 0 and ViewThatFits
                // picks the tall variant: plain rows up to 5 scripts, then a scroll 5.5 rows high
                // (the half row shows there is more below).
                if store.agents.count <= 5 {
                    rows
                } else {
                    ScrollView { rows }.frame(height: AgentRow.height * 5.5)
                }
            }

            if let err = store.lastError {
                Text(err)
                    .font(.caption).foregroundStyle(.red)
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            if !store.archived.isEmpty {
                ArchivedSection(store: store, ui: draft)
                Divider()
            }

            if draft.open {
                AddForm(store: store, draft: draft)
                Divider()
            }

            HStack(spacing: 12) {
                Button { draft.open.toggle() } label: {
                    Label(draft.open ? "Cancel" : "Add script…", systemImage: draft.open ? "xmark" : "plus")
                }
                Button { store.refresh() } label: { Image(systemName: "arrow.clockwise") }
                    .help("Refresh")
                Spacer()
                Toggle("Open at login", isOn: $draft.loginItem)
                    .toggleStyle(.checkbox)
                    .font(.caption)
                    .onChange(of: draft.loginItem) { _, on in
                        do { on ? try SMAppService.mainApp.register() : try SMAppService.mainApp.unregister() }
                        catch { store.lastError = "Login item: \(error.localizedDescription)"; draft.loginItem = !on }
                    }
                // Two clicks to quit, so a stray click doesn't remove the menu bar icon.
                Button {
                    if draft.confirmQuit { NSApp.terminate(nil) }
                    draft.confirmQuit = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 3) { draft.confirmQuit = false }
                } label: {
                    if draft.confirmQuit { Text("Quit?").foregroundStyle(.red) } else { Image(systemName: "power") }
                }
                .help("Quit ScriptBar (click twice)")
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 12).padding(.vertical, 8)
        }
        .frame(width: 360)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { store.refresh() }
        .onDisappear { draft.confirmQuit = false; draft.confirming = nil }
    }
}

struct AgentRow: View {
    static let height: CGFloat = 44
    let agent: Agent
    let store: AgentStore
    let ui: AddDraft
    private var hover: Bool { ui.hovered == agent.label }

    var body: some View {
        HStack(spacing: 10) {
            Circle().fill(color).frame(width: 9, height: 9)
                .help(statusText)
            VStack(alignment: .leading, spacing: 2) {
                Text(agent.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            if hover {
                HStack(spacing: 8) {
                    Button { store.runNow(agent) } label: { Image(systemName: "play.fill") }
                        .disabled(!agent.enabled || !agent.loaded)
                        .help(agent.enabled && agent.loaded ? "Run now" : "Turn the agent on first")
                    Button { openLog() } label: { Image(systemName: "doc.text") }
                        .help("Open log")
                        .disabled(agent.stdoutPath == nil && agent.stderrPath == nil)
                    Button { reveal() } label: { Image(systemName: "folder") }
                        .help("Show script in Finder")
                    Button { ui.confirm("archive:\(agent.label)") { store.archive(agent) } } label: {
                        if ui.confirming == "archive:\(agent.label)" {
                            Text("Archive?").foregroundStyle(.red)
                        } else {
                            Image(systemName: "archivebox")
                        }
                    }
                    .help("Archive: stop it and hide it (click twice). Restore it from Archived.")
                }
                .buttonStyle(.borderless)
            }
            Toggle("", isOn: Binding(get: { agent.loaded }, set: { store.setOn(agent, $0) }))
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
        }
        .padding(.horizontal, 12)
        .frame(height: Self.height)
        .background(hover ? Color.primary.opacity(0.06) : .clear)
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { ui.hovered = agent.label } else if ui.hovered == agent.label { ui.hovered = nil }
        }
    }

    private var color: Color {
        switch agent.status {
        case .running: .green
        case .waiting: .blue
        case .failed: .red
        case .off: .gray.opacity(0.5)
        }
    }

    private var statusText: String {
        switch agent.status {
        case .running: "Running now (pid \(agent.pid ?? 0))"
        case .waiting: "On, waiting for next run"
        case .failed: "Last run exited with \(agent.lastExit ?? 0)"
        case .off: "Off"
        }
    }

    private var subtitle: String {
        var parts = [agent.schedule]
        switch agent.status {
        case .running: parts.append("running")
        case .failed: parts.append("last exit \(agent.lastExit ?? 0)")
        case .waiting: parts.append("last exit 0")
        case .off: parts.append("off")
        }
        return parts.joined(separator: " · ")
    }

    private func openLog() {
        let fm = FileManager.default
        // Prefer the error log when it has content, else stdout.
        let candidates = [agent.stderrPath, agent.stdoutPath].compactMap { $0 }.filter {
            $0.hasPrefix("/") && Agent.isRegularFile(URL(fileURLWithPath: $0))
        }
        let pick = candidates.first { ((try? fm.attributesOfItem(atPath: $0)[.size] as? Int) ?? 0) > 0 }
            ?? candidates.first
        guard let path = pick else { store.lastError = "No regular log file is available yet."; return }
        // Console.app follows the file live.
        NSWorkspace.shared.open([URL(fileURLWithPath: path)],
                                withApplicationAt: URL(fileURLWithPath: "/System/Applications/Utilities/Console.app"),
                                configuration: NSWorkspace.OpenConfiguration())
    }

    private func reveal() {
        let path = agent.scriptPath ?? agent.plistURL.path
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: (path as NSString).expandingTildeInPath)])
    }
}

/// Collapsible list of archived scripts: restore, or delete the plist for good (2 clicks).
struct ArchivedSection: View {
    let store: AgentStore
    @Bindable var ui: AddDraft

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { ui.showArchived.toggle() } label: {
                HStack(spacing: 4) {
                    Image(systemName: ui.showArchived ? "chevron.down" : "chevron.right").frame(width: 10)
                    Text("Archived (\(store.archived.count))")
                    Spacer()
                }
                .font(.caption).foregroundStyle(.secondary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 12).padding(.vertical, 6)

            if ui.showArchived {
                ForEach(store.archived) { agent in
                    HStack(spacing: 10) {
                        Text(agent.name).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                        Spacer()
                        Button("Restore") { store.restore(agent) }
                            .help("Put it back in the list, switched off")
                        Button { ui.confirm("delete:\(agent.label)") { store.deleteForever(agent) } } label: {
                            if ui.confirming == "delete:\(agent.label)" {
                                Text("Delete forever?").foregroundStyle(.red)
                            } else {
                                Image(systemName: "trash")
                            }
                        }
                        .help("Delete its LaunchAgent for good (click twice). The script file is kept.")
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .padding(.horizontal, 12).padding(.leading, 14).padding(.vertical, 4)
                }
                .padding(.bottom, 4)
            }
        }
    }
}

struct AddForm: View {
    let store: AgentStore
    @Bindable var draft: AddDraft

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("/path/to/script.sh", text: $draft.path)
                    .textFieldStyle(.roundedBorder)
                Button("Choose…") { choose() }
            }
            TextField("Name (e.g. backup-photos)", text: $draft.name)
                .textFieldStyle(.roundedBorder)
            HStack {
                Text("Every")
                TextField("", value: $draft.minutes, format: .number)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 60)
                Text("min (0 = only at load)").foregroundStyle(.secondary)
            }
            .font(.callout)
            HStack {
                Toggle("Run when turned on", isOn: $draft.runAtLoad).toggleStyle(.checkbox).font(.callout)
                Spacer()
                Button("Add") {
                    let url = URL(fileURLWithPath: (draft.path as NSString).expandingTildeInPath)
                    guard FileManager.default.fileExists(atPath: url.path) else {
                        store.lastError = "Script not found: \(url.path)"; return
                    }
                    store.add(script: url, name: draft.name, intervalMinutes: max(0, draft.minutes), runAtLoad: draft.runAtLoad)
                    if store.lastError == nil { draft.resetFields() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(draft.path.isEmpty || draft.name.isEmpty)
            }
        }
        .padding(12)
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Claude")
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            draft.path = url.path
            if draft.name.isEmpty { draft.name = url.deletingPathExtension().lastPathComponent }
        }
    }
}

@MainActor
enum Snapshot {
    static func write(_ view: some View, to path: String) {
        let host = NSHostingView(rootView: view)
        host.frame.size = host.fittingSize
        let win = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        win.contentView = host
        host.layoutSubtreeIfNeeded()
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
        print("snapshot \(Int(host.fittingSize.width))x\(Int(host.fittingSize.height)) -> \(path)")
        exit(0)
    }
}
