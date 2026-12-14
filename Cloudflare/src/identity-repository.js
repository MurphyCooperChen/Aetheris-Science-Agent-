import { HttpError } from "./http.js";

function identityError(code, message, status = 401) {
  return new HttpError(status, code, message);
}

export function normalizeIdentityRow(table, row) {
  if (!row) return null;
  const normalized = { ...row };
  for (const key of [
    "created_at", "updated_at", "deleted_at", "last_used_at", "revoked_at",
    "absolute_expires_at", "expires_at", "used_at", "reserved_at",
    "legacy_password_verified_at",
  ]) {
    if (normalized[key] !== null && normalized[key] !== undefined) {
      normalized[key] = Number(normalized[key]);
    }
  }
  for (const key of ["password_upgrade_required"]) {
    if (normalized[key] !== undefined) normalized[key] = Boolean(normalized[key]);
  }
  return normalized;
}

export class IdentityRepository {
  async transaction(_work) {
    throw new Error("transaction not implemented");
  }

  async findAccountByEmail(_email) { throw new Error("not implemented"); }
  async findAccountById(_id) { throw new Error("not implemented"); }
  async createAccount(_account) { throw new Error("not implemented"); }
  async createAccountWithInvite(_account, _inviteHash) { throw new Error("not implemented"); }
  async deleteAccountCompensation(_id) { throw new Error("not implemented"); }
  async updateAccountPassword(_id, _verifier, _upgradeRequired, _now) {
    throw new Error("not implemented");
  }
  async markLegacyPasswordVerified(_id, _now) { throw new Error("not implemented"); }
  async claimLegacySessionExchange(_tokenHash, _accountId, _deviceId, _expiresAt, _now) {
    throw new Error("not implemented");
  }
  async releaseLegacySessionExchange(_tokenHash, _deviceId) { throw new Error("not implemented"); }
  async findLegacySessionExchange(_tokenHash) { throw new Error("not implemented"); }
  async markAccountDeleted(_id, _now) { throw new Error("not implemented"); }
  async purgeAccountAuth(_accountId, _now) { throw new Error("not implemented"); }
  async anonymizeSecurityEvents(_accountId, _now) { throw new Error("not implemented"); }

  async consumeInvite(_tokenHash, _email, _now, _accountId) { throw new Error("not implemented"); }
  async releaseInvite(_tokenHash, _accountId) { throw new Error("not implemented"); }
  async createInvite(_invite) { throw new Error("not implemented"); }
  async findInviteByHash(_hash) { throw new Error("not implemented"); }

  async createDevice(_device) { throw new Error("not implemented"); }
  async findDevice(_id) { throw new Error("not implemented"); }
  async findDeviceByPublicKey(_key) { throw new Error("not implemented"); }
  async listDevices(_accountId) { throw new Error("not implemented"); }
  async touchDevice(_id, _now) { throw new Error("not implemented"); }
  async revokeDevice(_accountId, _id, _now, _reason) { throw new Error("not implemented"); }
  async revokeAllDevices(_accountId, _now, _reason, { exceptDeviceId = null } = {}) {
    throw new Error("not implemented");
  }

  async createSession(_session) { throw new Error("not implemented"); }
  async findSession(_id) { throw new Error("not implemented"); }
  async touchSession(_id, _now) { throw new Error("not implemented"); }
  async revokeSession(_id, _now, _reason) { throw new Error("not implemented"); }
  async revokeAllSessions(_accountId, _now, _reason, { exceptDeviceId = null } = {}) {
    throw new Error("not implemented");
  }

  async createAccessToken(_token) { throw new Error("not implemented"); }
  async findAccessToken(_hash) { throw new Error("not implemented"); }
  async deleteAccessTokensForSession(_sessionId) { throw new Error("not implemented"); }
  async deleteAccessTokensForAccount(_accountId) { throw new Error("not implemented"); }

  async createRefreshToken(_token) { throw new Error("not implemented"); }
  async findRefreshToken(_hash) { throw new Error("not implemented"); }
  async rotateRefreshToken(_hash, _replacementHash, _now, _next = null) { throw new Error("not implemented"); }
  async revokeRefreshToken(_hash, _now, _reason) { throw new Error("not implemented"); }
  async revokeFamilyRefreshTokens(_sessionId, _now, _reason) { throw new Error("not implemented"); }
  async deleteRefreshTokensForAccount(_accountId) { throw new Error("not implemented"); }

  async consumeNonce(_deviceId, _nonce, _expiresAt, _now) { throw new Error("not implemented"); }
  async pruneIdentity(_now) { throw new Error("not implemented"); }
  async addSecurityEvent(_event) { throw new Error("not implemented"); }

  async recordUpdateRelease(_release) { throw new Error("not implemented"); }
  async recordUpdateCheck(_check) { throw new Error("not implemented"); }
}

function checkChanges(result, code = "state_conflict") {
  const changes = Number(result?.meta?.changes ?? result?.changes ?? 0);
  if (changes !== 1) throw identityError(code, "登录状态已变化，请重新登录。", 401);
}

export class D1IdentityRepository extends IdentityRepository {
  constructor(db) {
    super();
    if (!db || typeof db.prepare !== "function") {
      throw new HttpError(503, "identity_store_not_configured", "身份数据库尚未配置。");
    }
    this.db = db;
  }

