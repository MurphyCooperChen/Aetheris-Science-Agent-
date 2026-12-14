-- Account-authenticated update channels. Channel manifests remain signed in R2;
-- D1 only records published channel state and per-account check audits.

CREATE TABLE IF NOT EXISTS update_releases (
  channel TEXT PRIMARY KEY,
  version TEXT NOT NULL,
  build TEXT NOT NULL,
  file TEXT NOT NULL,
  sha256 TEXT NOT NULL,
  size INTEGER NOT NULL,
  key_id TEXT,
  published_at TEXT,
  manifest_key TEXT NOT NULL,
  updated_at INTEGER NOT NULL
) STRICT;

CREATE TABLE IF NOT EXISTS update_checks (
  id TEXT PRIMARY KEY,
  account_id TEXT,
  device_id TEXT,
  channel TEXT NOT NULL,
  current_version TEXT NOT NULL,
  current_build TEXT,
  latest_version TEXT,
  latest_build TEXT,
  update_available INTEGER NOT NULL CHECK (update_available IN (0, 1)),
  created_at INTEGER NOT NULL
) STRICT;

CREATE INDEX IF NOT EXISTS idx_update_checks_account_time
  ON update_checks(account_id, created_at);
CREATE INDEX IF NOT EXISTS idx_update_checks_channel_time
  ON update_checks(channel, created_at);
