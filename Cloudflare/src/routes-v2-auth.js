import {
  ACCESS_TOKEN_TTL_SECONDS,
  MAX_JSON_BODY_BYTES,
  REFRESH_IDLE_TTL_SECONDS,
  SESSION_ABSOLUTE_TTL_SECONDS,
  SECURITY_EVENT_RETENTION_SECONDS,
} from "./config.js";
import {
  HttpError,
  assertJsonContentType,
  readBodyBytes,
  parseJsonBytes,
  requireAdmin,
  requireBearer,
} from "./http.js";
import {
  normalizeDeviceID,
  validateDeviceMetadata,
  validateDevicePublicKey,
  verifyDeviceSignature,
} from "./device-auth.js";
import { repositoryFor } from "./identity-repository.js";
import { checkIdentityRateLimit } from "./rate-limit.js";
import {
  fingerprintIP,
  hashPassword,
  normalizeEmail,
  passwordCharacterLength,
  passwordNeedsUpgrade,
  publicUser,
  randomToken,
  sha256Hex,
  validateDisplayName,
  validateLegacyLoginPassword,
  validatePassword,
  verifyPassword,
} from "./security.js";
import {
  createUser,
  deleteSession,
  findUserByEmail,
  getUserById,
  authenticateSession,
  updateUser,
} from "./store.js";

const ISO = (ms) => new Date(ms).toISOString();

function nowFrom(config) {
  return typeof config.now === "function" ? config.now() : Date.now();
}

function requestID(request) {
  const value = request.headers.get("x-request-id");
  return value && /^[A-Za-z0-9._:-]{1,128}$/.test(value) ? value : null;
}

function ipMetadata(request, config) {
  const ip = request.headers.get("cf-connecting-ip") || "";
  if (!ip || !config.fingerprintPepper) return Promise.resolve(null);
  return fingerprintIP(ip, config);
}

async function audit(repository, request, config, fields) {
  try {
    const now = fields.created_at || nowFrom(config);
    await repository.addSecurityEvent({
      id: crypto.randomUUID(),
      account_id: fields.account_id || null,
      device_id: fields.device_id || null,
      ip_hash: await ipMetadata(request, config),
      action: fields.action,
      outcome: fields.outcome,
      error_code: fields.error_code || null,
      request_id: requestID(request),
      created_at: now,
    });
  } catch {
    // Auditing must not turn a valid login into a credential leak or a 500.
    // The event itself contains only bounded metadata, never request bodies.
  }
}

function accountUser(account, kvUser = null) {
  const credits = Number.isSafeInteger(kvUser?.credits) ? kvUser.credits : 0;
  return {
    id: account.id,
    email: account.email,
    displayName: account.display_name || kvUser?.displayName || "",
    credits,
    createdAt: kvUser?.createdAt || ISO(account.created_at),
  };
}

function publicDevice(device, currentDeviceId = null) {
  return {
    id: device.id,
    name: device.name || "",
    platform: device.platform || "",
    status: device.status,
    createdAt: ISO(device.created_at),
    lastUsedAt: device.last_used_at ? ISO(device.last_used_at) : null,
    revokedAt: device.revoked_at ? ISO(device.revoked_at) : null,
    current: device.id === currentDeviceId,
  };
}

function authBody({ access, refresh, session, account, device, kvUser, upgrade }) {
  return {
    accessToken: access.token,
    refreshToken: refresh.token,
    token: access.token,
    tokenType: "Bearer",
    expiresAt: ISO(access.expires_at),
    expiresIn: ACCESS_TOKEN_TTL_SECONDS,
    refreshExpiresAt: ISO(refresh.expires_at),
    sessionExpiresAt: ISO(session.absolute_expires_at),
    passwordUpgradeRequired: Boolean(upgrade),
    user: accountUser(account, kvUser),
    device: publicDevice(device, device.id),
  };
}

async function readSignedJson(request, config, device, repository, url) {
  assertJsonContentType(request);
  const rawBody = await readBodyBytes(request, MAX_JSON_BODY_BYTES);
  await verifyDeviceSignature({
    request, url, rawBody, device, repository, now: nowFrom(config),
  });
  return rawBody.byteLength ? parseJsonBytes(rawBody) : {};
}

async function readOptionalJson(request) {
  const contentType = request.headers.get("content-type") || "";
  if (contentType && !contentType.toLowerCase().startsWith("application/json")) {
    throw new HttpError(415, "unsupported_media_type", "请使用 application/json。");
  }
  const bytes = await readBodyBytes(request, MAX_JSON_BODY_BYTES);
  return bytes.byteLength ? parseJsonBytes(bytes) : {};
}