  first(query, ...values) {
    return this.db.prepare(query).bind(...values).first();
  }

  async run(query, ...values) {
    return this.db.prepare(query).bind(...values).run();
  }

  async transaction(work) {
    // D1 Sessions API provides batching, not an arbitrary interactive
    // transaction callback. Each identity operation below is a single SQL
    // statement or an atomic D1 batch; callers needing read-modify-write use
    // the conditional mutations exposed here.
    return work(this);
  }

  async findAccountByEmail(email) {
    return normalizeIdentityRow("accounts", await this.first(
      "SELECT * FROM accounts WHERE email = ?", email,
    ));
  }

  async findAccountById(id) {
    return normalizeIdentityRow("accounts", await this.first(
      "SELECT * FROM accounts WHERE id = ?", id,
    ));
  }

  async createAccount(account) {
    try {
      await this.run(
        `INSERT INTO accounts
          (id,email,display_name,password_verifier,status,password_upgrade_required,created_at,updated_at)
         VALUES (?,?,?,?,'active',?,?,?)`,
        account.id, account.email, account.display_name, account.password_verifier,
        account.password_upgrade_required ? 1 : 0, account.created_at, account.updated_at,
      );
    } catch (error) {
      if (String(error?.message || error).includes("UNIQUE")) {
        throw identityError("email_exists", "该邮箱已注册。", 409);
      }
      throw error;
    }
    return this.findAccountById(account.id);
  }

  async createAccountWithInvite(account, inviteHash) {
    // The active-invite predicate makes account creation conditional. The
    // email UNIQUE index is the final arbiter for a pre-existing account.
    const result = await this.db.batch([
      this.db.prepare(
        `INSERT INTO accounts
          (id,email,display_name,password_verifier,status,password_upgrade_required,created_at,updated_at)
         SELECT ?,?,?,?,'active',?,?,?
         WHERE EXISTS (
           SELECT 1 FROM auth_invites
           WHERE token_hash = ? AND email = ? AND status = 'active' AND expires_at > ?
         )`,
      ).bind(
        account.id, account.email, account.display_name, account.password_verifier,
        account.password_upgrade_required ? 1 : 0, account.created_at, account.updated_at,
        inviteHash, account.email, account.created_at,
      ),
      this.db.prepare(
        `UPDATE auth_invites SET status = 'used', used_at = ?, used_by_account_id = ?
         WHERE token_hash = ? AND email = ? AND status = 'active' AND expires_at > ?
           AND EXISTS (SELECT 1 FROM accounts WHERE id = ? AND email = ?)`,
      ).bind(
        account.created_at, account.id, inviteHash, account.email, account.created_at,
        account.id, account.email,
      ),
    ]);
    const inserted = Number(result?.[0]?.meta?.changes ?? 0);
    const consumed = Number(result?.[1]?.meta?.changes ?? 0);
    if (inserted !== 1 || consumed !== 1) {
      throw identityError("invite_required", "邀请无效、已过期或已使用。", 403);
    }
    return this.findAccountById(account.id);
  }

  async deleteAccountCompensation(id) {
    await this.run("DELETE FROM accounts WHERE id = ? AND status = 'active'", id);
  }

  async purgeAccountAuth(accountId, now) {
    await this.run(
      "DELETE FROM auth_nonces WHERE device_id IN (SELECT id FROM auth_devices WHERE account_id = ?)",
      accountId,
    );
    await this.run("DELETE FROM auth_access_tokens WHERE account_id = ?", accountId);
    await this.run("DELETE FROM refresh_tokens WHERE account_id = ?", accountId);
    await this.run("DELETE FROM auth_sessions WHERE account_id = ?", accountId);
    await this.run("DELETE FROM legacy_session_exchanges WHERE account_id = ?", accountId);
    await this.run("DELETE FROM auth_devices WHERE account_id = ?", accountId);
    await this.run("UPDATE auth_invites SET used_by_account_id = NULL WHERE used_by_account_id = ?", accountId);
  }

  async anonymizeSecurityEvents(accountId, now) {
    await this.run(
      `UPDATE security_events SET account_id = NULL, device_id = NULL, ip_hash = NULL
       WHERE account_id = ? AND created_at <= ?`,
      accountId, now,
    );
  }

  async updateAccountPassword(id, verifier, upgradeRequired, now) {
    await this.run(
      `UPDATE accounts SET password_verifier = ?, password_upgrade_required = ?, updated_at = ?
       WHERE id = ? AND status = 'active'`,
      verifier, upgradeRequired ? 1 : 0, now, id,
    );
  }

  async markLegacyPasswordVerified(id, now) {
    await this.run(
      `UPDATE accounts SET legacy_password_verified_at = COALESCE(legacy_password_verified_at, ?)
       WHERE id = ? AND status = 'active'`,
      now, id,
    );
  }

  async claimLegacySessionExchange(tokenHash, accountId, deviceId, expiresAt, now) {
    try {
      await this.run(
        `INSERT INTO legacy_session_exchanges
          (token_hash,account_id,device_id,expires_at,created_at)
         VALUES (?,?,?,?,?)`,
        tokenHash, accountId, deviceId, expiresAt, now,
      );
      return true;
    } catch (error) {
      if (String(error?.message || error).includes("UNIQUE")) return false;
      throw error;
    }
  }

