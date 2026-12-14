import test from "node:test";
import assert from "node:assert/strict";
import { createSQLiteRepository } from "./sqlite-smoke.mjs";

const now = Date.parse("2026-12-14T00:00:00.000Z");

function account(id = "account-1", email = "person@example.com") {
  return {
    id, email, display_name: "", password_verifier: "{}",
    password_upgrade_required: false, created_at: now, updated_at: now,
  };
}

function device(id = "device-1", accountId = "account-1") {
  return {
    id, account_id: accountId, public_key: `key-${id}`, name: "", platform: "",
    created_at: now, last_used_at: now,
  };
}

test("D1 migration and conditional invite/account SQL execute on local SQLite", async () => {
  const { repository } = createSQLiteRepository();
  await repository.createInvite({
    id: "invite-1", token_hash: "invite-hash-1", email: "person@example.com",
    expires_at: now + 60_000, created_at: now,
  });
  const created = await repository.createAccountWithInvite(account(), "invite-hash-1");
  assert.equal(created.id, "account-1");
  await assert.rejects(
    repository.createAccountWithInvite(account("account-2"), "invite-hash-1"),
    (error) => error.code === "invite_required",
  );
  const invite = await repository.findInviteByHash("invite-hash-1");
  assert.equal(invite.status, "used");

  const duplicateEmail = createSQLiteRepository();
  await duplicateEmail.repository.createAccount(account());
  await assert.rejects(
    duplicateEmail.repository.createAccount(account("account-2")),
    (error) => error.code === "email_exists",
  );
});

test("D1 conditional rotation writes next tokens and rejects a second winner on SQLite", async () => {
  const { repository } = createSQLiteRepository();
  await repository.createAccount(account());
  await repository.createDevice(device());
  await repository.createSession({
    id: "session-1", account_id: "account-1", device_id: "device-1",
    absolute_expires_at: now + 90 * 86400_000, created_at: now,
  });
  await repository.createRefreshToken({
    token_hash: "rt-old", session_id: "session-1", account_id: "account-1",
    device_id: "device-1", expires_at: now + 30 * 86400_000, created_at: now,
  });
  await repository.createAccessToken({
    token_hash: "at-old", session_id: "session-1", account_id: "account-1",
    device_id: "device-1", expires_at: now + 900_000, created_at: now,
  });
  const next = {
    session_id: "session-1", account_id: "account-1", device_id: "device-1",
    refresh_expires_at: now + 30 * 86400_000,
    access_hash: "at-new", access_expires_at: now + 900_000,
  };
  assert.equal(await repository.rotateRefreshToken("rt-old", "rt-new", now + 1, next), true);
  await assert.rejects(
    repository.rotateRefreshToken("rt-old", "rt-loser", now + 2, {
      ...next, access_hash: "at-loser",
    }),
    (error) => error.code === "refresh_reuse_detected",
  );
  assert.equal((await repository.findRefreshToken("rt-old")).status, "rotated");
  assert.equal((await repository.findRefreshToken("rt-new")).status, "active");
  assert.equal(await repository.findRefreshToken("rt-loser"), null);
  assert.equal((await repository.findAccessToken("at-old")).status, "revoked");
  assert.equal((await repository.findAccessToken("at-new")).status, "active");
  assert.equal(await repository.findAccessToken("at-loser"), null);
});

test("legacy exchange claim primary key is atomic and release is scoped to device", async () => {
  const { repository } = createSQLiteRepository();
  const expiresAt = now + 86_400_000;
  assert.equal(await repository.claimLegacySessionExchange("legacy-hash", "account-1", "device-1", expiresAt, now), true);
  assert.equal(await repository.claimLegacySessionExchange("legacy-hash", "account-1", "device-2", expiresAt, now), false);
  assert.equal((await repository.findLegacySessionExchange("legacy-hash")).device_id, "device-1");
  await repository.releaseLegacySessionExchange("legacy-hash", "device-2");
  assert.notEqual(await repository.findLegacySessionExchange("legacy-hash"), null);
  await repository.releaseLegacySessionExchange("legacy-hash", "device-1");
  assert.equal(await repository.findLegacySessionExchange("legacy-hash"), null);
  assert.equal(await repository.claimLegacySessionExchange("legacy-hash", "account-1", "device-2", expiresAt, now), true);
});

test("nonce uniqueness and account deletion cleanup SQL execute locally", async () => {
  const { repository } = createSQLiteRepository();
  await repository.createAccount(account());
  await repository.createDevice(device());
  assert.equal(await repository.consumeNonce("device-1", "n".repeat(16), now + 1000, now), true);
  assert.equal(await repository.consumeNonce("device-1", "n".repeat(16), now + 1000, now), false);
  await repository.addSecurityEvent({
    id: "event-1", account_id: "account-1", device_id: "device-1",
    action: "auth.login", outcome: "success", created_at: now,
  });
  await repository.revokeAllDevices("account-1", now, "test");
  await repository.markAccountDeleted("account-1", now);
  await repository.purgeAccountAuth("account-1", now);
  await repository.anonymizeSecurityEvents("account-1", now);
  assert.equal((await repository.findAccountById("account-1")).status, "deleted");
  assert.equal((await repository.listDevices("account-1")).length, 0);
  const event = await repository.first("SELECT * FROM security_events WHERE id = ?", "event-1");
  assert.equal(event.account_id, null);
});

test("update channel release and check records execute and prune on SQLite", async () => {
  const { repository } = createSQLiteRepository();
  await repository.recordUpdateRelease({
    channel: "stable", version: "1.2.0", build: "12",
    file: "Aetheris-1.2.0.zip", sha256: "a".repeat(64), size: 1024,
    key_id: "release-v1", published_at: "2026-12-15T00:00:00Z",
    manifest_key: "updates/stable/manifest.json", updated_at: now,
  });
  await repository.recordUpdateRelease({
    channel: "stable", version: "1.3.0", build: "13",
    file: "Aetheris-1.3.0.zip", sha256: "b".repeat(64), size: 2048,
    key_id: "release-v1", published_at: null,
    manifest_key: "updates/stable/manifest.json", updated_at: now + 1,
  });
  const release = await repository.first("SELECT * FROM update_releases WHERE channel = ?", "stable");
  assert.equal(release.version, "1.3.0");
  assert.equal(release.build, "13");

  await repository.recordUpdateCheck({
    id: "check-1", account_id: "account-1", device_id: "device-1",
    channel: "stable", current_version: "1.2.0", current_build: "12",
    latest_version: "1.3.0", latest_build: "13", update_available: 1,
    created_at: now,
  });
  const check = await repository.first("SELECT * FROM update_checks WHERE id = ?", "check-1");
  assert.equal(check.update_available, 1);
  assert.equal(check.latest_build, "13");

  await repository.pruneIdentity(now + 91 * 86400_000);
  assert.equal(await repository.first("SELECT * FROM update_checks WHERE id = ?", "check-1"), null);
  assert.notEqual(
    await repository.first("SELECT * FROM update_releases WHERE channel = ?", "stable"),
    null,
  );
});