function validateDeviceEnrollment(body) {
  const deviceID = normalizeDeviceID(body.deviceID);
  if (!deviceID) throw new HttpError(400, "invalid_device_id", "deviceID 无效。");
  return {
    id: deviceID,
    public_key: validateDevicePublicKey(body.publicKey),
    name: validateDeviceMetadata(body.deviceName ?? body.name, "deviceName"),
    platform: validateDeviceMetadata(body.platform, "platform", 80),
  };
}

function accountStatus(account) {
  if (!account || account.status === "deleted") {
    throw new HttpError(401, "invalid_credentials", "邮箱或密码错误。");
  }
  if (account.status !== "active") {
    throw new HttpError(403, "account_disabled", "账户已停用，请联系管理员。");
  }
}

function assertActiveContext({ account, device, session, refresh = null, now }) {
  if (!account || account.status === "deleted") {
    throw new HttpError(401, "unauthorized", "账户不可用。");
  }
  if (account.status !== "active") {
    throw new HttpError(403, "account_disabled", "账户已停用，请联系管理员。");
  }
  if (!device) throw new HttpError(401, "unauthorized", "设备不存在。");
  if (device.status === "revoked") {
    throw new HttpError(401, "device_revoked", "设备已被吊销，请重新登录。");
  }
  if (device.status !== "active") {
    throw new HttpError(401, "device_revoked", "设备状态无效，请重新登录。");
  }
  if (!session || session.status === "revoked") {
    throw new HttpError(401, "session_expired", "登录会话已退出，请重新登录。");
  }
  if (session.absolute_expires_at <= now) {
    throw new HttpError(401, "session_expired", "登录会话已超过 90 天有效期，请重新登录。");
  }
  if (refresh) {
    if (refresh.status === "rotated" || refresh.status === "revoked") {
      throw new HttpError(401, "refresh_reuse_detected", "刷新令牌已使用或吊销；为保护账户，整个会话族已退出。");
    }
    if (refresh.status !== "active") {
      throw new HttpError(401, "invalid_refresh_token", "刷新令牌无效。");
    }
    if (refresh.expires_at <= now) {
      throw new HttpError(401, "session_expired", "刷新登录已过期，请重新登录。");
    }
  }
}

async function issueSession(repository, {
  account, device, now, config, kvUser = null, upgrade = false,
}) {
  const session = {
    id: crypto.randomUUID(),
    account_id: account.id,
    device_id: device.id,
    status: "active",
    absolute_expires_at: now + SESSION_ABSOLUTE_TTL_SECONDS * 1000,
    created_at: now,
    last_used_at: now,
  };
  await repository.createSession(session);
  const access = {
    token: randomToken(32, "at_"),
    expires_at: now + ACCESS_TOKEN_TTL_SECONDS * 1000,
    created_at: now,
  };
  access.token_hash = await sha256Hex(access.token);
  await repository.createAccessToken({
    token_hash: access.token_hash,
    session_id: session.id,
    account_id: account.id,
    device_id: device.id,
    expires_at: access.expires_at,
    created_at: now,
  });
  const refresh = {
    token: randomToken(32, "rt_"),
    expires_at: now + REFRESH_IDLE_TTL_SECONDS * 1000,
    created_at: now,
  };
  refresh.token_hash = await sha256Hex(refresh.token);
  await repository.createRefreshToken({
    token_hash: refresh.token_hash,
    session_id: session.id,
    account_id: account.id,
    device_id: device.id,
    status: "active",
    expires_at: refresh.expires_at,
    created_at: now,
  });
  return authBody({ access, refresh, session, account, device, kvUser, upgrade });
}

async function ensureKvUser(env, account, displayName, { pending = false } = {}) {
  const kv = env.AETHERIS_KV;
  if (!kv) return null;
  let user = await getUserById(kv, account.id);
  if (user) {
    if (pending && user.registrationPending) {
      user.registrationPending = false;
      await updateUser(kv, user);
    }
    return user;
  }
  user = await findUserByEmail(kv, account.email);
  if (user && user.id !== account.id) {
    throw new HttpError(409, "account_id_conflict", "既有账户 ID 冲突，需先完成迁移核验。");
  }
  if (user) return user;
  try {
    user = await createUser(kv, {
      id: account.id,
      email: account.email,
      displayName,
      passwordRecord: {
        algorithm: "disabled-after-d1-enrollment",
        iterations: 0,
        salt: "",
        hash: "",
      },
      signupCredits: 0,
    });
    if (pending) {
      user.registrationPending = true;
      await updateUser(kv, user);
    }
    return user;
  } catch (error) {
    if (error instanceof HttpError && error.code === "email_exists") {
      const existing = await findUserByEmail(kv, account.email);
      if (existing && existing.id !== account.id) {
        throw new HttpError(409, "account_id_conflict", "既有账户 ID 冲突，需先完成迁移核验。");
      }
      return existing;
    }
    throw error;
  }
}