  async releaseLegacySessionExchange(tokenHash, deviceId) {
    await this.run(
      "DELETE FROM legacy_session_exchanges WHERE token_hash = ? AND device_id = ?",
      tokenHash, deviceId,
    );
  }

  async findLegacySessionExchange(tokenHash) {
    return normalizeIdentityRow("legacy_session_exchanges", await this.first(
      "SELECT * FROM legacy_session_exchanges WHERE token_hash = ?", tokenHash,
    ));
  }

  async markAccountDeleted(id, now) {
    await this.run(
      `UPDATE accounts
       SET status = 'deleted', email = ?, display_name = '', password_verifier = '',
           password_upgrade_required = 0, deleted_at = ?, updated_at = ?
       WHERE id = ? AND status != 'deleted'`,
      `deleted+${id}@invalid.aetheris.local`, now, now, id,
    );
  }

  async releaseInvite(hash, accountId) {
    await this.run(
      `UPDATE auth_invites SET status = 'active', used_at = NULL, used_by_account_id = NULL
       WHERE token_hash = ? AND used_by_account_id = ? AND status = 'used'`,
      hash, accountId,
    );
  }

  async createInvite(invite) {
    await this.run(
      `INSERT INTO auth_invites (id,token_hash,email,status,expires_at,created_at)
       VALUES (?,?,?,'active',?,?)`,
      invite.id, invite.token_hash, invite.email, invite.expires_at, invite.created_at,
    );
  }

  async findInviteByHash(hash) {
    return normalizeIdentityRow("auth_invites", await this.first(
      "SELECT * FROM auth_invites WHERE token_hash = ?", hash,
    ));
  }

  async consumeInvite(hash, email, now, accountId) {
    const result = await this.run(
      `UPDATE auth_invites SET status = 'used', used_at = ?, used_by_account_id = ?
       WHERE token_hash = ? AND email = ? AND status = 'active' AND expires_at > ?`,
      now, accountId, hash, email, now,
    );
    checkChanges(result, "invite_required");
  }

  async createDevice(device) {
    await this.run(
      `INSERT INTO auth_devices
        (id,account_id,public_key,name,platform,status,created_at,last_used_at)
       VALUES (?,?,?,?,?,'active',?,?)`,
      device.id, device.account_id, device.public_key, device.name,
      device.platform, device.created_at, device.last_used_at || null,
    );
    return this.findDevice(device.id);
  }

  async findDevice(id) {
    return normalizeIdentityRow("auth_devices", await this.first(
      "SELECT * FROM auth_devices WHERE id = ?", id,
    ));
  }

  async findDeviceByPublicKey(publicKey) {
    return normalizeIdentityRow("auth_devices", await this.first(
      "SELECT * FROM auth_devices WHERE public_key = ?", publicKey,
    ));
  }

  async listDevices(accountId) {
    const result = await this.db.prepare(
      "SELECT * FROM auth_devices WHERE account_id = ? ORDER BY created_at ASC",
    ).bind(accountId).all();
    return (result.results || []).map((row) => normalizeIdentityRow("auth_devices", row));
  }

  async touchDevice(id, now) {
    await this.run(
      "UPDATE auth_devices SET last_used_at = ? WHERE id = ? AND status = 'active'",
      now, id,
    );
  }

  async revokeDevice(accountId, id, now, reason) {
    const result = await this.run(
      `UPDATE auth_devices SET status = 'revoked', revoked_at = ?, revoke_reason = ?
       WHERE id = ? AND account_id = ? AND status = 'active'`,
      now, reason, id, accountId,
    );
    if (Number(result?.meta?.changes ?? 0) === 0) {
      const existing = await this.findDevice(id);
      if (!existing || existing.account_id !== accountId) {
        throw identityError("device_not_found", "设备不存在。", 404);
      }
    }
    await this.run(
      `UPDATE auth_sessions SET status = 'revoked', revoked_at = ?, revoke_reason = ?
       WHERE device_id = ? AND account_id = ? AND status = 'active'`,
      now, reason, id, accountId,
    );
    await this.run(
      `UPDATE refresh_tokens SET status = 'revoked', revoked_at = ?, revoke_reason = ?
       WHERE device_id = ? AND account_id = ? AND status != 'revoked'`,
      now, reason, id, accountId,
    );
    // Keep access hashes until their 15-minute expiry so revoked devices get
    // an explicit state error; authentication still checks device/session.
  }

  async revokeAllDevices(accountId, now, reason, { exceptDeviceId = null } = {}) {
    if (exceptDeviceId) {
      await this.run(
        `UPDATE auth_devices SET status = 'revoked', revoked_at = ?, revoke_reason = ?
         WHERE account_id = ? AND id != ? AND status = 'active'`,
        now, reason, accountId, exceptDeviceId,
      );
      await this.run(
        `UPDATE auth_sessions SET status = 'revoked', revoked_at = ?, revoke_reason = ?
         WHERE account_id = ? AND device_id != ? AND status = 'active'`,
        now, reason, accountId, exceptDeviceId,
      );
      await this.run(
        `UPDATE refresh_tokens SET status = 'revoked', revoked_at = ?, revoke_reason = ?
         WHERE account_id = ? AND device_id != ? AND status != 'revoked'`,
        now, reason, accountId, exceptDeviceId,
      );
      return;
    }
    await this.run(
      `UPDATE auth_devices SET status = 'revoked', revoked_at = ?, revoke_reason = ?
       WHERE account_id = ? AND status = 'active'`,
      now, reason, accountId,
    );
    await this.run(
      `UPDATE auth_sessions SET status = 'revoked', revoked_at = ?, revoke_reason = ?
       WHERE account_id = ? AND status = 'active'`,
      now, reason, accountId,
    );
    await this.run(
      `UPDATE refresh_tokens SET status = 'revoked', revoked_at = ?, revoke_reason = ?
       WHERE account_id = ? AND status != 'revoked'`,
      now, reason, accountId,
    );
  }

