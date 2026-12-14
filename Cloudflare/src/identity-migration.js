import { normalizeEmail } from "./security.js";

/**
 * Idempotent KV -> D1 account enrollment. This never generates a password and
 * never moves credits: the existing KV user remains the balance/ledger owner.
 * The caller supplies KV list/get and an IdentityRepository.
 *
 * `apply: false` is the default so production discovery cannot mutate data.
 * Successful migration may clear only the legacy password verifier when
 * `clearLegacyPassword=true` AND D1 records a prior legacy-password verification.
 * The operator assertion alone cannot erase an unverified KV verifier.
 */
export async function migrateLegacyUsers({
  kv,
  repository,
  now = Date.now(),
  apply = false,
  clearLegacyPassword = false,
  limit = 1000,
  cursor = null,
} = {}) {
  if (!kv || typeof kv.list !== "function" || typeof kv.get !== "function") {
    throw new Error("KV list/get is required");
  }
  if (!repository || typeof repository.findAccountByEmail !== "function") {
    throw new Error("Identity repository is required");
  }
  if (clearLegacyPassword && (!apply || typeof kv.put !== "function")) {
    throw new Error("Clearing legacy passwords requires apply and KV put");
  }

  const listed = await kv.list({ prefix: "email:", limit, ...(cursor ? { cursor } : {}) });
  const report = {
    mode: apply ? "apply" : "dry-run",
    scanned: 0,
    created: 0,
    existing: 0,
    skippedDeleted: 0,
    conflicts: 0,
    clearedPasswords: 0,
    nextCursor: listed.list_complete ? null : listed.cursor,
    results: [],
  };

  for (const key of listed.keys) {
    const email = key.name.slice("email:".length);
    report.scanned += 1;
    const userID = await kv.get(key.name);
    const user = userID ? await kv.get(`user:${userID}`, "json") : null;
    if (!user || !user.id) {
      report.results.push({ email, outcome: "missing_user" });
      continue;
    }
    if (user.status === "deleted") {
      report.skippedDeleted += 1;
      report.results.push({ id: user.id, outcome: "skipped_deleted" });
      continue;
    }

    let normalizedEmail;
    try {
      normalizedEmail = normalizeEmail(user.email || email);
    } catch {
      report.conflicts += 1;
      report.results.push({ id: user.id, outcome: "invalid_email" });
      continue;
    }

    const existingByEmail = await repository.findAccountByEmail(normalizedEmail);
    if (existingByEmail) {
      if (existingByEmail.id !== user.id || existingByEmail.status === "deleted") {
        report.conflicts += 1;
        report.results.push({ id: user.id, outcome: "account_id_or_status_conflict" });
        continue;
      }
      report.existing += 1;
      const verifiedAt = existingByEmail.legacy_password_verified_at;
      if (apply && clearLegacyPassword && user.password && existingByEmail.password_verifier &&
          Number.isFinite(verifiedAt) && verifiedAt > 0) {
        const updated = { ...user, password: null, passwordDeletedAt: new Date(now).toISOString() };
        await kv.put(`user:${user.id}`, JSON.stringify(updated));
        report.clearedPasswords += 1;
      }
      report.results.push({ id: user.id, outcome: "existing" });
      continue;
    }

    if (!user.password || typeof user.password !== "object") {
      report.conflicts += 1;
      report.results.push({ id: user.id, outcome: "missing_legacy_verifier" });
      continue;
    }

    if (apply) {
      try {
        await repository.createAccount({
          id: user.id,
          email: normalizedEmail,
          display_name: user.displayName || "",
          password_verifier: JSON.stringify(user.password),
          status: "active",
          password_upgrade_required: true,
          created_at: Date.parse(user.createdAt) || now,
          updated_at: now,
        });
        report.created += 1;
        report.results.push({ id: user.id, outcome: "created" });
      } catch (error) {
        if (error?.code === "email_exists") {
          report.conflicts += 1;
          report.results.push({ id: user.id, outcome: "concurrent_email_conflict" });
        } else {
          throw error;
        }
      }
    } else {
      report.created += 1;
      report.results.push({ id: user.id, outcome: "would_create" });
    }
  }

  return report;
}
