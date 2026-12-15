/** Pure security policy. No environment reads, logs, storage, or network. */
export type ServiceAuthorization = {
  ok: boolean;
  mode: "service_role" | "shared_secret" | null;
  reason?: string;
};

export function constantTimeEqual(left: string, right: string): boolean {
  const encoder = new TextEncoder();
  const a = encoder.encode(left);
  const b = encoder.encode(right);
  let difference = a.length ^ b.length;
  for (let i = 0; i < Math.max(a.length, b.length); i++) {
    difference |= (a[i] ?? 0) ^ (b[i] ?? 0);
  }
  return difference === 0;
}

export function bearerCredential(request: Request): string | null {
  const value = request.headers.get("authorization")?.trim();
  if (!value || value.length > 8192) return null;
  const match = /^Bearer\s+(\S+)$/i.exec(value);
  return match?.[1] ?? null;
}

function record(value: unknown): Record<string, unknown> {
  return value !== null && typeof value === "object" && !Array.isArray(value)
    ? value as Record<string, unknown>
    : {};
}

function jwtParts(value: string): {
  header: Record<string, unknown>;
  claims: Record<string, unknown>;
} | null {
  try {
    const parts = value.split(".");
    if (
      parts.length !== 3 || parts.some((part) => !/^[A-Za-z0-9_-]+$/.test(part))
    ) {
      return null;
    }
    const decode = (part: string) => {
      const text = part.replace(/-/g, "+").replace(/_/g, "/");
      const bytes = Uint8Array.from(
        atob(text + "=".repeat((4 - text.length % 4) % 4)),
        (c) => c.charCodeAt(0),
      );
      return record(JSON.parse(new TextDecoder().decode(bytes)));
    };
    const header = decode(parts[0]);
    if (!["HS256", "ES256", "RS256"].includes(String(header.alg))) return null;
    return { header, claims: decode(parts[1]) };
  } catch {
    return null;
  }
}

function currentClaims(claims: Record<string, unknown>, now: number): boolean {
  return typeof claims.exp === "number" && Number.isFinite(claims.exp) &&
    claims.exp > now &&
    (claims.nbf === undefined ||
      typeof claims.nbf === "number" && Number.isFinite(claims.nbf) &&
        claims.nbf <= now) &&
    (claims.iat === undefined ||
      typeof claims.iat === "number" && Number.isFinite(claims.iat) &&
        claims.iat <= now + 30);
}

function audienceMatches(aud: unknown): boolean {
  return aud === "authenticated" ||
    Array.isArray(aud) && aud.length > 0 &&
      aud.every((a) => a === "authenticated");
}

/**
 * This is API-key authentication, NOT acceptance of arbitrary service-role
 * JWTs. Compare the complete credential with the trusted server key FIRST.
 * Equality authenticates all signed bytes of a legacy API key; decoded claims
 * alone never grant access. No JWT signing secret is needed or exported.
 */
function trustedApiKeyIsCurrent(
  key: string,
  url: string,
  now: number,
): boolean {
  if (key.startsWith("sb_secret_") && key.length >= 24) return true;
  const jwt = jwtParts(key);
  if (
    !jwt || !currentClaims(jwt.claims, now) ||
    jwt.claims.role !== "service_role"
  ) {
    return false;
  }
  const issuer = new URL("auth/v1", url.replace(/\/?$/, "/")).href.replace(
    /\/$/,
    "",
  );
  if (jwt.claims.iss !== "supabase" && jwt.claims.iss !== issuer) return false;
  // Legacy project API keys have no audience. If present it must match the
  // project's authenticated API audience, never a caller-selected audience.
  if (jwt.claims.aud !== undefined && !audienceMatches(jwt.claims.aud)) {
    return false;
  }
  const project = /^([a-z0-9]+)\.supabase\.co$/i.exec(new URL(url).hostname)
    ?.[1];
  if (project && jwt.claims.ref !== project) return false;
  return true;
}

export function authorizeServiceRequest(
  request: Request,
  config: {
    serviceRoleKey: string;
    supabaseUrl: string;
    sharedSecrets: Array<string | null | undefined>;
    nowSeconds?: number;
  },
): ServiceAuthorization {
  const bearer = bearerCredential(request);
  const candidates = [bearer, request.headers.get("apikey")?.trim()];
  const now = config.nowSeconds ?? Math.floor(Date.now() / 1000);
  if (
    config.serviceRoleKey &&
    candidates.some((candidate) =>
      candidate && constantTimeEqual(candidate, config.serviceRoleKey) &&
      trustedApiKeyIsCurrent(config.serviceRoleKey, config.supabaseUrl, now)
    )
  ) return { ok: true, mode: "service_role" };

  const supplied = [
    request.headers.get("x-notification-dispatch-secret")?.trim(),
    request.headers.get("x-process-notifications-secret")?.trim(),
    request.headers.get("x-driver-fcm-secret")?.trim(),
    bearer,
  ];
  for (const expected of config.sharedSecrets) {
    if (!expected) continue;
    // A public or user JWT accidentally put in a shared-secret setting must
    // not turn into an administrative credential.
    if (
      expected.startsWith("sb_publishable_") ||
      looksLikeJwtCredential(expected)
    ) continue;
    if (
      supplied.some((candidate) =>
        candidate && constantTimeEqual(candidate, expected)
      )
    ) {
      return { ok: true, mode: "shared_secret" };
    }
  }
  return { ok: false, mode: null, reason: "service authentication required" };
}