  async createSession(session) {
    await this.run(
      `INSERT INTO auth_sessions
        (id,account_id,device_id,status,absolute_expires_at,created_at,last_used_at)
       VALUES (?,?,?,'active',?,?,?)`,
      session.id, session.account_id, session.device_id, session.absolute_expires_at,
      session.created_at, session.last_used_at || null,
    );
    return this.findSession(session.id);
  }

  async findSession(id) {
    return normalizeIdentityRow("auth_sessions", await this.first(
      "SELECT * FROM auth_sessions WHERE id = ?", id,
    ));
  }

  async touchSession(id, now) {
    await this.run(
      "UPDATE auth_sessions SET last_used_at = ? WHERE id = ? AND status = 'active'",
      now, id,
    );
  }

  async revokeSession(id, now, reason) {
    await this.run(
      "UPDATE auth_sessions SET status = 'revoked', revoked_at = ?, revoke_reason = ? WHERE id = ?",
      now, reason, id,
    );
    await this.run(
      "UPDATE refresh_tokens SET status = 'revoked', revoked_at = ?, revoke_reason = ? WHERE session_id = ? AND status != 'revoked'",
      now, reason, id,
    );
  }

  async revokeAllSessions(accountId, now, reason, options = {}) {
    return this.revokeAllDevices(accountId, now, reason, options);
  }

  async createAccessToken(token) {
    await this.run(
      `INSERT INTO auth_access_tokens
        (token_hash,session_id,account_id,device_id,expires_at,created_at)
       VALUES (?,?,?,?,?,?)`,
      token.token_hash, token.session_id, token.account_id, token.device_id,
      token.expires_at, token.created_at,
    );
  }

  async findAccessToken(hash) {
    return normalizeIdentityRow("auth_access_tokens", await this.first(
      "SELECT * FROM auth_access_tokens WHERE token_hash = ?", hash,
    ));
  }

  async deleteAccessTokensForSession(sessionId) {
    await this.run("DELETE FROM auth_access_tokens WHERE session_id = ?", sessionId);
  }

  async deleteAccessTokensForAccount(accountId) {
    await this.run("DELETE FROM auth_access_tokens WHERE account_id = ?", accountId);
  }

  async createRefreshToken(token) {
    await this.run(
      `INSERT INTO refresh_tokens
        (token_hash,session_id,account_id,device_id,status,expires_at,created_at)
       VALUES (?,?,?,?,'active',?,?)`,
      token.token_hash, token.session_id, token.account_id, token.device_id,
      token.expires_at, token.created_at,
    );
  }

  async findRefreshToken(hash) {
    return normalizeIdentityRow("refresh_tokens", await this.first(
      "SELECT * FROM refresh_tokens WHERE token_hash = ?", hash,
    ));
  }

  async rotateRefreshToken(hash, replacementHash, now, next = null) {
    const statements = [
      this.db.prepare(
        `UPDATE refresh_tokens SET status = 'rotated', used_at = ?, replaced_by_hash = ?
         WHERE token_hash = ? AND status = 'active' AND expires_at > ?`,
      ).bind(now, replacementHash, hash, now),
    ];
    if (next) {
      const winner = `EXISTS (
        SELECT 1 FROM refresh_tokens
        WHERE token_hash = ? AND status = 'rotated' AND replaced_by_hash = ? AND used_at = ?
      )`;
      statements.push(
        this.db.prepare(
          `INSERT INTO refresh_tokens
            (token_hash,session_id,account_id,device_id,status,expires_at,created_at)
           SELECT ?,?,?,?,'active',?,? WHERE ${winner}`,
        ).bind(
          replacementHash, next.session_id, next.account_id, next.device_id,
          next.refresh_expires_at, now, hash, replacementHash, now,
        ),
        this.db.prepare(
          `UPDATE auth_access_tokens SET status = 'revoked', revoked_at = ?, revoke_reason = 'rotated'
           WHERE session_id = ? AND status = 'active' AND ${winner}`,
        ).bind(now, next.session_id, hash, replacementHash, now),
        this.db.prepare(
          `INSERT INTO auth_access_tokens
            (token_hash,session_id,account_id,device_id,expires_at,created_at)
           SELECT ?,?,?,?,?,? WHERE ${winner}`,
        ).bind(
          next.access_hash, next.session_id, next.account_id, next.device_id,
          next.access_expires_at, now, hash, replacementHash, now,
        ),
        this.db.prepare(
          `UPDATE auth_sessions SET last_used_at = ?
           WHERE id = ? AND status = 'active' AND absolute_expires_at > ? AND ${winner}`,
        ).bind(now, next.session_id, now, hash, replacementHash, now),
        this.db.prepare(
          `UPDATE auth_devices SET last_used_at = ?
           WHERE id = ? AND status = 'active' AND ${winner}`,
        ).bind(now, next.device_id, hash, replacementHash, now),
      );
    }
    const results = await this.db.batch(statements);
    const rotated = Number(results?.[0]?.meta?.changes ?? 0) === 1;
    const newRefreshWritten = !next || Number(results?.[1]?.meta?.changes ?? 0) === 1;
    const newAccessWritten = !next || Number(results?.[3]?.meta?.changes ?? 0) === 1;
    if (!rotated || !newRefreshWritten || !newAccessWritten) {
      throw identityError("refresh_reuse_detected", "刷新令牌已使用或吊销。", 401);
    }
    return true;
  }

