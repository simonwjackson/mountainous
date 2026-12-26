-- dmail's tables, version 6 (Phonewave, services/modem/dmail/src/sms/store.rs, MIGRATIONS).
-- Nothing happens when they are there.
PRAGMA journal_mode = wal;
CREATE TABLE IF NOT EXISTS messages (
    id INTEGER PRIMARY KEY,
    peer TEXT NOT NULL,
    outgoing INTEGER NOT NULL,
    text TEXT NOT NULL,
    time INTEGER NOT NULL,
    state TEXT NOT NULL,
    read INTEGER NOT NULL,
    blocked INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS messages_by_peer ON messages (peer, time);
CREATE TABLE IF NOT EXISTS received (
    pdu BLOB PRIMARY KEY,
    arrived INTEGER NOT NULL,
    peer TEXT NOT NULL,
    reference INTEGER,
    total INTEGER,
    sequence INTEGER,
    text TEXT NOT NULL,
    time INTEGER NOT NULL,
    message INTEGER
);
CREATE TABLE IF NOT EXISTS archived (peer TEXT PRIMARY KEY);
CREATE TABLE IF NOT EXISTS blocked_numbers (number TEXT PRIMARY KEY);
CREATE TABLE IF NOT EXISTS reports (
    message INTEGER NOT NULL,
    reference INTEGER NOT NULL,
    outcome TEXT
);
CREATE INDEX IF NOT EXISTS reports_by_message ON reports (message);
CREATE INDEX IF NOT EXISTS reports_by_reference ON reports (reference);
CREATE VIRTUAL TABLE IF NOT EXISTS messages_text USING fts5 (
    text,
    content = 'messages',
    content_rowid = 'id',
    tokenize = 'unicode61 remove_diacritics 2'
);
CREATE TRIGGER IF NOT EXISTS messages_added AFTER INSERT ON messages BEGIN
    INSERT INTO messages_text (rowid, text) VALUES (new.id, new.text);
END;
CREATE TRIGGER IF NOT EXISTS messages_deleted AFTER DELETE ON messages BEGIN
    INSERT INTO messages_text (messages_text, rowid, text)
        VALUES ('delete', old.id, old.text);
    DELETE FROM reports WHERE message = old.id;
END;
CREATE TABLE IF NOT EXISTS calls (
    id INTEGER PRIMARY KEY,
    number TEXT NOT NULL,
    incoming INTEGER NOT NULL,
    outcome TEXT NOT NULL,
    started INTEGER NOT NULL,
    connected INTEGER NOT NULL,
    ended INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS mms_notices (
    transaction_id TEXT PRIMARY KEY,
    location TEXT NOT NULL,
    sender TEXT NOT NULL,
    size INTEGER,
    arrived INTEGER NOT NULL,
    expires INTEGER NOT NULL,
    attempts INTEGER NOT NULL DEFAULT 0,
    next_try INTEGER NOT NULL,
    message INTEGER
);
CREATE TABLE IF NOT EXISTS message_parts (
    message INTEGER NOT NULL,
    sequence INTEGER NOT NULL,
    content_type TEXT NOT NULL,
    name TEXT NOT NULL,
    path TEXT NOT NULL,
    size INTEGER NOT NULL,
    PRIMARY KEY (message, sequence)
);
CREATE TRIGGER IF NOT EXISTS message_parts_deleted AFTER DELETE ON messages BEGIN
    DELETE FROM message_parts WHERE message = old.id;
END;
CREATE TABLE IF NOT EXISTS port_parts (
    pdu BLOB PRIMARY KEY,
    arrived INTEGER NOT NULL,
    peer TEXT NOT NULL,
    port INTEGER NOT NULL,
    reference INTEGER NOT NULL,
    total INTEGER NOT NULL,
    sequence INTEGER NOT NULL,
    data BLOB NOT NULL
);
PRAGMA user_version = 6;
