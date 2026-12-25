CREATE TABLE IF NOT EXISTS accounts (
    id TEXT PRIMARY KEY,
    handle TEXT NOT NULL UNIQUE,
    password BLOB NOT NULL,
    salt BLOB NOT NULL,
    name TEXT NOT NULL,
    bio TEXT NOT NULL DEFAULT '',
    discoverable INTEGER NOT NULL DEFAULT 0 CHECK (discoverable IN (0, 1)),
    attendance INTEGER NOT NULL DEFAULT 0 CHECK (attendance IN (0, 1)),
    reviews INTEGER NOT NULL DEFAULT 0 CHECK (reviews IN (0, 1)),
    plans INTEGER NOT NULL DEFAULT 0 CHECK (plans IN (0, 1)),
    disabled INTEGER NOT NULL DEFAULT 0 CHECK (disabled IN (0, 1)),
    revision INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS sessions (
    token BLOB PRIMARY KEY,
    account TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    expires INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS session_account ON sessions(account);
CREATE TABLE IF NOT EXISTS follows (
    viewer TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    target TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    CHECK (viewer <> target),
    PRIMARY KEY (viewer, target)
);
CREATE TABLE IF NOT EXISTS blocks (
    owner TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    target TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    CHECK (owner <> target),
    PRIMARY KEY (owner, target)
);
CREATE TABLE IF NOT EXISTS journal (
    account TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    edition TEXT NOT NULL,
    payload TEXT NOT NULL,
    updated INTEGER NOT NULL,
    PRIMARY KEY (account, edition)
);
CREATE INDEX IF NOT EXISTS journal_edition ON journal(edition, updated DESC);
CREATE TABLE IF NOT EXISTS reports (
    reporter TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    subject TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    edition TEXT NOT NULL,
    reason TEXT NOT NULL,
    created INTEGER NOT NULL,
    PRIMARY KEY (reporter, subject, edition)
);
CREATE TABLE IF NOT EXISTS event_requests (
    account TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    fingerprint TEXT NOT NULL,
    payload TEXT NOT NULL,
    created INTEGER NOT NULL,
    PRIMARY KEY (account, fingerprint)
);