  async revokeRefreshToken(hash, now, reason) {
    await this.run(
      `UPDATE refresh_tokens SET status = 'revoked', revoked_at = ?, revoke_reason = ?
       WHERE token_hash = ? AND status = 'active'`,
      now, reason, hash,
    );
  }

  async revokeFamilyRefreshTokens(sessionId, now, reason) {
    await this.run(
      `UPDATE refresh_tokens SET status = 'revoked', revoked_at = ?, revoke_reason = ?
       WHERE session_id = ? AND status != 'revoked'`,
      now, reason, sessionId,
    );
    await this.run(
      "UPDATE auth_sessions SET status = 'revoked', revoked_at = ?, revoke_reason = ? WHERE id = ? AND status = 'active'",
      now, reason, sessionId,
    );
    await this.run(
      `UPDATE auth_devices SET status = 'revoked', revoked_at = ?, revoke_reason = ?
       WHERE id = (SELECT device_id FROM auth_sessions WHERE id = ?) AND status = 'active'`,
      now, reason, sessionId,
    );
    // Keep access rows until expiry for explicit revoked-state responses.
  }

  async deleteRefreshTokensForAccount(accountId) {
    await this.run("DELETE FROM refresh_tokens WHERE account_id = ?", accountId);
  }

  async consumeNonce(deviceId, nonce, expiresAt, now) {
    try {
      await this.run(
        "INSERT INTO auth_nonces (device_id,nonce,expires_at,created_at) VALUES (?,?,?,?)",
        deviceId, nonce, expiresAt, now,
      );
      return true;
    } catch (error) {
      if (String(error?.message || error).includes("UNIQUE")) return false;
      throw error;
    }
  }

  async addSecurityEvent(event) {
    await this.run(
      `INSERT INTO security_events
        (id,account_id,device_id,ip_hash,action,outcome,error_code,request_id,created_at)
       VALUES (?,?,?,?,?,?,?,?,?)`,
      event.id, event.account_id || null, event.device_id || null,
      event.ip_hash || null, event.action, event.outcome, event.error_code || null,
      event.request_id || null, event.created_at,
    );
  }

  async pruneIdentity(now) {
    await this.db.batch([
      this.db.prepare("DELETE FROM auth_nonces WHERE expires_at <= ?").bind(now),
      this.db.prepare("DELETE FROM auth_access_tokens WHERE expires_at <= ?").bind(now),
      this.db.prepare("DELETE FROM legacy_session_exchanges WHERE expires_at <= ?").bind(now),
      this.db.prepare("DELETE FROM security_events WHERE created_at <= ?").bind(
        now - 90 * 24 * 60 * 60 * 1000,
      ),
      this.db.prepare("DELETE FROM update_checks WHERE created_at <= ?").bind(
        now - 90 * 24 * 60 * 60 * 1000,
      ),
    ]);
  }

  async recordUpdateRelease(release) {
    await this.run(
      `INSERT INTO update_releases
        (channel,version,build,file,sha256,size,key_id,published_at,manifest_key,updated_at)
       VALUES (?,?,?,?,?,?,?,?,?,?)
       ON CONFLICT(channel) DO UPDATE SET
         version=excluded.version, build=excluded.build, file=excluded.file,
         sha256=excluded.sha256, size=excluded.size, key_id=excluded.key_id,
         published_at=excluded.published_at, manifest_key=excluded.manifest_key,
         updated_at=excluded.updated_at`,
      release.channel, release.version, release.build, release.file,
      release.sha256, release.size, release.key_id || null,
      release.published_at || null, release.manifest_key, release.updated_at,
    );
  }

  async recordUpdateCheck(check) {
    await this.run(
      `INSERT INTO update_checks
        (id,account_id,device_id,channel,current_version,current_build,
         latest_version,latest_build,update_available,created_at)
       VALUES (?,?,?,?,?,?,?,?,?,?)`,
      check.id, check.account_id || null, check.device_id || null, check.channel,
      check.current_version, check.current_build || null,
      check.latest_version || null, check.latest_build || null,
      check.update_available ? 1 : 0, check.created_at,
    );
  }
}

function clone(value) {
  return value === undefined ? undefined : structuredClone(value);
}

/** Deterministic in-memory repository for node:test. It serializes mutations
 * through a promise queue, but is NOT a model of D1 isolation or contention. */
export class MemoryIdentityRepository extends IdentityRepository {
  constructor(initial = {}) {
    super();
    this.tables = Object.fromEntries([
      "accounts", "auth_devices", "auth_sessions", "auth_access_tokens",
      "refresh_tokens", "auth_invites", "security_events", "auth_nonces",
      "legacy_session_exchanges", "update_releases", "update_checks",
    ].map((name) => [name, new Map()]));
    for (const [name, rows] of Object.entries(initial)) {
      for (const row of rows) this.tables[name].set(row.id || row.token_hash, clone(row));
    }
    this.queue = Promise.resolve();
    this.events = [];
  }

