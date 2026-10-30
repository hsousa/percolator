/// Which slash commands the composer treats as claude's (#197): the agent's own list (`live`, claude's init line) united
/// with its project's last known one (the latest launch's `initialize` and init lists), since the live list can be the
/// narrower of the two; the host's (the catalog probe's) only while both are empty.
public enum SlashCommandSource {
    /// `live` first, then the project's names it lacks, each in its own order; `host` when that union is empty.
    public static func known(live: [String], project: [String]?, host: [String]) -> [String] {
        var seen = Set<String>()
        let united = (live + (project ?? [])).filter { seen.insert($0).inserted }
        return united.isEmpty ? host : united
    }
}
