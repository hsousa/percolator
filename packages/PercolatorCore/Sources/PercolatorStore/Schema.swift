internal import GRDB

/// The numbered migrations, in order. Append only: a shipped migration is never edited, renamed or removed (`1-conversations`
/// was edited for #869 and #870, before any database was in use: the #890 epic ships as one).
enum Schema {
    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("1-conversations", migrate: conversations)
        migrator.registerMigration("2-host-stores", migrate: hostStores)
        migrator.registerMigration("3-state", migrate: state)
        migrator.registerMigration("4-agent-logs", migrate: agentLogs)
        migrator.registerMigration("5-drop-browser-grants", migrate: dropBrowserGrants)
        return migrator
    }

    /// Browser site approval is gone (#1240, ADR 0039): its saved Allow/Deny decisions go with it.
    private static func dropBrowserGrants(_ db: Database) throws {
        try db.execute(sql: "DROP TABLE IF EXISTS browserGrant")
    }

    /// The host-level stores (#1003): one JSON-per-entity table each (`EntityTable`).
    private static func hostStores(_ db: Database) throws {
        let tables = [
            "account", "retiredAccount", "accountDefault", "device", "hostCache", "rememberedProject", "browserGrant",
            "worktreeSlot", "trustedFiles",
        ]
        for table in tables {
            try db.execute(sql: """
                CREATE TABLE \(table) (
                    owner TEXT NOT NULL DEFAULT '',
                    id TEXT NOT NULL,
                    json BLOB NOT NULL,
                    PRIMARY KEY (owner, id)
                )
                """)
        }
    }

    /// `StateStore`'s projects, sessions and sidebar (#1001): one JSON payload per entity, the only truth per row; `id`
    /// and owner ids are the only columns. A session's layout and tabs live in its payload, so they commit with it.
    private static func state(_ db: Database) throws {
        try db.execute(sql: """
            CREATE TABLE project (
                id TEXT PRIMARY KEY NOT NULL,
                json BLOB NOT NULL
            );

            CREATE TABLE session (
                id TEXT PRIMARY KEY NOT NULL,
                projectID TEXT NOT NULL REFERENCES project(id) ON DELETE CASCADE,
                json BLOB NOT NULL
            );
            CREATE INDEX session_project ON session(projectID);

            CREATE TABLE sidebar (
                id INTEGER PRIMARY KEY CHECK (id = 1),
                json BLOB NOT NULL
            );
            """)
    }

    /// Each agent's prompt queue and tasks (#1002): one JSON payload per agent; a row goes with its session.
    private static func agentLogs(_ db: Database) throws {
        for table in ["promptQueue", "taskLog"] {
            try db.execute(sql: """
                CREATE TABLE \(table) (
                    agentID TEXT PRIMARY KEY NOT NULL,
                    sessionID TEXT NOT NULL REFERENCES session(id) ON DELETE CASCADE,
                    json BLOB NOT NULL
                );
                CREATE INDEX \(table)_session ON \(table)(sessionID);
                """)
        }
    }

    /// ADR 0028. `payload` is the only truth per row; every other row column but the keys is derived from it.
    /// `INTEGER PRIMARY KEY` row ids survive `VACUUM` (rowid aliases are never renumbered).
    private static func conversations(_ db: Database) throws {
        try db.execute(sql: """
            CREATE TABLE conversation (
                id TEXT PRIMARY KEY NOT NULL,
                agentID TEXT NOT NULL,
                sessionID TEXT NOT NULL,
                projectID TEXT NOT NULL,
                provider TEXT NOT NULL,
                providerConversationID TEXT,
                parentID TEXT REFERENCES conversation(id) ON DELETE SET NULL,
                cutPosition INTEGER,
                startedAt DOUBLE NOT NULL,
                endedAt DOUBLE,
                info BLOB
            );
            CREATE UNIQUE INDEX conversation_provider ON conversation(provider, providerConversationID)
                WHERE providerConversationID IS NOT NULL;
            CREATE UNIQUE INDEX conversation_open ON conversation(agentID) WHERE endedAt IS NULL;
            CREATE INDEX conversation_agent ON conversation(agentID, startedAt);
            CREATE INDEX conversation_session ON conversation(sessionID);
            CREATE INDEX conversation_project ON conversation(projectID);

            CREATE TABLE item (
                id INTEGER PRIMARY KEY,
                conversationID TEXT NOT NULL REFERENCES conversation(id) ON DELETE CASCADE,
                position INTEGER NOT NULL,
                seq INTEGER NOT NULL,
                kind TEXT NOT NULL,
                time DOUBLE,
                messageID TEXT,
                text TEXT,
                toolNames TEXT,
                toolInputs TEXT,
                payload BLOB NOT NULL,
                UNIQUE (conversationID, position)
            );
            CREATE INDEX item_message ON item(messageID) WHERE messageID IS NOT NULL;

            CREATE TABLE toolResult (
                id INTEGER PRIMARY KEY,
                conversationID TEXT NOT NULL REFERENCES conversation(id) ON DELETE CASCADE,
                toolUseID TEXT NOT NULL,
                seq INTEGER NOT NULL,
                isError BOOLEAN NOT NULL,
                text TEXT,
                payload BLOB NOT NULL,
                UNIQUE (conversationID, toolUseID)
            );

            CREATE TABLE blob (
                sha256 TEXT PRIMARY KEY NOT NULL,
                mime TEXT NOT NULL,
                data BLOB NOT NULL
            );

            CREATE TABLE blobRef (
                resultID INTEGER NOT NULL REFERENCES toolResult(id) ON DELETE CASCADE,
                sha256 TEXT NOT NULL REFERENCES blob(sha256),
                PRIMARY KEY (resultID, sha256)
            );
            CREATE INDEX blobRef_blob ON blobRef(sha256);
            """)
        try search(db)
    }

    /// The full-text index over item rows (#870), keyed by `item.id`. Contentless (it stores no text: snippets come from
    /// the item's columns); triggers keep it in step with every item write, fork copy and cascading delete.
    private static func search(_ db: Database) throws {
        // Only what a person typed, an agent replied and the tools it called; the caller leaves the columns of the rest
        // (subagent items) empty.
        let insert = """
            INSERT INTO search (rowid, text, toolNames, toolInputs)
            SELECT new.id, new.text, new.toolNames, new.toolInputs
            WHERE new.kind IN ('user', 'assistant') AND coalesce(new.text, new.toolNames, new.toolInputs) IS NOT NULL;
            """
        try db.execute(sql: """
            CREATE VIRTUAL TABLE search USING fts5(
                text, toolNames, toolInputs, content='', contentless_delete=1, tokenize='trigram remove_diacritics 1'
            );
            CREATE TRIGGER search_insert AFTER INSERT ON item BEGIN
                \(insert)
            END;
            CREATE TRIGGER search_update AFTER UPDATE ON item BEGIN
                DELETE FROM search WHERE rowid = old.id;
                \(insert)
            END;
            CREATE TRIGGER search_delete AFTER DELETE ON item BEGIN
                DELETE FROM search WHERE rowid = old.id;
            END;
            """)
    }
}