async function createDevice(repository, account, enrollment, now) {
  const existing = await repository.findDeviceByPublicKey(enrollment.public_key);
  if (existing) {
    if (existing.account_id !== account.id) {
      throw new HttpError(409, "device_public_key_conflict", "设备公钥已绑定其他账户。");
    }
    if (existing.id !== enrollment.id) {
      throw new HttpError(409, "device_id_conflict", "设备 ID 与已登记公钥不匹配。");
    }
    if (existing.status !== "active") {
      throw new HttpError(401, "device_revoked", "设备已被吊销，请使用新的设备身份登录。");
    }
    return existing;
  }
  const existingID = await repository.findDevice(enrollment.id);
  if (existingID) {
    if (existingID.account_id !== account.id) {
      throw new HttpError(409, "device_id_conflict", "设备 ID 已被使用。");
    }
    if (existingID.public_key !== enrollment.public_key) {
      throw new HttpError(409, "device_key_conflict", "设备 ID 已绑定其他公钥。");
    }
    return existingID;
  }
  return repository.createDevice({
    id: enrollment.id,
    account_id: account.id,
    public_key: enrollment.public_key,
    name: enrollment.name,
    platform: enrollment.platform,
    status: "active",
    created_at: now,
    last_used_at: now,
  });
}

async function authenticatePassword({ env, config, repository, email, password, request }) {
  const account = await repository.findAccountByEmail(email);
  const kvUser = await findUserByEmail(env.AETHERIS_KV, email);
  const legacyRecord = kvUser?.password || null;
  const legacyMigrationCandidate = Boolean(legacyRecord) &&
    legacyRecord.algorithm !== "disabled-after-d1-enrollment" &&
    kvUser.registrationPending !== true;
  const record = account ? JSON.parse(account.password_verifier) : legacyRecord;
  const candidate = typeof password === "string" && passwordCharacterLength(password) <= 1024
    ? password
    : "";
  const valid = await verifyPassword(candidate, record, config.pbkdf2Iterations, {
    pepper: config.passwordPepper,
    pepperKeyID: config.pepperKeyID,
  });
  if (!account) {
    if (!valid || !kvUser || typeof password !== "string" || passwordCharacterLength(password) > 1024) {
      await audit(repository, request, config, {
        action: "auth.login", outcome: "failure", error_code: "invalid_credentials",
      });
      throw new HttpError(401, "invalid_credentials", "邮箱或密码错误。");
    }
  } else if (!valid || typeof password !== "string" || passwordCharacterLength(password) > 1024) {
    await audit(repository, request, config, {
      account_id: account.id, action: "auth.login", outcome: "failure",
      error_code: "invalid_credentials",
    });
    throw new HttpError(401, "invalid_credentials", "邮箱或密码错误。");
  }
  if (account) accountStatus(account);

  const now = nowFrom(config);
  let resolvedAccount = account;
  let upgrade = account?.password_upgrade_required || passwordNeedsUpgrade(record);
  if (!resolvedAccount) {
    // Login-time compatibility enrollment only. Task 8's batch migration and
    // old-password erasure are deliberately not performed here. Without a
    // pepper the legacy verifier can still be checked, but is marked for
    // upgrade rather than presenting the account as current.
    if (kvUser.id && kvUser.status === "deleted") {
      throw new HttpError(401, "invalid_credentials", "邮箱或密码错误。");
    }
    const verifier = config.passwordPepper
      ? await hashPassword(password, config.pbkdf2Iterations, {
        pepper: config.passwordPepper,
        pepperKeyID: config.pepperKeyID,
      })
      : record;
    try {
      resolvedAccount = await repository.createAccount({
        id: kvUser.id,
        email,
        display_name: kvUser.displayName || "",
        password_verifier: JSON.stringify(verifier),
        password_upgrade_required: !config.passwordPepper || passwordCharacterLength(password) < 15,
        created_at: Date.parse(kvUser.createdAt) || now,
        updated_at: now,
      });
    } catch (error) {
      if (!(error instanceof HttpError) || error.code !== "email_exists") throw error;
      // A concurrent first login may have enrolled this legacy email. Never
      // accept the old KV verifier against the newly authoritative record
      // without proving the same password against that record.
      resolvedAccount = await repository.findAccountByEmail(email);
      if (!resolvedAccount) throw error;
      const authoritative = JSON.parse(resolvedAccount.password_verifier);
      const validNew = await verifyPassword(candidate, authoritative, config.pbkdf2Iterations, {
        pepper: config.passwordPepper, pepperKeyID: config.pepperKeyID,
      });
      if (!validNew) throw new HttpError(401, "invalid_credentials", "邮箱或密码错误。");
      // The authoritative D1 record won a concurrent first enrollment; the
      // successful recheck below is the login proof required for migration.
      accountStatus(resolvedAccount);
    }
    if (resolvedAccount.id !== kvUser.id) {
      throw new HttpError(409, "account_id_conflict", "既有账户 ID 冲突，需先完成迁移核验。");
    }
    upgrade = Boolean(resolvedAccount.password_upgrade_required) ||
      passwordCharacterLength(password) < 15;
  } else if (passwordNeedsUpgrade(record) && config.passwordPepper) {
    const verifier = await hashPassword(password, config.pbkdf2Iterations, {
      pepper: config.passwordPepper,
      pepperKeyID: config.pepperKeyID,
    });
    const changeRequired = passwordCharacterLength(password) < 15;
    await repository.updateAccountPassword(
      resolvedAccount.id, JSON.stringify(verifier), changeRequired, now,
    );
    resolvedAccount = await repository.findAccountById(resolvedAccount.id);
    upgrade = changeRequired;
    if (kvUser) {
      kvUser.password = verifier;
      kvUser.passwordUpgradeRequired = changeRequired;
      await updateUser(env.AETHERIS_KV, kvUser);
    }
  } else {
    upgrade = Boolean(resolvedAccount.password_upgrade_required) ||
      passwordCharacterLength(password) < 15 || passwordNeedsUpgrade(record);
  }
  if (valid && legacyMigrationCandidate) {
    // A successful password login proves the now-authoritative D1 verifier is
    // usable. This marker alone does not erase KV; the separate apply flag
    // and migration run are still required. New registrations are excluded.
    await repository.markLegacyPasswordVerified(resolvedAccount.id, now);
    resolvedAccount = await repository.findAccountById(resolvedAccount.id);
  }
  return { account: resolvedAccount, kvUser, upgrade };
}

