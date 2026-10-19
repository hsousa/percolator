import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Adds an account (asks for its name, then signs in) or signs an existing one in again: a terminal running `claude`
/// under the account, where the person runs `/login`. The terminal belongs to no session; closing the sheet closes it,
/// and the account's identity is read again once it's gone.
struct AccountLoginSheet: View {
    enum Start: Identifiable, Hashable {
        case add
        case relogin(AccountID)

        var id: String {
            switch self {
            case .add: "add"
            case .relogin(let account): "relogin-\(account)"
            }
        }
    }

    private struct Login {
        let account: AccountID
        let terminal: TerminalInfo
    }

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let start: Start
    @State private var label = ""
    @State private var isWorking = false
    @State private var errorMessage: String?
    @State private var login: Login?
    @State private var isDismissed = false

    var body: some View {
        Group {
            if let login {
                LoginTerminalView(terminal: login.terminal) { refresh(login.account) }
                    .frame(minWidth: 680, minHeight: 440)
            } else {
                naming
            }
        }
        .navigationTitle(login == nil ? Text("Add Account") : Text("Sign In"))
        .toolbar {
            ToolbarItem(placement: login == nil ? .cancellationAction : .confirmationAction) {
                Button { dismiss() } label: { login == nil ? Text("Cancel") : Text("Done") }
                    .accessibilityIdentifier("account-login-done")
            }
            if login == nil, start == .add {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") { add() }
                        .disabled(label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isWorking)
                        .accessibilityIdentifier("add-account-confirm")
                }
            }
        }
        .task {
            if case .relogin(let account) = start { await openLogin(account) }
        }
        .onDisappear {
            isDismissed = true
            guard let login else { return }
            close(login)
        }
    }

    @ViewBuilder
    private var naming: some View {
        Form {
            if start == .add {
                TextField("Name", text: $label, prompt: Text("Work"))
                    .accessibilityIdentifier("account-label")
                    .onSubmit { add() }
                Text("A terminal opens next: run /login there to sign this account in.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if errorMessage == nil {
                ProgressView()
            }
            if let errorMessage {
                Text(errorMessage).foregroundStyle(.red)
            }
        }
        .formStyle(.grouped)
        .frame(width: 400)
    }

    private func add() {
        let label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty, !isWorking else { return }
        isWorking = true
        Task {
            do {
                let account = try await app.store.createAccount(label: label)
                await openLogin(account.id)
            } catch {
                errorMessage = UserMessage.text(for: error)
            }
            isWorking = false
        }
    }

    private func openLogin(_ account: AccountID) async {
        do {
            // The daemon opens it at 80x24; the terminal view sends its real size once it's laid out.
            let terminal = try await app.store.accountLoginTerminal(account)
            let opened = Login(account: account, terminal: terminal)
            if isDismissed {
                // The sheet went away while the terminal was opening: nobody will close it otherwise.
                close(opened)
            } else {
                login = opened
            }
        } catch {
            errorMessage = UserMessage.text(for: error)
        }
    }

    /// Closes a terminal that's still running (an exited one is already gone) and reads the account's identity again.
    private func close(_ login: Login) {
        let store = app.store
        Task {
            try? await store.closeTerminal(login.terminal.id)
            try? await store.refreshAccount(login.account)
        }
    }

    private func refresh(_ account: AccountID) {
        let store = app.store
        Task { try? await store.refreshAccount(account) }
    }
}

/// The login terminal's output, on the shared `TerminalSession`; tells the sheet once `claude` has exited.
private struct LoginTerminalView: View {
    @Environment(AppModel.self) private var app
    let terminal: TerminalInfo
    let onExit: () -> Void
    @State private var session: TerminalSession?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            (hasEnded
                ? Text("Claude exited. Close this sheet when you're done.")
                : Text("Run /login below to sign in, then quit Claude or press Done."))
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(Spacing.m)
                .accessibilityIdentifier("account-login-hint")
            Divider()
            ZStack {
                Color.clear
                if let session { TerminalSurfaceView(session: session) }
            }
        }
        .onAppear {
            guard session == nil else { return }
            session = app.terminalSessions.acquire(terminal.id)
        }
        .onDisappear {
            guard session != nil else { return }
            session = nil
            app.terminalSessions.release(terminal.id)
        }
        .onChange(of: hasEnded) { _, ended in
            if ended { onExit() }
        }
    }

    private var hasEnded: Bool {
        if case .ended = session?.phase { true } else { false }
    }
}
