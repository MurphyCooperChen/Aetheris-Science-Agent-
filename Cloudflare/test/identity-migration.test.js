import test from "node:test";
import assert from "node:assert/strict";
import { migrateLegacyUsers } from "../src/identity-migration.js";
import { MemoryIdentityRepository } from "../src/identity-repository.js";

class MigrationKV {
  constructor(users) {
    this.users = users;
    this.data = new Map();
    for (const user of users) {
      this.data.set(`email:${user.email}`, user.id);
      this.data.set(`user:${user.id}`, JSON.stringify(user));
    }
    this.puts = 0;
  }
  async list({ prefix }) {
    const keys = [...this.data.keys()].filter((key) => key.startsWith(prefix)).sort();
    return { keys: keys.map((name) => ({ name })), list_complete: true, cursor: "" };
  }
  async get(key, type) {
    const value = this.data.get(key) ?? null;
    return value !== null && type === "json" ? JSON.parse(value) : value;
  }
  async put(key, value) {
    this.data.set(key, String(value));
    this.puts += 1;
  }
}

const verifier = { algorithm: "pbkdf2-sha256", iterations: 1000, salt: "c2FsdA==", hash: "aGFzaA==" };

function legacyUser(id, email, overrides = {}) {
  return {
    id, email, displayName: "Legacy", password: verifier,
    credits: 42, createdAt: "2026-12-01T00:00:00.000Z", ...overrides,
  };
}

test("migration defaults to dry-run and never writes accounts or passwords", async () => {
  const kv = new MigrationKV([legacyUser("u1", "person@example.com")]);
  const repository = new MemoryIdentityRepository();
  const report = await migrateLegacyUsers({ kv, repository });
  assert.equal(report.mode, "dry-run");
  assert.equal(report.created, 1);
  assert.equal(await repository.findAccountById("u1"), null);
  assert.equal(kv.puts, 0);
});

test("apply is idempotent and preserves ID/credits; verifier erasure requires D1 proof", async () => {
  const user = legacyUser("u1", "person@example.com");
  const kv = new MigrationKV([user]);
  const repository = new MemoryIdentityRepository();
  const first = await migrateLegacyUsers({ kv, repository, apply: true });
  assert.equal(first.created, 1);
  assert.equal((await repository.findAccountById("u1")).password_verifier, JSON.stringify(verifier));
  assert.equal((await kv.get("user:u1", "json")).credits, 42);

  const unverified = await migrateLegacyUsers({ kv, repository, apply: true, clearLegacyPassword: true });
  assert.equal(unverified.existing, 1);
  assert.equal(unverified.clearedPasswords, 0);
  assert.deepEqual((await kv.get("user:u1", "json")).password, verifier);

  await repository.markLegacyPasswordVerified("u1", 1234);
  const verified = await migrateLegacyUsers({ kv, repository, apply: true, clearLegacyPassword: true });
  assert.equal(verified.existing, 1);
  assert.equal(verified.clearedPasswords, 1);
  assert.equal((await kv.get("user:u1", "json")).password, null);
  assert.equal((await kv.get("user:u1", "json")).credits, 42);
  assert.equal((await repository.findAccountById("u1")).id, "u1");

  const replay = await migrateLegacyUsers({ kv, repository, apply: true, clearLegacyPassword: true });
  assert.equal(replay.clearedPasswords, 0);
  assert.equal(kv.puts, 1); // only the verified erasure writes KV
});

test("ID/email conflicts and deleted accounts are not overwritten", async () => {
  const kv = new MigrationKV([
    legacyUser("u1", "conflict@example.com"),
    legacyUser("u2", "deleted@example.com", { status: "deleted" }),
  ]);
  const repository = new MemoryIdentityRepository();
  await repository.createAccount({
    id: "different-id", email: "conflict@example.com", display_name: "",
    password_verifier: "{}", created_at: Date.now(), updated_at: Date.now(),
  });
  const report = await migrateLegacyUsers({ kv, repository, apply: true });
  assert.equal(report.conflicts, 1);
  assert.equal(report.skippedDeleted, 1);
  assert.equal((await repository.findAccountById("u1")), null);
});