export async function registerV2(request, env, config) {
  if (!config.passwordPepper) {
    throw new HttpError(503, "password_pepper_not_configured", "账户安全配置尚未完成。");
  }
  const body = await readJsonForV2(request);
  const email = normalizeEmail(body.email);
  const password = validatePassword(body.password);
  const displayName = validateDisplayName(body.displayName);
  const enrollment = validateDeviceEnrollment(body);
  if (typeof body.inviteToken !== "string" || !body.inviteToken || body.inviteToken.length > 512) {
    throw new HttpError(403, "invite_required", "注册需要有效邀请。");
  }
  const inviteHash = await sha256Hex(body.inviteToken);
  const now = nowFrom(config);
  const existingKv = await findUserByEmail(env.AETHERIS_KV, email);
  if (existingKv && !existingKv.registrationPending) {
    throw new HttpError(409, "email_exists", "该邮箱已注册；请直接登录或联系管理员迁移。");
  }
  const verifier = await hashPassword(password, config.pbkdf2Iterations, {
    pepper: config.passwordPepper,
    pepperKeyID: config.pepperKeyID,
  });
  const accountID = existingKv?.registrationPending ? existingKv.id : crypto.randomUUID();
  let account;
  try {
    account = await repositoryFor(env).createAccountWithInvite({
      id: accountID,
      email,
      display_name: displayName,
      password_verifier: JSON.stringify(verifier),
      password_upgrade_required: false,
      created_at: now,
      updated_at: now,
    }, inviteHash);
  } catch (error) {
    if (error instanceof HttpError) {
      await audit(repositoryFor(env), request, config, {
        action: "auth.register", outcome: "failure", error_code: error.code,
      });
    }
    throw error;
  }
  let kvUser = null;
  let device;
  let result;
  try {
    kvUser = await ensureKvUser(env, account, displayName, { pending: true });
    device = await createDevice(repositoryFor(env), account, enrollment, now);
    result = await issueSession(repositoryFor(env), {
      account, device, now, config, kvUser, upgrade: false,
    });
    if (kvUser?.registrationPending) {
      kvUser.registrationPending = false;
      await updateUser(env.AETHERIS_KV, kvUser);
    }
    await repositoryFor(env).pruneIdentity(now).catch(() => {});
  } catch (error) {
    // Compensation keeps a failed registration retryable without consuming
    // the invite permanently. KV compensation is intentionally not deleted:
    // its zero-credit placeholder may already be the authoritative balance.
    await repositoryFor(env).revokeAllDevices(account.id, now, "registration_compensation").catch(() => {});
    await repositoryFor(env).deleteAccountCompensation(account.id).catch(() => {});
    await repositoryFor(env).releaseInvite(inviteHash, account.id).catch(() => {});
    throw error;
  }
  await audit(repositoryFor(env), request, config, {
    account_id: account.id, device_id: device.id, action: "auth.register", outcome: "success",
  });
  return { status: 201, body: result };
}

