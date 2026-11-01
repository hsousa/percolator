import AppKit
import PercolatorClient
import PercolatorProtocol
import PercolatorUI
import SwiftUI

/// Adds an account (asks for its name, then signs in) or signs an existing one in again, in the browser: the daemon
/// runs `claude auth login` under the account and answers with Claude's sign-in link, which opens in the default
/// browser. The sheet then follows `DaemonStore.accountLogins` until the daemon reports the result: success closes it,
/// a failure offers Try Again. Closing it any other way cancels the sign-in; the daemon removes an account it created
/// for a sign-in that didn't finish, and the sheet removes one a daemon restart left behind. Without a terminal the CLI
/// asks for the code the browser shows straight away, so the code field is the usual way to finish; a wrong code can be
/// pasted again.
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

    private enum Phase: Equatable {
        case naming
        case starting
        case waiting(AccountID, URL)
        case failed(String)
    }

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let start: Start
    @State private var label = ""
    /// The provider picked for a new account (nil until picked: the first available one).
    @State private var chosenProvider: ProviderID?
    @State private var nameError: String?
    @State private var phase: Phase = .naming
    /// The account being signed in (created by this sheet for `.add`).
    @State private var account: AccountID?
    /// Whether this sheet created `account`, so what an unfinished sign-in leaves behind goes with the sheet.
    @State private var createdAccount = false
    @State private var succeeded = false
    /// The sheet went away: a create or start still in flight undoes itself when it answers.
    @State private var isClosed = false
    /// The account was listed while this sign-in waited, so its disappearing means it was removed.
    @State private var wasListed = false
    /// The sign-in failed because its new account went from the list: the daemon's own result (sent after it removes a
    /// new account whose sign-in failed) replaces the message if it comes.
    @State private var awaitsResult: AccountID?

    /// The daemon's view of this sheet's sign-in, while it waits for the browser (or for the result that explains a
    /// removed account).
    private var observed: AccountLoginFlow.Observed? {
        let followed: AccountID? = switch phase {
        case let .waiting(account, _): account
        case .failed: awaitsResult
        case .naming, .starting: nil
        }
        guard let followed else { return nil }
        return AccountLoginFlow.Observed(
            state: app.store.accountLogins[followed], isListed: app.store.accounts.contains { $0.id == followed }
        )
    }

    /// The providers a new account can be for: the available ones, Claude first.
    private var availableProviders: [ProviderInfo] { AccountsGrouping.loginProviders(app.store.providers) }

    private var showsProviderPicker: Bool { AccountsGrouping.showsProviderPicker(isAdd: start == .add, available: availableProviders) }

    /// The provider this account signs in to (`AccountsGrouping.loginProvider`).
    private var loginProvider: ProviderID {
        var existing: Account?
        if case .relogin(let id) = start { existing = app.store.accounts.first { $0.id == id } }
        return AccountsGrouping.loginProvider(existing: existing, chosen: chosenProvider, available: availableProviders)
    }

    private var loginProviderName: String {
        ProviderDisplay.name(for: app.store.providerInfo(for: loginProvider))
    }

    var body: some View {
        Form { content }
            .formStyle(.grouped)
            .animation(Motion.toggle(reduceMotion: reduceMotion), value: loginProvider)
            .animation(Motion.toggle(reduceMotion: reduceMotion), value: showsProviderPicker)
            .frame(width: 440)
            .navigationTitle(start == .add && phase == .naming ? Text("Add Account") : Text("Sign In"))
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .accessibilityIdentifier("account-login-cancel")
                }
                ToolbarItem(placement: .confirmationAction) { primaryAction }
            }
            .onAppear {
                guard case .relogin(let id) = start, account == nil else { return }
                account = id
                // Unstructured, like Add: closing the sheet must not cancel the request and lose its answer, which
                // `begin` needs to stop a sign-in that started after the sheet went.
                Task { await begin() }
            }
            .onChange(of: observed) { _, observed in follow(observed) }
            .onDisappear {
                isClosed = true
                if !succeeded { abandon() }
            }
    }

    @ViewBuilder private var content: some View {
        switch phase {
        case .naming:
            if showsProviderPicker {
                Picker("Provider", selection: Binding(get: { loginProvider }, set: { chosenProvider = $0 })) {
                    ForEach(availableProviders) {
                        ProviderLabel(name: ProviderDisplay.name(for: $0), icon: ProviderIcon.icon(for: $0)).tag($0.id)
                    }
                }
                .accessibilityIdentifier("add-account-provider")
                .transition(.opacity)
            }
            TextField("Name", text: $label, prompt: Text("Work"))
                .accessibilityIdentifier("account-label")
                .onSubmit { Task { await add() } }
            Text("Your browser opens next to sign this account in to \(loginProviderName).")
                .font(.caption)
                .foregroundStyle(.secondary)
            if let nameError {
                Text(nameError).foregroundStyle(.statusError)
            }
        case .starting:
            HStack(spacing: Spacing.s) {
                ProgressView().controlSize(.small)
                Text("Starting sign-in…")
            }
        case let .waiting(account, url):
            waiting(account, url)
        case let .failed(message):
            Text(message)
                .foregroundStyle(.statusError)
                .accessibilityIdentifier("account-login-error")
        }
    }

    @ViewBuilder private var primaryAction: some View {
        switch phase {
        case .naming:
            Button("Add") { Task { await add() } }
                .disabled(label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .accessibilityIdentifier("add-account-confirm")
        case .failed:
            Button("Try Again") { Task { await retry() } }
                .accessibilityIdentifier("account-login-retry")
        case .starting, .waiting:
            EmptyView()
        }
    }

    @ViewBuilder private func waiting(_ account: AccountID, _ url: URL) -> some View {
        Section {
            HStack(spacing: Spacing.s) {
                ProgressView().controlSize(.small)
                waitingMessage(account)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("account-login-waiting")
            HStack {
                Button("Open Again") { open(url) }
                    .accessibilityIdentifier("account-login-open")
                Button("Copy Link") { copy(url) }
                    .accessibilityIdentifier("account-login-copy")
            }
        }
        if let state = app.store.accountLogins[account], state.takesCode {
            LoginCodeSection(account: account, state: state)
        }
    }

    private func waitingMessage(_ account: AccountID) -> Text {
        if app.store.accountLogins[account]?.takesCode == true {
            Text("Finish signing in in your browser, then paste the code it shows you here.")
        } else {
            Text("Finish signing in in your browser.")
        }
    }

    /// Creates the account under the typed name, then signs it in.
    private func add() async {
        let label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty, phase != .starting else { return }
        phase = .starting
        nameError = nil
        do {
            let created = try await app.store.createAccount(label: label, provider: AccountsGrouping.createProvider(loginProvider, pickerShown: showsProviderPicker)).id
            if isClosed {
                // Cancelled while the account was being created: nothing will sign it in.
                try? await app.store.removeAccount(created, force: true)
                return
            }
            account = created
            createdAccount = true
        } catch {
            nameError = UserMessage.text(for: error)
            phase = .naming
            return
        }
        await begin()
    }

    /// Starts the sign-in for `account` and opens its link.
    private func begin() async {
        guard let account else { return }
        phase = .starting
        wasListed = false
        awaitsResult = nil
        do {
            let url = try await app.store.startAccountLogin(account, isNew: createdAccount)
            if AccountLoginFlow.stopsStartedSignIn(isClosed: isClosed, error: nil) {
                // Cancelled while the sign-in was starting: stop it (the daemon removes a new account with it).
                try? await app.store.cancelAccountLogin(account)
                return
            }
            phase = .waiting(account, url)
            open(url)
        } catch {
            if AccountLoginFlow.stopsStartedSignIn(isClosed: isClosed, error: error) {
                // Whatever the daemon started has nobody to finish it.
                try? await app.store.cancelAccountLogin(account)
            } else {
                phase = .failed(UserMessage.text(for: error))
            }
        }
    }

    /// A new account the daemon removed after the failure is created again under the same name; otherwise the same
    /// account signs in again.
    private func retry() async {
        if AccountLoginFlow.retryRecreates(account: account, created: createdAccount, accounts: app.store.accounts) {
            account = nil
            createdAccount = false
            await add()
        } else {
            await begin()
        }
    }

    private func follow(_ observed: AccountLoginFlow.Observed?) {
        guard let observed else { return }
        if case .failed = phase {
            // Failed because the new account went: the daemon's result, if it comes, says why.
            if case .finished(error: let message?) = observed.state {
                phase = .failed(message)
                awaitsResult = nil
            }
            return
        }
        guard case let .waiting(account, _) = phase else { return }
        if observed.isListed { wasListed = true }
        switch AccountLoginFlow.outcome(of: observed, wasListed: wasListed) {
        case .succeeded:
            succeeded = true
            dismiss()
        case .failed(let message):
            phase = .failed(message)
            if createdAccount, !observed.isListed { awaitsResult = account }
        case .waiting:
            break
        }
    }

    /// The sheet closed before the sign-in finished: cancel it (the daemon removes an account created for it), and
    /// remove a created account that is still there without a login (a daemon restart left it).
    private func abandon() {
        guard let account else { return }
        let store = app.store, created = createdAccount
        Task {
            try? await store.cancelAccountLogin(account)
            if AccountLoginFlow.isLeftBehind(account, created: created, accounts: store.accounts) {
                try? await store.removeAccount(account, force: true)
            }
        }
    }

    private func open(_ url: URL) {
        // Under UI tests the browser step belongs to the test (it releases the fake claude): never open a real browser.
        guard AccountLoginFlow.opensInBrowser(url, isUITesting: app.options.isUITesting) else { return }
        NSWorkspace.shared.open(url)
    }

    private func copy(_ url: URL) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
    }
}