  serialize(work) {
    const run = this.queue.then(async () => work());
    this.queue = run.catch(() => {});
    return run;
  }

  async transaction(work) {
    return this.serialize(async () => {
      const snapshot = Object.fromEntries(Object.entries(this.tables).map(([name, table]) => [
        name, new Map([...table].map(([key, row]) => [key, clone(row)])),
      ]));
      try {
        return await work(this);
      } catch (error) {
        this.tables = snapshot;
        throw error;
      }
    });
  }

  rows(name) {
    return [...this.tables[name].values()].map(clone);
  }

  findBy(name, key, value) {
    const row = [...this.tables[name].values()].find((item) => item[key] === value);
    return Promise.resolve(row ? clone(row) : null);
  }

  async findAccountByEmail(email) { return this.findBy("accounts", "email", email); }
  async findAccountById(id) { return this.findBy("accounts", "id", id); }

  async createAccount(account) {
    return this.serialize(async () => {
      if (this.rows("accounts").some((row) => row.email === account.email)) {
        throw identityError("email_exists", "该邮箱已注册。", 409);
      }
      const row = { status: "active", ...clone(account) };
      this.tables.accounts.set(row.id, row);
      return clone(row);
    });
  }

  async createAccountWithInvite(account, inviteHash) {
    return this.serialize(async () => {
      const invite = [...this.tables.auth_invites.values()]
        .find((row) => row.token_hash === inviteHash);
      if (!invite || invite.email !== account.email || invite.status !== "active" ||
          invite.expires_at <= account.created_at) {
        throw identityError("invite_required", "邀请无效、已过期或已使用。", 403);
      }
      if (this.rows("accounts").some((row) => row.email === account.email)) {
        throw identityError("email_exists", "该邮箱已注册。", 409);
      }
      this.tables.accounts.set(account.id, { status: "active", ...clone(account) });
      invite.status = "used";
      invite.used_at = account.created_at;
      invite.used_by_account_id = account.id;
      return clone(account);
    });
  }

  async deleteAccountCompensation(id) {
    return this.serialize(async () => {
      if (this.tables.accounts.get(id)?.status === "active") this.tables.accounts.delete(id);
    });
  }

  async anonymizeSecurityEvents(accountId, now) {
    return this.serialize(async () => {
      for (const event of this.tables.security_events.values()) {
        if (event.account_id === accountId && event.created_at <= now) {
          event.account_id = null;
          event.device_id = null;
          event.ip_hash = null;
        }
      }
    });
  }

  async updateAccountPassword(id, verifier, upgradeRequired, now) {
    return this.serialize(async () => {
      const row = this.tables.accounts.get(id);
      if (!row || row.status !== "active") return;
      row.password_verifier = verifier;
      row.password_upgrade_required = upgradeRequired ? 1 : 0;
      row.updated_at = now;
    });
  }

  async markLegacyPasswordVerified(id, now) {
    return this.serialize(async () => {
      const row = this.tables.accounts.get(id);
      if (row?.status === "active" && !row.legacy_password_verified_at) {
        row.legacy_password_verified_at = now;
      }
    });
  }

  async claimLegacySessionExchange(tokenHash, accountId, deviceId, expiresAt, now) {
    return this.serialize(async () => {
      if (this.tables.legacy_session_exchanges.has(tokenHash)) return false;
      this.tables.legacy_session_exchanges.set(tokenHash, {
        token_hash: tokenHash, account_id: accountId, device_id: deviceId,
        expires_at: expiresAt, created_at: now,
      });
      return true;
    });
  }

  async releaseLegacySessionExchange(tokenHash, deviceId) {
    return this.serialize(async () => {
      const row = this.tables.legacy_session_exchanges.get(tokenHash);
      if (row?.device_id === deviceId) this.tables.legacy_session_exchanges.delete(tokenHash);
    });
  }

  async findLegacySessionExchange(tokenHash) {
    return this.findBy("legacy_session_exchanges", "token_hash", tokenHash);
  }

  async purgeAccountAuth(accountId, now) {
    return this.serialize(async () => {
      const devices = new Set(this.rows("auth_devices").filter((row) => row.account_id === accountId).map((row) => row.id));
      for (const [key, row] of this.tables.auth_nonces) {
        if (devices.has(row.device_id)) this.tables.auth_nonces.delete(key);
      }
      for (const name of [
        "auth_access_tokens", "refresh_tokens", "auth_sessions", "auth_devices",
        "legacy_session_exchanges",
      ]) {
        for (const [key, row] of this.tables[name]) {
          if (row.account_id === accountId || (name === "auth_nonces" && devices.has(row.device_id))) {
            this.tables[name].delete(key);
          }
        }
      }
      for (const invite of this.tables.auth_invites.values()) {
        if (invite.used_by_account_id === accountId) invite.used_by_account_id = null;
      }
    });
  }

  async markAccountDeleted(id, now) {
    return this.serialize(async () => {
      const row = this.tables.accounts.get(id);
      if (!row || row.status === "deleted") return;
      Object.assign(row, {
        status: "deleted", email: `deleted+${id}@invalid.aetheris.local`,
        display_name: "", password_verifier: "", password_upgrade_required: 0,
        deleted_at: now, updated_at: now,
      });
    });
  }