async function readJsonForV2(request) {
  assertJsonContentType(request);
  return parseJsonBytes(await readBodyBytes(request, MAX_JSON_BODY_BYTES));
}

export async function loginV2(request, env, config) {
  const body = await readJsonForV2(request);
  let email;
  try {
    email = normalizeEmail(body.email);
  } catch {
    email = `unknown-${crypto.randomUUID()}@invalid.aetheris.local`;
  }
  validateLegacyLoginPassword(body.password);
  const enrollment = validateDeviceEnrollment(body);
  const repository = repositoryFor(env);
  const { account, kvUser, upgrade } = await authenticatePassword({
    env, config, repository, email, password: body.password, request,
  });
  checkIdentityRateLimit("auth_login", { accountId: account.id }, nowFrom(config));
  const now = nowFrom(config);
  const device = await createDevice(repository, account, enrollment, now);
  const resolvedKvUser = kvUser || await ensureKvUser(env, account, account.display_name);
  const result = await issueSession(repository, {
    account, device, now, config, kvUser: resolvedKvUser, upgrade,
  });
  await audit(repository, request, config, {
    account_id: account.id, device_id: device.id, action: "auth.login", outcome: "success",
  });
  return { status: 200, body: result };
}

async function authenticatedAccessToken(request, env, config) {
  const token = requireBearer(request);
  const hash = await sha256Hex(token);
  const repository = repositoryFor(env);
  const access = await repository.findAccessToken(hash);
  if (!access) throw new HttpError(401, "unauthorized", "登录已失效，请重新登录。");
  const now = nowFrom(config);
  if (access.expires_at <= now || access.status === "revoked") {
    throw new HttpError(401, "session_expired", "访问凭证已轮换或过期，请刷新登录。");
  }
  const [account, device, session] = await Promise.all([
    repository.findAccountById(access.account_id),
    repository.findDevice(access.device_id),
    repository.findSession(access.session_id),
  ]);
  assertActiveContext({ account, device, session, now });
  checkIdentityRateLimit("auth_session", {
    accountId: account.id, deviceId: device.id,
  }, now);
  return { repository, access, account, device, session, now };
}

async function requireSignedAccessToken(request, env, config, url) {
  const context = await authenticatedAccessToken(request, env, config);
  checkIdentityRateLimit("auth_device_write", {
    accountId: context.account.id, deviceId: context.device.id,
  }, context.now);
  const rawBody = await readBodyBytes(request, MAX_JSON_BODY_BYTES);
  await verifyDeviceSignature({
    request, url, rawBody, device: context.device,
    repository: context.repository, now: context.now,
  });
  return { ...context, rawBody };
}

export async function refreshV2(request, env, config, url) {
  const repository = repositoryFor(env);
  const body = await readSignedJsonForRefresh(request, config, repository, url);
  if (typeof body.refreshToken !== "string" || !/^rt_[A-Za-z0-9_-]{43,256}$/.test(body.refreshToken)) {
    throw new HttpError(401, "invalid_refresh_token", "刷新令牌无效。");
  }
  const hash = await sha256Hex(body.refreshToken);
  const current = await repository.findRefreshToken(hash);
  const now = nowFrom(config);
  if (!current) throw new HttpError(401, "invalid_refresh_token", "刷新令牌无效。");
  const [account, device, session] = await Promise.all([
    repository.findAccountById(current.account_id),
    repository.findDevice(current.device_id),
    repository.findSession(current.session_id),
  ]);

  if (current.status === "rotated" || current.status === "revoked") {
    if (current.session_id) {
      await repository.revokeFamilyRefreshTokens(current.session_id, now, "refresh_reuse_detected");
      await audit(repository, request, config, {
        account_id: current.account_id, device_id: current.device_id,
        action: "auth.refresh_reuse", outcome: "failure", error_code: "refresh_reuse_detected",
      });
    }
    throw new HttpError(401, "refresh_reuse_detected", "刷新令牌已使用或吊销；为保护账户，整个会话族已退出。");
  }
  assertActiveContext({ account, device, session, refresh: current, now });
  checkIdentityRateLimit("auth_refresh", {
    accountId: account.id, deviceId: device.id,
  }, now);

  // Verify possession before consuming the one-time token.
  const replacement = randomToken(32, "rt_");
  const replacementHash = await sha256Hex(replacement);
  const access = {
    token: randomToken(32, "at_"),
    expires_at: now + ACCESS_TOKEN_TTL_SECONDS * 1000,
    created_at: now,
  };
  access.token_hash = await sha256Hex(access.token);
  const nextRefresh = {
    token: replacement,
    token_hash: replacementHash,
    expires_at: Math.min(
      now + REFRESH_IDLE_TTL_SECONDS * 1000,
      session.absolute_expires_at,
    ),
    created_at: now,
  };
  let rotated;
  try {
    rotated = await repository.rotateRefreshToken(hash, replacementHash, now, {
      session_id: session.id,
      account_id: account.id,
      device_id: device.id,
      refresh_expires_at: nextRefresh.expires_at,
      access_hash: access.token_hash,
      access_expires_at: access.expires_at,
    });
  } catch (error) {
    await repository.revokeFamilyRefreshTokens(current.session_id, now, "refresh_reuse_detected");
    throw error;
  }
  if (!rotated) {
    await repository.revokeFamilyRefreshTokens(current.session_id, now, "refresh_reuse_detected");
    throw new HttpError(401, "refresh_reuse_detected", "刷新令牌已被使用；整个会话族已退出。");
  }
  const kvUser = await getUserById(env.AETHERIS_KV, account.id).catch(() => null);
  return {
    status: 200,
    body: authBody({
      access, refresh: nextRefresh, session, account, device, kvUser,
      upgrade: Boolean(account.password_upgrade_required),
    }),
  };
}

