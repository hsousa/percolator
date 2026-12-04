import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Settings ▸ About ▸ Export Logs… (#1258): this run's `dev.percolator.*` entries of the last day (Client `LogExport`)
/// as a text file in the share sheet. `-UITesting` writes the file but shows its name and size in
/// `settings.export-logs-result` instead of the sheet (the system sheet is a manual check).
struct LogExportRow: View {
    let hosts: HostsStore
    let flavor: AppFlavor
    var isUITesting = false
    @State private var exporting = false
    @State private var result: String?
    @State private var failure: String?
    @State private var window = WindowBox()

    static let span: TimeInterval = 24 * 60 * 60

    var body: some View {
        Button {
            Task { await export() }
        } label: {
            HStack {
                Text("Export Logs…")
                Spacer()
                if exporting { ProgressView() }
            }
        }
        .disabled(exporting)
        .accessibilityIdentifier("settings.export-logs")
        .background(WindowReader(box: window))
        .alert("Couldn’t Export Logs", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(verbatim: failure ?? "")
        }
        if let result {
            LabeledContent("Exported", value: result)
                .accessibilityIdentifier("settings.export-logs-result")
        }
    }

    private func export() async {
        guard !exporting else { return }
        exporting = true
        defer { exporting = false }
        let now = Date()
        let window = ProtocolVersion.window
        let header = LogExport.Header(
            app: "Percolator \(AppVersion.main().display)", flavor: flavor.build.rawValue, protocolVersion: window.current,
            protocolWindow: "\(window.minimumPeer)-\(window.current)", exportedAt: now, hosts: LogExport.hosts(of: hosts)
        )
        do {
            let lines = try await LogExport.collect(since: now.addingTimeInterval(-Self.span))
            let data = Data(LogExport.render(header: header, lines: lines).utf8)
            let name = LogExport.fileName(at: now)
            if isUITesting {
                let (folder, file) = try IOSShareSheet.write(data, named: name)
                defer { try? FileManager.default.removeItem(at: folder) }
                let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                result = "\(name), \(size) bytes, \(lines.count) entries"
            } else {
                try await IOSShareSheet.share(data, named: name, over: self.window.window)
            }
        } catch is CancellationError {
            return
        } catch {
            failure = error.localizedDescription
        }
    }
}