  async releaseInvite(hash, accountId) {
    return this.serialize(async () => {
      const invite = [...this.tables.auth_invites.values()].find((row) => row.token_hash === hash);
      if (invite?.status === "used" && invite.used_by_account_id === accountId) {
        invite.status = "active";
        invite.used_at = null;
        invite.used_by_account_id = null;
      }
    });
  }

  async createInvite(invite) {
    return this.serialize(async () => {
      if (this.rows("auth_invites").some((row) => row.token_hash === invite.token_hash)) {
        throw new Error("unique_violation");
      }
      this.tables.auth_invites.set(invite.id, clone(invite));
    });
  }

  async findInviteByHash(hash) { return this.findBy("auth_invites", "token_hash", hash); }

  async consumeInvite(hash, email, now, accountId) {
    return this.serialize(async () => {
      const invite = [...this.tables.auth_invites.values()].find((row) => row.token_hash === hash);
      if (!invite || invite.email !== email || invite.status !== "active" || invite.expires_at <= now) {
        throw identityError("invite_required", "邀请无效、已过期或已使用。", 403);
      }
      invite.status = "used";
      invite.used_at = now;
      invite.used_by_account_id = accountId;
    });
  }

  async createDevice(device) {
    return this.serialize(async () => {
      if (this.rows("auth_devices").some((row) => row.public_key === device.public_key)) {
        throw new Error("unique_violation");
      }
      const row = clone(device);
      this.tables.auth_devices.set(row.id, row);
      return clone(row);
    });
  }

  async findDevice(id) { return this.findBy("auth_devices", "id", id); }
  async findDeviceByPublicKey(key) { return this.findBy("auth_devices", "public_key", key); }
  async listDevices(accountId) {
    return this.rows("auth_devices").filter((row) => row.account_id === accountId)
      .sort((a, b) => a.created_at - b.created_at);
  }

  async touchDevice(id, now) {
    return this.serialize(async () => {
      const row = this.tables.auth_devices.get(id);
      if (row?.status === "active") row.last_used_at = now;
    });
  }

  async revokeDevice(accountId, id, now, reason) {
    return this.serialize(async () => {
      const device = this.tables.auth_devices.get(id);
      if (!device || device.account_id !== accountId) {
        throw identityError("device_not_found", "设备不存在。", 404);
      }
      device.status = "revoked";
      device.revoked_at = now;
      device.revoke_reason = reason;
      for (const session of this.tables.auth_sessions.values()) {
        if (session.device_id === id && session.account_id === accountId && session.status === "active") {
          session.status = "revoked";
          session.revoked_at = now;
          session.revoke_reason = reason;
        }
      }
      for (const token of this.tables.refresh_tokens.values()) {
        if (token.device_id === id && token.account_id === accountId && token.status !== "revoked") {
          token.status = "revoked";
          token.revoked_at = now;
          token.revoke_reason = reason;
        }
      }
    });
  }

  async revokeAllDevices(accountId, now, reason, { exceptDeviceId = null } = {}) {
    return this.serialize(async () => {
      for (const device of this.tables.auth_devices.values()) {
        if (device.account_id === accountId && device.id !== exceptDeviceId) {
          device.status = "revoked";
          device.revoked_at = now;
          device.revoke_reason = reason;
        }
      }
      for (const session of this.tables.auth_sessions.values()) {
        if (session.account_id === accountId && session.device_id !== exceptDeviceId) {
          session.status = "revoked";
          session.revoked_at = now;
          session.revoke_reason = reason;
        }
      }
      for (const token of this.tables.refresh_tokens.values()) {
        if (token.account_id === accountId && token.device_id !== exceptDeviceId && token.status !== "revoked") {
          token.status = "revoked";
          token.revoked_at = now;
          token.revoke_reason = reason;
        }
      }
    });
  }

  async createSession(session) {
    return this.serialize(async () => {
      const row = clone(session);
      this.tables.auth_sessions.set(row.id, row);
      return clone(row);
    });
  }

  async findSession(id) { return this.findBy("auth_sessions", "id", id); }
  async touchSession(id, now) {
    return this.serialize(async () => {
      const row = this.tables.auth_sessions.get(id);
      if (row?.status === "active") row.last_used_at = now;
    });
  }

  async revokeSession(id, now, reason) {
    return this.serialize(async () => {
      const session = this.tables.auth_sessions.get(id);
      if (session) {
        session.status = "revoked";
        session.revoked_at = now;
        session.revoke_reason = reason;
      }
      for (const token of this.tables.refresh_tokens.values()) {
        if (token.session_id === id && token.status !== "revoked") {
          token.status = "revoked";
          token.revoked_at = now;
          token.revoke_reason = reason;
        }
      }
    });
  }

  async createAccessToken(token) {
    return this.serialize(async () => {
      this.tables.auth_access_tokens.set(token.token_hash, {
        status: "active", ...clone(token),
      });
    });
  }

  async findAccessToken(hash) { return this.findBy("auth_access_tokens", "token_hash", hash); }

  async deleteAccessTokensForSession(sessionId) {
    return this.serialize(async () => {
      for (const [hash, token] of this.tables.auth_access_tokens) {
        if (token.session_id === sessionId) this.tables.auth_access_tokens.delete(hash);
      }
    });
  }