async function readSignedJsonForRefresh(request, config, repository, url) {
  assertJsonContentType(request);
  const rawBody = await readBodyBytes(request, MAX_JSON_BODY_BYTES);
  // The device ID is authenticated against the token record below. Before
  // that lookup, validate only its shape; never trust it for account scope.
  const headerDevice = normalizeDeviceID(request.headers.get("x-aetheris-device"));
  if (!headerDevice) throw new HttpError(401, "device_signature_invalid", "设备签名无效。");
  const body = parseJsonBytes(rawBody);
  const token = typeof body.refreshToken === "string" ? body.refreshToken : "";
  if (!/^rt_[A-Za-z0-9_-]{43,256}$/.test(token)) {
    throw new HttpError(401, "invalid_refresh_token", "刷新令牌无效。");
  }
  const hash = await sha256Hex(token);
  const stored = await repository.findRefreshToken(hash);
  if (!stored || stored.device_id !== headerDevice) {
    throw new HttpError(401, "device_signature_invalid", "设备签名无效。");
  }
  const device = await repository.findDevice(stored.device_id);
  const now = nowFrom(config);
  try {
    await verifyDeviceSignature({ request, url, rawBody, device, repository, now });
  } catch (error) {
    if (error.code === "device_nonce_replayed") {
      // A repeated signed request can be a retry of the same rotation. Do not
      // let nonce deduplication hide an old-token replay from family defense.
      return { ...body, rawBody, nonceReplayed: true };
    }
    throw error;
  }
  return { ...body, rawBody, nonceReplayed: false };
}

export async function meV2(request, env, config) {
  const context = await authenticateAccessOrLegacy(request, env, config);
  if (context.legacy) {
    return {
      status: 200,
      body: {
        user: publicUser(context.user),
        credits: context.user.credits,
        legacySession: true,
      },
    };
  }
  const kvUser = await getUserById(env.AETHERIS_KV, context.account.id).catch(() => null);
  return {
    status: 200,
    body: {
      user: accountUser(context.account, kvUser),
      credits: kvUser?.credits ?? 0,
      accessExpiresAt: ISO(context.access.expires_at),
      sessionExpiresAt: ISO(context.session.absolute_expires_at),
    },
  };
}

