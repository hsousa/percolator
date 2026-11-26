internal import GRDB

/// The numbered migrations, in order. Append only: a shipped migration is never edited, renamed or removed (`1-conversations`
/// was edited once, for #869, before any database left dev builds: the #890 epic shipped as one).
enum Schema {
    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("1-conversations", migrate: conversations)
        return migrator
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
    }
}
