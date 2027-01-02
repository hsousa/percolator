import Testing
@testable import PercolatorProtocol

/// #1726: what may be cloned. The text is hostile until read.
@Suite(.timeLimit(.minutes(1))) struct CloneSourceTests {
    @Test(arguments: [
        ("acme/Widgets", "https://github.com/acme/Widgets", "Widgets", "acme/Widgets"),
        (" https://github.com/acme/widgets.git ", "https://github.com/acme/widgets.git", "widgets", "acme/widgets"),
        ("https://github.com/acme/widgets/issues/12?x=1#y", "https://github.com/acme/widgets", "widgets", "acme/widgets"),
        ("github.com/acme/widgets", "https://github.com/acme/widgets", "widgets", "acme/widgets"),
        ("gitlab.com/g/sub/app/-/merge_requests/3", "https://gitlab.com/g/sub/app", "app", "https://gitlab.com/g/sub/app"),
        ("git@github.com:acme/widgets.git", "git@github.com:acme/widgets.git", "widgets", "acme/widgets"),
        ("ssh://git@Example.com:2222/team/app.git", "ssh://git@example.com:2222/team/app.git", "app", "ssh://git@example.com:2222/team/app.git"),
        ("git+ssh://git@example.com/app", "ssh://git@example.com/app", "app", "ssh://git@example.com/app"),
        ("work:team/app", "work:team/app", "app", "work:team/app"),
        ("http://localhost:3000/me/app/", "http://localhost:3000/me/app", "app", "http://localhost:3000/me/app"),
        ("https://git.example.com/one%20two.git", "https://git.example.com/one%20two.git", "one two", "https://git.example.com/one%20two.git"),
    ])
    func readsEverySpelling(text: String, url: String, name: String, title: String) throws {
        let source = try CloneSource(parsing: text)
        #expect(source.url == url)
        #expect(source.name == name)
        #expect(source.title == title)
    }

    @Test(arguments: [
        "", "widgets", "--upload-pack=touch /tmp/x", "--upload-pack=x/y", "-u/x", "ext::sh -c touch% /tmp/x", "ext::sh/x", "fd::17/foo", "ext::https://a.b/c/d",
        "file:///etc/repo", "/etc/repo", "./a/b", "../a", "~/a", "~a/b", "ftp://example.com/a/b", "javascript://a.b/c",
        "ssh://-oProxyCommand=x/a/b", "ssh://-oProxyCommand=x@host/a", "-oProxyCommand=x:a/b", "-x@host:a/b", "a@b@host:c/d",
        "git@host:-x/y", "ssh://host/-x", "https://github.com/-x/y", "host:", "https://github.com/acme", "https://github.com/", "https://example.com",
        "https://example.com/../x", "https://example.com/a/%2e%2e", "https://example.com/a%2Fb/..%2Fc", "https://example.com/a/b%0aHost:x", "https://example.com/a/.git",
        "acme/widg\u{202E}ets", "acme/wid gets", "acme/wid\ngets", "acme\\widgets/x", "ssh://host/a?x=1", "https://[::1]/a/b", "github.com/acme",
    ])
    func refusesWhatIsNoRemoteRepository(text: String) {
        #expect(throws: CloneSource.Refusal.notAnAddress) { try CloneSource(parsing: text) }
    }

    /// A password is never taken; a user alone may be a token, which git would write into the clone's config.
    @Test func keepsNoCredentials() throws {
        #expect(throws: CloneSource.Refusal.password) { try CloneSource(parsing: "https://me:secret@github.com/acme/widgets") }
        #expect(throws: CloneSource.Refusal.password) { try CloneSource(parsing: "ssh://git:secret@example.com/acme/widgets") }
        #expect(try CloneSource(parsing: "https://ghp_token@github.com/acme/widgets").url == "https://github.com/acme/widgets")
    }

    @Test func aLongAddressIsRefused() {
        #expect(throws: CloneSource.Refusal.notAnAddress) { try CloneSource(parsing: "a/" + String(repeating: "b", count: 3000)) }
        #expect(throws: CloneSource.Refusal.notAnAddress) { try CloneSource(parsing: "a/" + String(repeating: "b", count: 300)) }
    }
}