export async function deviceExchangeV2(request, env, config) {
  if (!config.legacySessionsEnabled) {
    throw new HttpError(401, "legacy_sessions_disabled", "旧会话兑换已关闭，请重新登录。");
  }
  const repository = repositoryFor(env);
  const body = await readJsonForV2(request);
  const legacyToken = typeof body.legacyToken === "string" ? body.legacyToken : "";
  if (!/^[A-Za-z0-9_-]{20,256}$/.test(legacyToken)) {
    throw new HttpError(401, "unauthorized", "旧会话无效，请重新登录。");
  }
  const legacy = await authenticateSession(env.AETHERIS_KV, legacyToken);
  const { user } = legacy;
  if (!user || user.status === "deleted") {
    throw new HttpError(401, "unauthorized", "账户不可用。");
  }
  const enrollment = validateDeviceEnrollment(body);
  const now = nowFrom(config);
  let account = await repository.findAccountById(user.id);
  if (account) {
    accountStatus(account);
    if (account.email !== normalizeEmail(user.email)) {
      throw new HttpError(409, "account_id_conflict", "账户邮箱与迁移记录不一致。");
    }
  } else if (!user.password || typeof user.password !== "object") {
    // Exchange proves possession of a valid legacy session, not knowledge of
    // the password. Import the existing verifier unchanged and require upgrade
    // on the next password login; never invent an empty verifier.
    throw new HttpError(409, "legacy_account_migration_required", "账户需要先完成密码验证迁移。");
  }

  // KV has no atomic compare-and-delete. Claim the SHA-256 bearer hash in D1
  // before creating any device/session so concurrent requests cannot enroll
  // multiple devices with one copied legacy token.
  const legacyExpiresAt = Date.parse(legacy.session.expiresAt);
  const claimExpiresAt = Number.isFinite(legacyExpiresAt)
    ? legacyExpiresAt
    : now + 30 * 24 * 60 * 60 * 1000;
  const claimed = await repository.claimLegacySessionExchange(
    legacy.tokenHash, user.id, enrollment.id, claimExpiresAt, now,
  );
  if (!claimed) {
    throw new HttpError(401, "legacy_session_already_exchanged", "旧会话已完成设备兑换，请直接登录。");
  }

  let device;
  let result;
  try {
    if (!account) {
      try {
        account = await repository.createAccount({
          id: user.id,
          email: normalizeEmail(user.email),
          display_name: user.displayName || "",
          password_verifier: JSON.stringify(user.password),
          status: "active",
          password_upgrade_required: true,
          created_at: Date.parse(user.createdAt) || now,
          updated_at: now,
        });
      } catch (error) {
        if (!(error instanceof HttpError) || error.code !== "email_exists") throw error;
        account = await repository.findAccountById(user.id);
        if (!account) throw error;
      }
    }
    accountStatus(account);
    if (account.email !== normalizeEmail(user.email) || account.id !== user.id) {
      throw new HttpError(409, "account_id_conflict", "账户邮箱与迁移记录不一致。");
    }
    device = await createDevice(repository, account, enrollment, now);
    result = await issueSession(repository, {
      account, device, now, config, kvUser: user, upgrade: true,
    });
  } catch (error) {
    // No usable credentials were issued. Release only this device's claim so a
    // transient D1 failure does not force the user through password recovery.
    await repository.releaseLegacySessionExchange(legacy.tokenHash, enrollment.id).catch(() => {});
    throw error;
  }

  // Credentials have already been issued. Never release the claim or turn a
  // post-commit KV/audit failure into a retryable exchange response.
  await deleteSession(env.AETHERIS_KV, legacyToken).catch(() => {});
  await audit(repository, request, config, {
    account_id: account.id, device_id: device.id,
    action: "auth.device_exchange", outcome: "success",
  });
  return { status: 200, body: result };
}

export async function listDevicesV2(request, env, config) {
  const { repository, account, device } = await authenticatedAccessToken(request, env, config);
  const devices = await repository.listDevices(account.id);
  return {
    status: 200,
    body: {
      devices: devices.map((item) => publicDevice(item, device.id)),
    },
  };
}

export async function revokeDeviceV2(request, env, config, url, deviceID) {
  const context = await requireSignedAccessToken(request, env, config, url);
  const targetID = normalizeDeviceID(deviceID);
  if (!targetID) throw new HttpError(404, "device_not_found", "设备不存在。");
  await parseJsonBytesIfPresent(context.rawBody);
  await context.repository.revokeDevice(
    context.account.id, targetID, context.now, "user_revoked_device",
  );
  const target = await context.repository.findDevice(targetID);
  await audit(context.repository, request, config, {
    account_id: context.account.id, device_id: targetID, action: "device.revoke", outcome: "success",
  });
  return { status: 200, body: { ok: true, device: publicDevice(target, context.device.id) } };
}

function parseJsonBytesIfPresent(bytes) {
  return bytes.byteLength ? parseJsonBytes(bytes) : {};
}

export async function logoutV2(request, env, config, url) {
  const context = await requireSignedAccessToken(request, env, config, url);
  parseJsonBytesIfPresent(context.rawBody);
  await context.repository.revokeSession(context.session.id, context.now, "user_logout");
  await audit(context.repository, request, config, {
    account_id: context.account.id, device_id: context.device.id, action: "auth.logout", outcome: "success",
  });
  return { status: 200, body: { ok: true } };
}

async function deleteLegacySessionsForAccount(env, accountId) {
  if (!env.AETHERIS_KV?.list || !env.AETHERIS_KV?.delete) return;
  const listed = await env.AETHERIS_KV.list({ prefix: "session:", limit: 1000 });
  for (const item of listed.keys) {
    const session = await env.AETHERIS_KV.get(item.name, "json");
    if (session?.userId === accountId) await env.AETHERIS_KV.delete(item.name);
  }
}

export async function logoutAllV2(request, env, config, url) {
  const context = await requireSignedAccessToken(request, env, config, url);
  parseJsonBytesIfPresent(context.rawBody);
  await context.repository.revokeAllDevices(
    context.account.id, context.now, "user_logout_all",
  );
  await deleteLegacySessionsForAccount(env, context.account.id);
  await audit(context.repository, request, config, {
    account_id: context.account.id, device_id: context.device.id, action: "auth.logout_all", outcome: "success",
  });
  return { status: 200, body: { ok: true } };
}

