import SwiftUI
import UIKit

/// What to do on the Mac to pair it. Scanning the code arrives with pairing (#433); until then the button stays off.
struct PairMacSheet: View {
    let flavor: AppFlavor
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                List {
                    Section {
                        // The Mac's labels (RemoteAccessSection): "Pair a device…" stays off until remote access is on.
                        step(1, "Open **\(flavor.macAppName)** Settings and choose **Remote access**.")
                        step(2, "Turn on **Remote access**, then click **Pair a device…**.")
                        step(3, "Scan the code it shows with this \(UIDevice.current.localizedModel).")
                    } header: {
                        Text("On the Mac you want to reach from here:")
                            .textCase(nil)
                    } footer: {
                        Text("A \(flavor.build.rawValue) build pairs only with \(flavor.macAppName).")
                    }
                }
                VStack(spacing: 8) {
                    Button("Scan Pairing Code", systemImage: "qrcode.viewfinder") {}
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .frame(maxWidth: .infinity)
                        .disabled(true)
                        .accessibilityIdentifier("pair.scan")
                    Text("Scanning arrives in a coming build.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding()
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Pair a Mac")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { dismiss() }
                        .accessibilityIdentifier("pair.close")
                }
            }
        }
    }

    private func step(_ number: Int, _ text: LocalizedStringKey) -> some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: "\(number).circle.fill").foregroundStyle(.tint)
        }
    }
}
