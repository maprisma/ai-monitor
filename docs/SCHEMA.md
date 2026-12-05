# Maprisma AI Monitor — Shared SQLite Schema Contract

This database is shared between the **Omarchy AI Monitor plugin** (`ubruckhaus.ai-monitor`, Python)
and the **Maprisma AI Monitor desktop app** (Dart/Flutter). Both processes may run concurrently
against the same file.

## Location & permissions

- **Data directory:** `$XDG_DATA_HOME/ai-monitor` (default `~/.local/share/ai-monitor`), mode `0700`,
  regular directory owned by the current user, not a symlink, never group- or world-writable.
- **Database file:** `<data_dir>/ai-monitor.sqlite3` (plus `-wal` and `-shm`), mode `0600`,
  regular files owned by the current user, never symlinks.
- **Shared config file:** `$XDG_CONFIG_HOME/ai-monitor/config.json` (default `~/.config/ai-monitor/config.json`),
  mode `0600`, max `64 KiB`, atomic writes preserving unknown keys. An unusable or unsafe config file
  is treated as safe defaults and never overwritten.

## SQLite connection pragmas

Every connection opened by either writer MUST configure:

```sql
PRAGMA busy_timeout = 5000;
PRAGMA journal_mode = WAL;
PRAGMA synchronous = NORMAL;
PRAGMA foreign_keys = ON;
```

Deterministic scalar SQL functions registered on every connection:

- `aim_topic_key(topic TEXT) -> TEXT`: sanitized, space-collapsed, full-Unicode casefolded,
  capped at 60 chars, iterated to a fixed point; empty maps to `general`.
- `aim_topic_loose(topic TEXT) -> TEXT`: `aim_topic_key(topic)` with `<`, `>`, `&` stripped and
  whitespace re-collapsed (for search/history filters only; never for mute or delete).

## Compatibility rules

1. **Additive-only migrations:** `PRAGMA user_version` tracks the schema version (currently `3`).
   Migrations run inside `BEGIN IMMEDIATE` and re-check `PRAGMA user_version` under the write lock.
2. **Forward compatibility:** If `PRAGMA user_version` is higher than a reader's known version, the
   database MUST be opened as-is without failing or downgrading.
3. **Never drop or rename columns.** No SQL `CHECK` constraints on `status`, `outcome`, or `kind`,
   so newer enum values never break older writers/readers.
4. **Live duration rule:** While `status = 'active'`, `active_seconds` holds the accumulated total
   up to `updated_at`; live time is `active_seconds + MAX(0, now - updated_at)`. Every write to an
   active work folds elapsed time in; `paused` freezes it; resuming restarts counting from the
   resume timestamp.
5. **Secure deletion:** Bulk or privacy deletions (`clear_all`, `delete_topic`, muted-topic removal)
   enable `PRAGMA secure_delete = ON` for the delete transaction, restore `OFF`, and execute
   `PRAGMA wal_checkpoint(TRUNCATE)`.

## Schema history

### Version 1 — Core work log

```sql
CREATE TABLE IF NOT EXISTS works (
    id TEXT PRIMARY KEY,
    title TEXT NOT NULL,
    topic TEXT,
    description TEXT,
    summary TEXT,
    highlights_json TEXT NOT NULL DEFAULT '[]',
    tags_json TEXT NOT NULL DEFAULT '[]',
    status TEXT NOT NULL,
    outcome TEXT,
    agent TEXT,
    model TEXT,
    client TEXT,
    language TEXT,
    started_at TEXT NOT NULL,
    updated_at TEXT NOT NULL,
    ended_at TEXT,
    active_seconds INTEGER NOT NULL DEFAULT 0,
    paused_at TEXT,
    input_tokens INTEGER,
    output_tokens INTEGER,
    cost_usd REAL,
    owner_pid INTEGER,
    owner_starttime INTEGER
);
CREATE INDEX IF NOT EXISTS works_started_at ON works(started_at);
CREATE INDEX IF NOT EXISTS works_status ON works(status);
CREATE INDEX IF NOT EXISTS works_ended_at ON works(ended_at);

CREATE TABLE IF NOT EXISTS notes (
    id INTEGER PRIMARY KEY,
    work_id TEXT NOT NULL REFERENCES works(id) ON DELETE CASCADE,
    ts TEXT NOT NULL,
    kind TEXT NOT NULL,
    text TEXT
);
CREATE INDEX IF NOT EXISTS notes_work ON notes(work_id, id);

CREATE TABLE IF NOT EXISTS meta (
    key TEXT PRIMARY KEY,
    value TEXT
);
```

### Version 2 — Agent billing snapshot per work

Adds nullable payment-type columns copied from `config.json["billing"]` when a work is started or
logged (later config changes never rewrite history):

```sql
ALTER TABLE works ADD COLUMN billing TEXT;       -- subscription | per_use | local | free | NULL
ALTER TABLE works ADD COLUMN billing_plan TEXT;  -- <= 40 chars, subscriptions only
```

### Version 3 — Normalize legacy MCP client names

Updates raw known MCP `clientInfo.name` values (e.g. `claude-code` → `Claude Code`,
`antigravity-client` → `Antigravity`, `gemini-cli-mcp-client` → `Gemini CLI`,
`codex-mcp-client` → `Codex`, `lm-studio` → `LM Studio`) to their human-readable agent labels.

## Future AI summaries invariant

AI Monitor makes zero network calls. If any future version adds AI-generated recaps, report data
may ONLY be sent to a loopback model server verified as owned by the current user's UID — never to
a Pi or agent CLI helper.