function looksLikeJwtCredential(value: string): boolean {
  const parts = value.split(".");
  if (parts.length !== 3) return false;
  try {
    const header = parts[0].replace(/-/g, "+").replace(/_/g, "/");
    const decoded = JSON.parse(atob(header + "=".repeat((4 - header.length % 4) % 4)));
    return typeof decoded?.alg === "string";
  } catch {
    return false;
  }
}

/** Call ONLY after Supabase Auth getUser has verified the JWT signature. */
export function verifiedUserClaimsMatch(
  token: string,
  verifiedUserId: string,
  supabaseUrl: string,
  nowSeconds = Math.floor(Date.now() / 1000),
): boolean {
  const jwt = jwtParts(token);
  if (!jwt || !currentClaims(jwt.claims, nowSeconds)) return false;
  const issuer = new URL("auth/v1", supabaseUrl.replace(/\/?$/, "/")).href
    .replace(/\/$/, "");
  return jwt.claims.iss === issuer && audienceMatches(jwt.claims.aud) &&
    jwt.claims.role === "authenticated" && jwt.claims.sub === verifiedUserId &&
    jwt.claims.is_anonymous !== true;
}

const knownStatuses = new Set([
  "UNREGISTERED",
  "INVALID_ARGUMENT",
  "SENDER_ID_MISMATCH",
  "THIRD_PARTY_AUTH_ERROR",
  "UNAUTHENTICATED",
  "PERMISSION_DENIED",
  "NOT_FOUND",
  "QUOTA_EXCEEDED",
  "RESOURCE_EXHAUSTED",
  "UNAVAILABLE",
  "INTERNAL",
  "DEADLINE_EXCEEDED",
  "ABORTED",
  "UNKNOWN",
]);

export function classifyFcmError(
  body: unknown,
  httpStatus = 0,
  retryAfter: string | null = null,
  nowMs = Date.now(),
): {
  invalidToken: boolean;
  retryable: boolean;
  message: string;
  retryAfterSeconds: number;
} {
  const error = record(record(body).error);
  const status = knownStatuses.has(String(error.status))
    ? String(error.status)
    : "UNKNOWN";
  const details = Array.isArray(error.details) ? error.details.map(record) : [];
  const fcmCodes = details.filter((d) =>
    d["@type"] === "type.googleapis.com/google.firebase.fcm.v1.FcmError"
  ).map((d) => String(d.errorCode)).filter((code) => knownStatuses.has(code));
  const authenticationFailure = httpStatus === 401 || httpStatus === 403;
  const badRequest = details.some((d) =>
    d["@type"] === "type.googleapis.com/google.rpc.BadRequest"
  );
  const code = authenticationFailure
    ? (fcmCodes.includes("SENDER_ID_MISMATCH")
      ? "SENDER_ID_MISMATCH"
      : fcmCodes.includes("THIRD_PARTY_AUTH_ERROR")
      ? "THIRD_PARTY_AUTH_ERROR"
      : httpStatus === 401 ? "UNAUTHENTICATED" : "PERMISSION_DENIED")
    : badRequest ? "INVALID_ARGUMENT" : fcmCodes[0] ?? status;
  // A transport status, untyped status string or provider message is not
  // registration evidence. Preserve the token when details conflict, including
  // BadRequest.fieldViolations: the payload has not been proven valid.
  const typedErrors = details.filter((d) =>
    d["@type"] === "type.googleapis.com/google.firebase.fcm.v1.FcmError"
  );
  const invalidToken = httpStatus === 404 && !badRequest &&
    ["NOT_FOUND", "UNREGISTERED"].includes(status) && typedErrors.length > 0 &&
    typedErrors.every((d) => d.errorCode === "UNREGISTERED");
  const permanent = invalidToken ||
    [
      "INVALID_ARGUMENT",
      "SENDER_ID_MISMATCH",
      "THIRD_PARTY_AUTH_ERROR",
      "UNAUTHENTICATED",
      "PERMISSION_DENIED",
      "NOT_FOUND",
    ].includes(code) ||
    badRequest || authenticationFailure;
  const retryable = !permanent && (
    [
      "QUOTA_EXCEEDED",
      "RESOURCE_EXHAUSTED",
      "UNAVAILABLE",
      "INTERNAL",
      "DEADLINE_EXCEEDED",
      "ABORTED",
    ].includes(code) ||
    httpStatus === 429 || httpStatus >= 500 && httpStatus <= 599
  );
  const parsedDelay = retryAfter && /^\d+$/.test(retryAfter.trim())
    ? Number(retryAfter)
    : retryAfter
    ? Math.ceil((Date.parse(retryAfter) - nowMs) / 1000)
    : 0;
  const quota = ["QUOTA_EXCEEDED", "RESOURCE_EXHAUSTED"].includes(code) ||
    httpStatus === 429;
  const retryAfterSeconds = retryable
    ? Math.min(
      86400,
      Math.max(quota ? 60 : 0, Number.isFinite(parsedDelay) ? parsedDelay : 0),
    )
    : 0;
  // Provider messages can echo registration tokens or OAuth credentials.
  // Persist only a bounded, allowlisted classification and numeric delay.
  return {
    invalidToken,
    retryable,
    retryAfterSeconds,
    message: `FCM:${code}${
      retryAfterSeconds ? `:retry_after=${retryAfterSeconds}` : ""
    }`,
  };
}