/// The code the browser shows, pasted back once the CLI asks for it. Return submits; the field clears after a submit
/// and stays enabled, so a code the CLI rejects (it asks again) can be replaced. Its state starts over with each
/// sign-in.
private struct LoginCodeSection: View {
    @Environment(AppModel.self) private var app
    let account: AccountID
    let state: AccountLoginState
    @State private var code = ""
    @State private var codeError: String?
    @State private var isSubmitting = false
    @FocusState private var isFocused: Bool

    var body: some View {
        Section {
            TextField("Code", text: $code, prompt: Text("Paste the code from the browser"))
                .font(.title3.monospaced())
                .focused($isFocused)
                .onAppear { isFocused = true }
                .accessibilityIdentifier("account-login-code")
                .onSubmit(submit)
            Button("Submit Code", action: submit)
                .disabled(code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSubmitting)
                .accessibilityIdentifier("account-login-submit-code")
        } footer: {
            status
        }
    }

    @ViewBuilder private var status: some View {
        if let codeError {
            Text(codeError).foregroundStyle(.statusError)
        } else if state == .checkingCode {
            HStack(spacing: Spacing.s) {
                ProgressView().controlSize(.small)
                Text("Waiting for the result…")
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("account-login-code-status")
        } else if state == .codeRejected {
            Text("That code didn't work. Paste the code the browser shows and try again.")
                .foregroundStyle(.statusError)
                .accessibilityIdentifier("account-login-code-status")
        }
    }

    private func submit() {
        let code = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty, !isSubmitting else { return }
        isSubmitting = true
        codeError = nil
        Task {
            do {
                try await app.store.submitAccountLoginCode(account, code: code)
                // Ready for another code if the CLI asks again.
                self.code = ""
            } catch {
                codeError = UserMessage.text(for: error)
            }
            isSubmitting = false
        }
    }
}

/// `AccountLoginSheet`'s decisions, apart from the view so the unit tests can pin them.
enum AccountLoginFlow {
    enum Outcome: Equatable {
        case waiting
        case succeeded
        case failed(String)
    }

