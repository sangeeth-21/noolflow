// Read-through cache on Workers KV (globally replicated, edge-local reads).
export async function cached<T>(
  kv: KVNamespace,
  key: string,
  ttlSeconds: number,
  loader: () => Promise<T | null>,
): Promise<T | null> {
  const hit = await kv.get<T>(key, { type: "json", cacheTtl: Math.max(30, ttlSeconds) });
  if (hit !== null) return hit;
  const fresh = await loader();
  if (fresh !== null) await kv.put(key, JSON.stringify(fresh), { expirationTtl: Math.max(60, ttlSeconds) });
  return fresh;
}

export const userCacheKey = (id: string) => `user:${id}`;
export const revokedSessionKey = (sid: string) => `revoked-session:${sid}`;
export const latestReleaseKey = (platform: string) => `release:latest:${platform}`;

/**
 * Mark sessions as revoked so their still-unexpired access tokens stop working
 * immediately (kept until those tokens would have expired anyway).
 */
export async function revokeSessions(env: Env, sids: string[]) {
  const ttl = Math.max(60, Number(env.ACCESS_TOKEN_TTL) || 900);
  await Promise.all(sids.map((sid) => env.CACHE.put(revokedSessionKey(sid), "1", { expirationTtl: ttl })));
}