  async deleteAccessTokensForAccount(accountId) {
    return this.serialize(async () => {
      for (const [hash, token] of this.tables.auth_access_tokens) {
        if (token.account_id === accountId) this.tables.auth_access_tokens.delete(hash);
      }
    });
  }

  async createRefreshToken(token) {
    return this.serialize(async () => {
      this.tables.refresh_tokens.set(token.token_hash, clone(token));
    });
  }

  async findRefreshToken(hash) { return this.findBy("refresh_tokens", "token_hash", hash); }

  async rotateRefreshToken(hash, replacementHash, now, next = null) {
    return this.transaction(async () => {
      const token = this.tables.refresh_tokens.get(hash);
      if (!token || token.status !== "active" || token.expires_at <= now) return false;
      token.status = "rotated";
      token.used_at = now;
      token.replaced_by_hash = replacementHash;
      if (next) {
        this.tables.refresh_tokens.set(replacementHash, {
          token_hash: replacementHash,
          session_id: next.session_id,
          account_id: next.account_id,
          device_id: next.device_id,
          status: "active",
          expires_at: next.refresh_expires_at,
          created_at: now,
          used_at: null,
          revoked_at: null,
          revoke_reason: null,
          replaced_by_hash: null,
        });
        for (const access of this.tables.auth_access_tokens.values()) {
          if (access.session_id === next.session_id && access.status === "active") {
            access.status = "revoked";
            access.revoked_at = now;
            access.revoke_reason = "rotated";
          }
        }
        this.tables.auth_access_tokens.set(next.access_hash, {
          token_hash: next.access_hash,
          session_id: next.session_id,
          account_id: next.account_id,
          device_id: next.device_id,
          status: "active",
          expires_at: next.access_expires_at,
          created_at: now,
        });
        const session = this.tables.auth_sessions.get(next.session_id);
        if (session?.status === "active" && session.absolute_expires_at > now) session.last_used_at = now;
        const device = this.tables.auth_devices.get(next.device_id);
        if (device?.status === "active") device.last_used_at = now;
      }
      return true;
    });
  }

  async revokeRefreshToken(hash, now, reason) {
    return this.serialize(async () => {
      const token = this.tables.refresh_tokens.get(hash);
      if (token?.status === "active") {
        token.status = "revoked";
        token.revoked_at = now;
        token.revoke_reason = reason;
      }
    });
  }

  async revokeFamilyRefreshTokens(sessionId, now, reason) {
    return this.serialize(async () => {
      for (const token of this.tables.refresh_tokens.values()) {
        if (token.session_id === sessionId && token.status !== "revoked") {
          token.status = "revoked";
          token.revoked_at = now;
          token.revoke_reason = reason;
        }
      }
      const session = this.tables.auth_sessions.get(sessionId);
      if (session) {
        session.status = "revoked";
        session.revoked_at = now;
        session.revoke_reason = reason;
        const device = this.tables.auth_devices.get(session.device_id);
        if (device?.status === "active") {
          device.status = "revoked";
          device.revoked_at = now;
          device.revoke_reason = reason;
        }
      }
    });
  }

  async deleteRefreshTokensForAccount(accountId) {
    return this.serialize(async () => {
      for (const [hash, token] of this.tables.refresh_tokens) {
        if (token.account_id === accountId) this.tables.refresh_tokens.delete(hash);
      }
    });
  }

  async consumeNonce(deviceId, nonce, expiresAt, now) {
    return this.serialize(async () => {
      const key = `${deviceId}\0${nonce}`;
      if (this.tables.auth_nonces.has(key)) return false;
      this.tables.auth_nonces.set(key, {
        id: key, device_id: deviceId, nonce, expires_at: expiresAt, created_at: now,
      });
      return true;
    });
  }

  async addSecurityEvent(event) {
    return this.serialize(async () => {
      const row = clone(event);
      this.tables.security_events.set(row.id, row);
      this.events.push(row);
    });
  }

  async pruneIdentity(now) {
    return this.serialize(async () => {
      for (const name of ["auth_nonces", "auth_access_tokens", "legacy_session_exchanges"]) {
        for (const [key, row] of this.tables[name]) {
          if (row.expires_at <= now) this.tables[name].delete(key);
        }
      }
      const cutoff = now - 90 * 24 * 60 * 60 * 1000;
      for (const [key, row] of this.tables.security_events) {
        if (row.created_at <= cutoff) this.tables.security_events.delete(key);
      }
      for (const [key, row] of this.tables.update_checks) {
        if (row.created_at <= cutoff) this.tables.update_checks.delete(key);
      }
    });
  }

  async recordUpdateRelease(release) {
    return this.serialize(async () => {
      this.tables.update_releases.set(release.channel, clone(release));
    });
  }

  async recordUpdateCheck(check) {
    return this.serialize(async () => {
      this.tables.update_checks.set(check.id, clone(check));
    });
  }
}

export function repositoryFor(env) {
  if (env.IDENTITY_REPOSITORY) return env.IDENTITY_REPOSITORY;
  if (env.AETHERIS_DB) return new D1IdentityRepository(env.AETHERIS_DB);
  throw new HttpError(503, "identity_store_not_configured", "身份数据库尚未配置。");
}
