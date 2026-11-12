import Foundation

/// What an app says when the daemon doesn't know its connection as the person (#561, `Welcome.unverified`,
/// `DaemonStore.isUnverified`): person-only answers come back `personRequired`. ONE wording for every surface (agent
/// questions, approval sheets, error alerts, the window banner).
public enum PersonVerification {
    /// Why an answer was refused and how to fix it.
    public static let refusal = """
        This window isn't verified as you, so Percolator won't take your answer from it. Choose Verify Again, or quit \
        and reopen Percolator.
        """

    /// The banner shown while the connection is unverified.
    public static let banner = """
        This window isn't verified as you: it can't answer agents' questions or approvals, and websites ask for \
        approval as if an agent opened them.
        """
}
