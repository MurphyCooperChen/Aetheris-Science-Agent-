import {
  MAX_JSON_BODY_BYTES,
  SESSION_TTL_SECONDS,
} from "./config.js";
import { HttpError, readJson, requireBearer } from "./http.js";
import {
  createSession,
  createUser,
  deleteSession,
  findUserByEmail,
  authenticateSession,
} from "./store.js";
import {
  hashPassword,
  normalizeEmail,
  passwordCharacterLength,
  passwordNeedsUpgrade,
  publicUser,
  validateDisplayName,
  validatePassword,
  verifyPassword,
} from "./security.js";
import { authenticateAccessOrLegacy } from "./routes-v2-auth.js";

function legacyPasswordUpgrade(user, password) {
  return Boolean(user.passwordUpgradeRequired) || passwordCharacterLength(password) < 15 ||
    passwordNeedsUpgrade(user.password);
}

export async function register(request, env, config) {
  if (!config.allowPublicRegistration) {
    throw new HttpError(403, "invite_required", "当前为邀请制注册，请使用管理员邀请。");
  }
  if (!config.passwordPepper) {
    throw new HttpError(503, "password_pepper_not_configured", "账户安全配置尚未完成。");
  }
  const body = await readJson(request, MAX_JSON_BODY_BYTES);
  const email = normalizeEmail(body.email);
  const password = validatePassword(body.password);
  const displayName = validateDisplayName(body.displayName);

  if (await findUserByEmail(env.AETHERIS_KV, email)) {
    throw new HttpError(409, "email_exists", "该邮箱已注册。");
  }
  const passwordRecord = await hashPassword(password, config.pbkdf2Iterations, {
    pepper: config.passwordPepper,
    pepperKeyID: config.pepperKeyID,
  });
  const user = await createUser(env.AETHERIS_KV, {
    email,
    displayName,
    passwordRecord,
    signupCredits: config.signupCredits,
  });
  const session = await createSession(env.AETHERIS_KV, user.id);
  return {
    status: 201,
    body: {
      token: session.token,
      expiresAt: session.expiresAt,
      expiresIn: SESSION_TTL_SECONDS,
      passwordUpgradeRequired: false,
      user: publicUser(user),
    },
  };
}

export async function login(request, env, config) {
  const body = await readJson(request, MAX_JSON_BODY_BYTES);
  let email = null;
  try {
    email = normalizeEmail(body.email);
  } catch {
    // Keep the same expensive password derivation below for malformed email
    // and oversized password inputs.
  }
  const password = typeof body.password === "string" && body.password.length <= 1024
    ? body.password
    : "";
  const user = email ? await findUserByEmail(env.AETHERIS_KV, email) : null;
  // Always run PBKDF2 for unknown accounts to smooth timing differences.
  const valid = await verifyPassword(password, user?.password, config.pbkdf2Iterations, {
    pepper: config.passwordPepper,
    pepperKeyID: config.pepperKeyID,
  });
  if (!user || user.status === "deleted" || !valid || typeof body.password !== "string" ||
      body.password.length > 1024) {
    throw new HttpError(401, "invalid_credentials", "邮箱或密码错误。");
  }
  let upgrade = passwordCharacterLength(body.password) < 15;
  if (config.passwordPepper && passwordNeedsUpgrade(user.password)) {
    user.password = await hashPassword(body.password, config.pbkdf2Iterations, {
      pepper: config.passwordPepper,
      pepperKeyID: config.pepperKeyID,
    });
    user.passwordUpgradeRequired = upgrade;
    const { updateUser } = await import("./store.js");
    await updateUser(env.AETHERIS_KV, user);
  } else {
    upgrade = upgrade || Boolean(user.passwordUpgradeRequired);
  }
  const session = await createSession(env.AETHERIS_KV, user.id);
  return {
    status: 200,
    body: {
      token: session.token,
      expiresAt: session.expiresAt,
      expiresIn: SESSION_TTL_SECONDS,
      passwordUpgradeRequired: upgrade,
      user: publicUser(user),
    },
  };
}

export async function me(request, env, config) {
  const context = await authenticateAccessOrLegacy(request, env, config);
  if (context.legacy) {
    return {
      status: 200,
      body: { user: publicUser(context.user), credits: context.user.credits },
    };
  }
  const { getUserById } = await import("./store.js");
  const kvUser = await getUserById(env.AETHERIS_KV, context.account.id).catch(() => null);
  const user = kvUser || {
    ...context.account,
    displayName: context.account.display_name,
    credits: 0,
    createdAt: new Date().toISOString(),
  };
  return {
    status: 200,
    body: {
      user: publicUser(user),
      credits: user.credits ?? 0,
      accessExpiresAt: new Date(context.access.expires_at).toISOString(),
      sessionExpiresAt: new Date(context.session.absolute_expires_at).toISOString(),
    },
  };
}

export async function logout(request, env, config) {
  const context = await authenticateAccessOrLegacy(request, env, config);
  if (context.legacy) {
    await deleteSession(env.AETHERIS_KV, requireBearer(request));
  } else {
    await context.repository.revokeSession(context.session.id, Date.now(), "legacy_v1_logout");
  }
  return { status: 200, body: { ok: true } };
}
