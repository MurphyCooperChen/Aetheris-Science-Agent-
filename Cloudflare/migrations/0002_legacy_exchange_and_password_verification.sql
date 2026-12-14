-- Legacy KV -> D1 transition metadata. Token hashes only; no bearer tokens or
-- plaintext password verifiers are stored in this table.
ALTER TABLE accounts ADD COLUMN legacy_password_verified_at INTEGER;

CREATE TABLE IF NOT EXISTS legacy_session_exchanges (
  token_hash TEXT PRIMARY KEY,
  account_id TEXT NOT NULL,
  device_id TEXT NOT NULL,
  expires_at INTEGER NOT NULL,
  created_at INTEGER NOT NULL
) STRICT;

CREATE INDEX IF NOT EXISTS idx_legacy_session_exchanges_account
  ON legacy_session_exchanges(account_id);
CREATE INDEX IF NOT EXISTS idx_legacy_session_exchanges_expiry
  ON legacy_session_exchanges(expires_at);