    /// What the sheet watches while it waits: its sign-in's state and whether its account is still listed.
    struct Observed: Equatable {
        var state: AccountLoginState?
        var isListed: Bool
    }

    /// What the sheet does with its sign-in while it waits for the browser. `wasListed`: the account was listed during
    /// this wait (a just-created account may not be yet), so not being listed now means it was removed.
    static func outcome(of observed: Observed, wasListed: Bool) -> Outcome {
        switch observed.state {
        case .finished(error: nil): .succeeded
        case .finished(error: let message?): .failed(message)
        // Cleared on reconnect: the daemon (and its sign-in) went away, or the connection dropped.
        case nil: .failed(String(localized: "The connection to Percolator's daemon was lost, so the sign-in stopped."))
        case .waiting, .needsCode, .checkingCode, .codeRejected:
            wasListed && !observed.isListed
                ? .failed(String(localized: "The account was removed, so the sign-in stopped."))
                : .waiting
        }
    }

    /// Try Again creates the account again when the sheet created it and the daemon has since removed it (its sign-in
    /// failed); otherwise the same account signs in again.
    static func retryRecreates(account: AccountID?, created: Bool, accounts: [Account]) -> Bool {
        guard created, let account else { return false }
        return !accounts.contains { $0.id == account }
    }

    /// A created account still listed without an email after its sign-in was abandoned (a daemon restart lost the
    /// sign-in that would have removed it).
    static func isLeftBehind(_ account: AccountID, created: Bool, accounts: [Account]) -> Bool {
        created && accounts.contains { $0.id == account && $0.email == nil }
    }

    /// Whether `begin` stops the sign-in it asked for: the sheet closed before the link came (a close never cancels
    /// the request itself, but the answer still finds the sheet gone), or the request was cancelled after all.
    static func stopsStartedSignIn(isClosed: Bool, error: (any Error)?) -> Bool {
        guard let error else { return isClosed }
        return error is CancellationError
    }

    /// Only http(s) links open, and never under UI tests.
    static func opensInBrowser(_ url: URL, isUITesting: Bool) -> Bool {
        ["http", "https"].contains(url.scheme?.lowercased() ?? "") && !isUITesting
    }
}
