// Presence endpoint for Cloudflare Workers.
//
// State lives in a single Durable Object rather than KV. KV's free tier allows
// 1,000 writes a day and a 60s heartbeat needs 1,440; a Durable Object has no
// such cap worth worrying about and is strongly consistent besides.
//
// Same API as examples/nextjs-route.ts:
//   POST  bearer-authenticated beat from the Mac
//   GET   public { status, app, lastSeen, call?, focus?, device }

import { DurableObject } from "cloudflare:workers";

interface Env {
  PRESENCE: DurableObjectNamespace<Presence>;
  PRESENCE_SECRET: string;
}

type Stored = {
  at: number;
  ttl: number;
  off?: true;
  afk?: boolean;
  app?: string | null;
  call?: boolean;
  focus?: boolean;
};

type Summary = {
  status: "online" | "idle" | "offline";
  app: string | null;
  lastSeen: number | null;
  call?: boolean;
  focus?: boolean;
  device: string | null;
};

const DEFAULT_TTL = 300;
const MIN_TTL = 30;
const MAX_TTL = 3600;
const RETAIN_MS = 90 * 24 * 60 * 60 * 1000;

// Every Durable Object request counts towards the free plan's daily limit, so
// visitor reads are cached at the edge (custom domains only; workers.dev
// skips the cache) and in the isolate.
const CACHE_SECONDS = 30;
const CACHE_CONTROL = `public, s-maxage=${CACHE_SECONDS}, stale-while-revalidate=${CACHE_SECONDS}`;

export class Presence extends DurableObject<Env> {
  async record(device: string, beat: Stored): Promise<void> {
    await this.ctx.storage.put(`device:${device}`, beat);
  }

  async summary(): Promise<Summary> {
    const devices = await this.ctx.storage.list<Stored>({ prefix: "device:" });
    return summarise(devices, Date.now());
  }
}

function summarise(devices: Map<string, Stored>, now: number): Summary {
  let best: [string, Stored] | null = null;
  let lastSeen: number | null = null;
  const rank = (b: Stored) => (b.afk ? 0 : 1);

  for (const [key, beat] of devices) {
    if (now - beat.at > RETAIN_MS) continue;
    lastSeen = Math.max(lastSeen ?? 0, beat.at);
    if (beat.off || now - beat.at > beat.ttl * 1000) continue;
    if (!best || rank(beat) > rank(best[1]) || (rank(beat) === rank(best[1]) && beat.at > best[1].at)) {
      best = [key.slice("device:".length), beat];
    }
  }

  if (!best) return { status: "offline", app: null, lastSeen, device: null };

  const [name, beat] = best;
  return {
    status: beat.afk ? "idle" : "online",
    app: beat.afk ? null : (beat.app ?? null),
    lastSeen: null,
    ...(beat.call !== undefined && { call: beat.call }),
    ...(beat.focus !== undefined && { focus: beat.focus }),
    device: name === "default" ? null : name,
  };
}

async function authorised(header: string | null, secret: string | undefined): Promise<boolean> {
  if (!secret || !header) return false;
  const encoder = new TextEncoder();
  const digest = (s: string) => crypto.subtle.digest("SHA-256", encoder.encode(s));
  const [a, b] = await Promise.all([digest(header), digest(`Bearer ${secret}`)]);
  return crypto.subtle.timingSafeEqual(a, b);
}

function clean(value: unknown, max: number): string | null {
  if (typeof value !== "string") return null;
  const text = value
    .replace(/[\u0000-\u001f\u007f-\u009f‎‏‪-‮⁦-⁩]/g, "")
    .trim()
    .slice(0, max);
  return text || null;
}

let cached: { body: Summary; expiresAt: number } | null = null;

export default {
  async fetch(request, env, ctx): Promise<Response> {
    const stub = env.PRESENCE.get(env.PRESENCE.idFromName("presence"));

    if (request.method === "GET") {
      const edge = caches.default;
      const hit = await edge.match(request);
      if (hit) return hit;

      if (!cached || Date.now() >= cached.expiresAt) {
        cached = { body: await stub.summary(), expiresAt: Date.now() + CACHE_SECONDS * 1000 };
      }
      const response = Response.json(cached.body, {
        headers: { "Cache-Control": CACHE_CONTROL, "Access-Control-Allow-Origin": "*" },
      });
      ctx.waitUntil(edge.put(request, response.clone()));
      return response;
    }

    if (request.method === "POST") {
      if (!(await authorised(request.headers.get("authorization"), env.PRESENCE_SECRET))) {
        return Response.json({ ok: false }, { status: 401 });
      }

      const beat = (await request.json().catch(() => null)) as Record<string, unknown> | null;
      if (!beat || typeof beat !== "object") return Response.json({ ok: false }, { status: 400 });

      const device = clean(beat.device, 32) ?? "default";
      const ttl = Math.min(Math.max(Number(beat.ttl) || DEFAULT_TTL, MIN_TTL), MAX_TTL);
      const stored: Stored = beat.offline
        ? { at: Date.now(), ttl, off: true }
        : {
            at: Date.now(),
            ttl,
            afk: !!beat.afk,
            app: clean(beat.app, 64),
            ...(typeof beat.call === "boolean" && { call: beat.call }),
            ...(typeof beat.focus === "boolean" && { focus: beat.focus }),
          };

      await stub.record(device, stored);
      cached = null;
      return Response.json({ ok: true });
    }

    return new Response("Method not allowed", { status: 405, headers: { Allow: "GET, POST" } });
  },
} satisfies ExportedHandler<Env>;
