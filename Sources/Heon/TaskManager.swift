// Héon — gestionnaire de tâches (Fenêtre › Gestionnaire de tâches, ⇧⎋, comme Chrome) : mémoire et processeur
// de Héon et de chaque page ouverte, pour trouver l'onglet qui ralentit le Mac et l'endormir ou le recharger.
// Mesuré toutes les 2 s, seulement tant que la fenêtre est ouverte.
import AppKit
import SwiftUI
import HeonCore

/// Un processus de page WebKit : plusieurs onglets d'un même site peuvent le partager.
struct TaskRow: Identifiable, Equatable {
    let id: Int32            // pid (0 = Héon lui-même)
    var tabs: [String]       // onglets servis par ce processus
    var title: String
    var mb: Int
    var cpu: Double          // % d'un cœur
}

@MainActor @Observable
final class TaskMonitor {
    static let shared = TaskMonitor()
    private(set) var rows: [TaskRow] = []
    private var lastCPU: [Int32: (ns: UInt64, at: TimeInterval)] = [:]
    private var timer: Timer?
    private var users = 0

    func start() {
        users += 1
        guard timer == nil else { return }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in MainActor.assumeIsolated { TaskMonitor.shared.refresh() } }
    }
    func stop() {
        users = max(0, users - 1)
        guard users == 0 else { return }
        timer?.invalidate(); timer = nil; lastCPU = [:]
    }

    /// Mémoire (Mo) et temps processeur cumulé (ns) d'un processus.
    nonisolated static func usage(_ pid: Int32) -> (mb: Int, ns: UInt64)? {
        var info = rusage_info_v4()
        let ok = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        guard ok == 0 else { return nil }
        // temps en unités mach (≠ ns sur Apple Silicon)
        var tb = mach_timebase_info_data_t(); mach_timebase_info(&tb)
        let ticks = info.ri_user_time + info.ri_system_time
        return (Int(info.ri_phys_footprint / 1_048_576), ticks * UInt64(tb.numer) / UInt64(max(tb.denom, 1)))
    }

    func refresh() {
        let e = WebEngine.shared, store = Store.shared
        var byPid: [Int32: [String]] = [:]
        for id in e.liveIds { if let p = e.pid(id) { byPid[p, default: []].append(id) } }
        let now = Date().timeIntervalSince1970
        var out: [TaskRow] = []
        func cpu(_ pid: Int32, _ ns: UInt64) -> Double {
            defer { lastCPU[pid] = (ns, now) }
            guard let l = lastCPU[pid], now > l.at, ns >= l.ns else { return 0 }
            return Double(ns - l.ns) / 1e9 / (now - l.at) * 100
        }
        let me = getpid()
        if let u = Self.usage(me) { out.append(TaskRow(id: 0, tabs: [], title: T("Héon (fenêtres, barre latérale)"), mb: u.mb, cpu: cpu(me, u.ns))) }
        for (pid, ids) in byPid {
            guard let u = Self.usage(pid) else { continue }
            let names = ids.map { store.label($0) }.filter { !$0.isEmpty }
            let title = names.count > 1 ? names[0] + " " + T("et {0} autre(s)", "\(names.count - 1)") : (names.first ?? "?")
            out.append(TaskRow(id: pid, tabs: ids, title: title, mb: u.mb, cpu: cpu(pid, u.ns)))
        }
        // Héon en tête, puis les pages, la plus gourmande d'abord
        rows = out.sorted { a, b in a.id == 0 ? true : b.id == 0 ? false : a.mb > b.mb }
        lastCPU = lastCPU.filter { p, _ in p == me || byPid[p] != nil }
    }
}

struct TaskManagerView: View {
    @State private var m = TaskMonitor.shared
    var body: some View {
        let visible = AppDelegate.shared.visibleIds
        VStack(spacing: 0) {
            HStack {
                Text(T("Page")).frame(maxWidth: .infinity, alignment: .leading)
                Text(T("Mémoire")).frame(width: 80, alignment: .trailing)
                Text(T("Processeur")).frame(width: 80, alignment: .trailing)
                Color.clear.frame(width: 96)
            }
            .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 16).padding(.top, 34).padding(.bottom, 6)
            List(m.rows) { r in
                HStack {
                    Group {
                        if let id = r.tabs.first { FaviconView(tabId: id, size: 16) } else { Image(systemName: "macwindow").frame(width: 16) }
                    }.frame(width: 18)
                    Text(r.title).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        .help(r.tabs.map { Store.shared.label($0) }.joined(separator: "\n"))
                    Text(r.mb >= 1024 ? String(format: "%.1f Go", Double(r.mb) / 1024) : "\(r.mb) Mo")
                        .monospacedDigit().foregroundStyle(r.mb >= 1024 ? .red : r.mb >= 500 ? .orange : .primary)
                        .frame(width: 80, alignment: .trailing)
                    Text(String(format: "%.0f %%", r.cpu)).monospacedDigit()
                        .foregroundStyle(r.cpu >= 50 ? .red : r.cpu >= 15 ? .orange : .primary)
                        .frame(width: 80, alignment: .trailing)
                    Group {
                        if r.id == 0 { Color.clear }
                        else if r.tabs.contains(where: { visible.contains($0) }) {
                            // page affichée : recharger libère la mémoire qu'elle a accumulée
                            Button(T("Recharger")) { for id in r.tabs where visible.contains(id) { WebEngine.shared.existing(id)?.reload() } }
                        } else {
                            Button(T("Endormir")) { r.tabs.forEach { WebEngine.shared.destroy($0) }; m.refresh() }
                        }
                    }.frame(width: 96, alignment: .trailing)
                }
                .padding(.vertical, 2)
            }
            HStack {
                let total = m.rows.reduce(0) { $0 + $1.mb }
                Text(T("Total : {0}", total >= 1024 ? String(format: "%.1f Go", Double(total) / 1024) : "\(total) Mo"))
                Text(T("· sans les processus partagés de WebKit (affichage, réseau)")).foregroundStyle(.secondary)
                Spacer()
            }.font(.caption).padding(10)
        }
        .onAppear { TaskMonitor.shared.start() }
        .onDisappear { TaskMonitor.shared.stop() }
    }
}