export function retryDelaySeconds(reason: string | null | undefined): number {
  const match = /^FCM:[A-Z_]+:retry_after=(\d+)$/.exec(reason ?? "");
  return match ? Math.min(86400, Number(match[1])) : 0;
}

/** Classify the result of an atomic guarded UPDATE ... RETURNING id.
 * Zero rows may mean rotation, owner/id change, deletion or prior invalidation.
 * Do not read the row again to guess the reason; never include token values.
 */
export function tokenInvalidationOutcome(result: {
  data: unknown;
  error: unknown;
}): { event: string; applied: boolean } {
  const applied = !result.error && (Array.isArray(result.data)
    ? result.data.length > 0
    : result.data !== null && result.data !== undefined);
  return {
    event: result.error
      ? "token_invalidation_failed"
      : applied ? "token_invalidated" : "stale_invalidation_attempt",
    applied,
  };
}

export function safeFcmResponse(
  body: unknown,
  httpStatus: number,
): Record<string, unknown> {
  const input = record(body);
  if (httpStatus >= 200 && httpStatus < 300) {
    return typeof input.name === "string" &&
        /^projects\/[A-Za-z0-9_-]+\/messages\/[A-Za-z0-9_%:.-]+$/.test(
          input.name,
        )
      ? { name: input.name }
      : {};
  }
  const classification = classifyFcmError(body, httpStatus);
  return { error: { message: classification.message } };
}

export function uniqueRegistrationTokens<T>(
  rows: T[],
  value: (row: T) => string,
): T[] {
  const seen = new Set<string>();
  return rows.filter((row) => {
    const token = value(row);
    if (!token.trim() || seen.has(token)) return false;
    seen.add(token);
    return true;
  });
}

export function redactNotificationDiagnostics(value: unknown): unknown {
  if (Array.isArray(value)) return value.map(redactNotificationDiagnostics);
  if (value && typeof value === "object") {
    return Object.fromEntries(
      Object.entries(value).map(([key, entry]) => [
        key,
        /^(?:token|fcm_token|access_token|refresh_token|authorization|apikey|private_key|assertion|password|secret|service_role_key)$/i
            .test(key)
          ? "[redacted]"
          : redactNotificationDiagnostics(entry),
      ]),
    );
  }
  if (typeof value === "string") {
    return value
      .replace(
        /eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+/g,
        "[redacted]",
      )
      .replace(/Bearer\s+\S+/gi, "Bearer [redacted]")
      .replace(/sb_(?:secret|publishable)_[A-Za-z0-9_-]+/g, "[redacted]");
  }
  return value;
}

export function safeDiagnosticError(_error: unknown): string {
  // Unknown database/network exceptions can contain headers, tokens, or SQL
  // values. Fixed diagnostics keep these out of logs and HTTP responses.
  return "notification_operation_failed";
}

/** Preserve the longest transient retry floor when several devices fail. */
export function preferredFcmFailure(
  previous: string | null,
  incoming: string | null,
): string | null {
  if (!incoming) return previous;
  if (!previous) return incoming;
  const transient = (value: string) =>
    /^FCM:(QUOTA_EXCEEDED|RESOURCE_EXHAUSTED|UNAVAILABLE|INTERNAL|DEADLINE_EXCEEDED|ABORTED|NETWORK_ERROR|UNKNOWN)(:|$)/
      .test(value);
  if (transient(previous) && !transient(incoming)) return previous;
  if (transient(incoming) && !transient(previous)) return incoming;
  return retryDelaySeconds(previous) > retryDelaySeconds(incoming)
    ? previous
    : incoming;
}
