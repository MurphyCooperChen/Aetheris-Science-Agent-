-- Aetheris identity foundation. Timestamps are Unix milliseconds as INTEGER;
-- only SHA-256 token hashes and password verifiers are persisted.

CREATE TABLE IF NOT EXISTS accounts (
  id TEXT PRIMARY KEY,
  email TEXT NOT NULL UNIQUE,
  display_name TEXT NOT NULL DEFAULT '',
  password_verifier TEXT NOT NULL,
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'disabled', 'deleted')),
  password_upgrade_required INTEGER NOT NULL DEFAULT 0 CHECK (password_upgrade_required IN (0, 1)),
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL,
  deleted_at INTEGER
) STRICT;

CREATE TABLE IF NOT EXISTS auth_devices (
  id TEXT PRIMARY KEY,
  account_id TEXT NOT NULL,
  public_key TEXT NOT NULL UNIQUE,
  name TEXT NOT NULL DEFAULT '',
  platform TEXT NOT NULL DEFAULT '',
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'revoked')),
  created_at INTEGER NOT NULL,
  last_used_at INTEGER,
  revoked_at INTEGER,
  revoke_reason TEXT,
  FOREIGN KEY (account_id) REFERENCES accounts(id) ON DELETE CASCADE
) STRICT;

CREATE INDEX IF NOT EXISTS idx_auth_devices_account
  ON auth_devices(account_id, created_at);
CREATE INDEX IF NOT EXISTS idx_auth_devices_status
  ON auth_devices(account_id, status);

CREATE TABLE IF NOT EXISTS auth_sessions (
  id TEXT PRIMARY KEY,
  account_id TEXT NOT NULL,
  device_id TEXT NOT NULL,
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'revoked')),
  absolute_expires_at INTEGER NOT NULL,
  created_at INTEGER NOT NULL,
  last_used_at INTEGER,
  revoked_at INTEGER,
  revoke_reason TEXT,
  FOREIGN KEY (account_id) REFERENCES accounts(id) ON DELETE CASCADE,
  FOREIGN KEY (device_id) REFERENCES auth_devices(id) ON DELETE CASCADE
) STRICT;

CREATE INDEX IF NOT EXISTS idx_auth_sessions_account
  ON auth_sessions(account_id, status);
CREATE INDEX IF NOT EXISTS idx_auth_sessions_device
  ON auth_sessions(device_id, status);
CREATE INDEX IF NOT EXISTS idx_auth_sessions_absolute_expiry
  ON auth_sessions(absolute_expires_at);

CREATE TABLE IF NOT EXISTS auth_access_tokens (
  token_hash TEXT PRIMARY KEY,
  session_id TEXT NOT NULL,
  account_id TEXT NOT NULL,
  device_id TEXT NOT NULL,
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'revoked')),
  expires_at INTEGER NOT NULL,
  created_at INTEGER NOT NULL,
  revoked_at INTEGER,
  revoke_reason TEXT,
  FOREIGN KEY (session_id) REFERENCES auth_sessions(id) ON DELETE CASCADE
) STRICT;

CREATE INDEX IF NOT EXISTS idx_auth_access_tokens_session
  ON auth_access_tokens(session_id);
CREATE INDEX IF NOT EXISTS idx_auth_access_tokens_expiry
  ON auth_access_tokens(expires_at);

CREATE TABLE IF NOT EXISTS refresh_tokens (
  token_hash TEXT PRIMARY KEY,
  session_id TEXT NOT NULL,
  account_id TEXT NOT NULL,
  device_id TEXT NOT NULL,
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'rotated', 'revoked')),
  expires_at INTEGER NOT NULL,
  created_at INTEGER NOT NULL,
  used_at INTEGER,
  revoked_at INTEGER,
  revoke_reason TEXT,
  replaced_by_hash TEXT,
  FOREIGN KEY (session_id) REFERENCES auth_sessions(id) ON DELETE CASCADE
) STRICT;

CREATE INDEX IF NOT EXISTS idx_refresh_tokens_session_status
  ON refresh_tokens(session_id, status);
CREATE INDEX IF NOT EXISTS idx_refresh_tokens_account_device
  ON refresh_tokens(account_id, device_id);
CREATE INDEX IF NOT EXISTS idx_refresh_tokens_expiry
  ON refresh_tokens(expires_at);

CREATE TABLE IF NOT EXISTS auth_invites (
  id TEXT PRIMARY KEY,
  token_hash TEXT NOT NULL UNIQUE,
  email TEXT NOT NULL,
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'used', 'revoked')),
  expires_at INTEGER NOT NULL,
  created_at INTEGER NOT NULL,
  used_at INTEGER,
  used_by_account_id TEXT,
  FOREIGN KEY (used_by_account_id) REFERENCES accounts(id) ON DELETE SET NULL
) STRICT;

CREATE INDEX IF NOT EXISTS idx_auth_invites_email_status
  ON auth_invites(email, status);
CREATE INDEX IF NOT EXISTS idx_auth_invites_expiry
  ON auth_invites(expires_at);

CREATE TABLE IF NOT EXISTS security_events (
  id TEXT PRIMARY KEY,
  account_id TEXT,
  device_id TEXT,
  ip_hash TEXT,
  action TEXT NOT NULL,
  outcome TEXT NOT NULL,
  error_code TEXT,
  request_id TEXT,
  created_at INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_security_events_account_time
  ON security_events(account_id, created_at);
CREATE INDEX IF NOT EXISTS idx_security_events_created
  ON security_events(created_at);

CREATE TABLE IF NOT EXISTS auth_nonces (
  device_id TEXT NOT NULL,
  nonce TEXT NOT NULL,
  expires_at INTEGER NOT NULL,
  created_at INTEGER NOT NULL,
  PRIMARY KEY (device_id, nonce),
  FOREIGN KEY (device_id) REFERENCES auth_devices(id) ON DELETE CASCADE
) STRICT;

CREATE INDEX IF NOT EXISTS idx_auth_nonces_expiry
  ON auth_nonces(expires_at);