export async function deleteAccountV2(request, env, config, url) {
  const context = await requireSignedAccessToken(request, env, config, url);
  const body = parseJsonBytes(context.rawBody);
  validateLegacyLoginPassword(body.password);
  const record = JSON.parse(context.account.password_verifier);
  const valid = await verifyPassword(body.password, record, config.pbkdf2Iterations, {
    pepper: config.passwordPepper,
    pepperKeyID: config.pepperKeyID,
  });
  if (!valid) {
    await audit(context.repository, request, config, {
      account_id: context.account.id, device_id: context.device.id,
      action: "account.delete", outcome: "failure", error_code: "invalid_credentials",
    });
    throw new HttpError(401, "invalid_credentials", "密码错误，账户未删除。");
  }
  const kvUser = await getUserById(env.AETHERIS_KV, context.account.id).catch(() => null);
  const oldEmail = context.account.email;
  await context.repository.revokeAllDevices(context.account.id, context.now, "account_deleted");
  await context.repository.markAccountDeleted(context.account.id, context.now);
  await context.repository.purgeAccountAuth(context.account.id, context.now);
  await context.repository.anonymizeSecurityEvents(context.account.id, context.now);
  if (kvUser) {
    kvUser.status = "deleted";
    kvUser.email = `deleted+${context.account.id}@invalid.aetheris.local`;
    kvUser.displayName = "";
    kvUser.password = null;
    kvUser.recentLedger = [];
    kvUser.passwordDeletedAt = ISO(context.now);
    kvUser.sessionsDisabledAt = ISO(context.now);
    await updateUser(env.AETHERIS_KV, kvUser);
    if (env.AETHERIS_KV.delete) {
      if (oldEmail) await env.AETHERIS_KV.delete(`email:${oldEmail}`);
      // Remove only this account's legacy bearer sessions. Session index is
      // not enumerated for content; keys are hashes and values have no body.
      await deleteLegacySessionsForAccount(env, context.account.id);
    }
  }
  await audit(context.repository, request, config, {
    action: "account.delete", outcome: "success",
  });
  await context.repository.anonymizeSecurityEvents(context.account.id, context.now);
  return { status: 200, body: { ok: true, deleted: true } };
}

export async function createInviteV2(request, env, config) {
  requireAdmin(request, env);
  const body = await readJsonForV2(request);
  const email = normalizeEmail(body.email);
  const ttlSeconds = Number.isSafeInteger(body.expiresInSeconds)
    ? body.expiresInSeconds
    : 7 * 24 * 60 * 60;
  if (ttlSeconds < 300 || ttlSeconds > 30 * 24 * 60 * 60) {
    throw new HttpError(400, "invalid_invite_expiry", "邀请有效期必须为 5 分钟至 30 天。");
  }
  const token = randomToken(32, "inv_");
  const now = nowFrom(config);
  const repository = repositoryFor(env);
  await repository.createInvite({
    id: crypto.randomUUID(),
    token_hash: await sha256Hex(token),
    email,
    status: "active",
    expires_at: now + ttlSeconds * 1000,
    created_at: now,
  });
  return {
    status: 201,
    body: {
      inviteToken: token,
      email,
      expiresAt: ISO(now + ttlSeconds * 1000),
    },
  };
}

export async function authenticateAccessOrLegacy(request, env, config) {
  const token = requireBearer(request);
  if (/^at_[A-Za-z0-9_-]{43,256}$/.test(token)) {
    return authenticatedAccessToken(request, env, config);
  }
  if (!config.legacySessionsEnabled) {
    throw new HttpError(401, "unauthorized", "旧登录已停用，请重新登录。");
  }
  const { authenticateSession } = await import("./store.js");
  const legacy = await authenticateSession(env.AETHERIS_KV, token);
  if (legacy.user?.status === "deleted") {
    throw new HttpError(401, "unauthorized", "账户不可用。");
  }
  if (env.IDENTITY_REPOSITORY || env.AETHERIS_DB) {
    const exchanged = await repositoryFor(env).findLegacySessionExchange(legacy.tokenHash);
    if (exchanged) {
      throw new HttpError(401, "legacy_session_already_exchanged", "旧会话已完成设备兑换，请使用新会话。");
    }
  }
  return {
    legacy: true,
    account: {
      id: legacy.user.id,
      email: legacy.user.email,
      display_name: legacy.user.displayName || "",
      status: "active",
    },
    user: legacy.user,
    session: legacy.session,
    tokenHash: legacy.tokenHash,
  };
}

export { audit as auditIdentity, publicDevice, ISO as isoTime };
