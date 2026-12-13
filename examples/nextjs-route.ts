import { createHash, timingSafeEqual } from "node:crypto";
import { NextResponse } from "next/server";

// Without this, Next 14 treats a GET handler that never reads the request as
// static and serves the build-time answer forever.
export const dynamic = "force-dynamic";

// One hash, one field per Mac. A read is a single HGETALL and a write a single
// HSET whatever the number of machines — Upstash bills per command, so that
// matters more than the shape.
//
// "Online" is derived from each beat's age against the TTL the Mac sent with
// it, rather than from Redis expiry: the same entry then doubles as last-seen.
const KEY = "presence:devices";

// Beats from the original app carry no TTL; this is what they get.
const DEFAULT_TTL = 300;

// Bounds on a client-supplied TTL, so a bad config can neither flicker the
// site offline between beats nor pin it online for days after a crash.
const MIN_TTL = 30;
const MAX_TTL = 3600;

// Long enough that last-seen survives a proper holiday, short enough that a
// retired Mac eventually stops counting.
const RETAIN_MS = 90 * 24 * 60 * 60 * 1000;

// Every visitor tab polls this route and they all want the same answer. Two
// layers keep read spend flat however much traffic lands:
//
// - `s-maxage` lets a CDN (Vercel's included) answer most requests without
//   reaching the function at all;
// - the in-memory cache covers whatever gets through, per instance.
//
// It costs little in freshness: state changes reach the cache within 30s.
const CACHE_SECONDS = 30;
const CACHE_HEADERS = {
  "Cache-Control": `public, s-maxage=${CACHE_SECONDS}, stale-while-revalidate=${CACHE_SECONDS}`,
};

const REDIS_URL = process.env.UPSTASH_REDIS_REST_URL;
const REDIS_TOKEN = process.env.UPSTASH_REDIS_REST_TOKEN;

type Stored = {
  at: number;
  ttl: number;
  off?: true;
  afk?: boolean;
  app?: string | null;
  call?: boolean;
  focus?: boolean;
};

type Presence = {
  status: "online" | "idle" | "offline";
  app: string | null;
  /** Epoch ms of the last sighting, while offline. */
  lastSeen: number | null;
  /** Only present if the Mac reports calls. */
  call?: boolean;
  /** Only present if the Mac reports Focus. */
  focus?: boolean;
  /** Which Mac, if you've named them. */
  device: string | null;
};

const OFFLINE: Presence = { status: "offline", app: null, lastSeen: null, device: null };

async function redis(command: (string | number)[]) {
  if (!REDIS_URL || !REDIS_TOKEN) return null;

  const res = await fetch(REDIS_URL, {
    method: "POST",
    headers: {
      Authorization: `Bearer ${REDIS_TOKEN}`,
      "Content-Type": "application/json",
    },
    body: JSON.stringify(command),
    cache: "no-store",
  });

  if (!res.ok) return null;
  return (await res.json().catch(() => null))?.result ?? null;
}

/** Folds every Mac's latest beat into one answer for the site. */
function summarise(devices: Map<string, Stored>, now: number): Presence {
  let best: [string, Stored] | null = null;
  let lastSeen: number | null = null;

  for (const [name, beat] of devices) {
    if (now - beat.at > RETAIN_MS) continue;
    lastSeen = Math.max(lastSeen ?? 0, beat.at);

    const live = !beat.off && now - beat.at <= beat.ttl * 1000;
    if (!live) continue;

    // Active beats idle; between equals, the most recent wins.
    const rank = (b: Stored) => (b.afk ? 0 : 1);
    if (!best || rank(beat) > rank(best[1]) || (rank(beat) === rank(best[1]) && beat.at > best[1].at)) {
      best = [name, beat];
    }
  }

  if (!best) {
    // Send the raw epoch, not a formatted string: the client renders it in
    // the visitor's own clock and it stays correct as their tab ages.
    return { ...OFFLINE, lastSeen };
  }

  const [name, beat] = best;
  return {
    status: beat.afk ? "idle" : "online",
    // Don't claim an app while away; it's whatever was open when I left.
    app: beat.afk ? null : (beat.app ?? null),
    lastSeen: null,
    ...(beat.call !== undefined && { call: beat.call }),
    ...(beat.focus !== undefined && { focus: beat.focus }),
    device: name === "default" ? null : name,
  };
}

let cached: { body: Presence; expiresAt: number } | null = null;

export async function GET() {
  if (cached && Date.now() < cached.expiresAt) {
    return NextResponse.json(cached.body, { headers: CACHE_HEADERS });
  }

  let body = OFFLINE;

  try {
    // Upstash returns HGETALL as a flat [field, value, field, value…] list.
    const flat = await redis(["HGETALL", KEY]);
    if (Array.isArray(flat)) {
      const devices = new Map<string, Stored>();
      for (let i = 0; i + 1 < flat.length; i += 2) {
        try {
          devices.set(String(flat[i]), JSON.parse(flat[i + 1]) as Stored);
        } catch {
          // One corrupt entry shouldn't hide the others.
        }
      }
      body = summarise(devices, Date.now());
    }
  } catch {
    // A failed read should render nothing, not send the client into an
    // error-retry loop.
  }

  cached = { body, expiresAt: Date.now() + CACHE_SECONDS * 1000 };
  return NextResponse.json(body, { headers: CACHE_HEADERS });
}

/**
 * Constant-time comparison. A plain `!==` returns as soon as a character
 * differs, which in principle lets an attacker recover the secret one
 * character at a time from response timings. Hashing first makes both sides
 * the same length, which `timingSafeEqual` requires.
 */
function authorised(header: string | null): boolean {
  const secret = process.env.PRESENCE_SECRET;
  if (!secret || !header) return false;
  const digest = (s: string) => createHash("sha256").update(s).digest();
  return timingSafeEqual(digest(header), digest(`Bearer ${secret}`));
}

/**
 * Whatever goes in here ends up on a public page. Strip control characters
 * (including bidi overrides, which can visually reorder surrounding text) and
 * cap the length.
 */
function clean(value: unknown, max: number): string | null {
  if (typeof value !== "string") return null;
  const text = value
    .replace(/[\u0000-\u001f\u007f-\u009f‎‏‪-‮⁦-⁩]/g, "")
    .trim()
    .slice(0, max);
  return text || null;
}

export async function POST(request: Request) {
  if (!authorised(request.headers.get("authorization"))) {
    return NextResponse.json({ ok: false }, { status: 401 });
  }

  const beat = (await request.json().catch(() => null)) as Record<string, unknown> | null;
  if (!beat || typeof beat !== "object") {
    return NextResponse.json({ ok: false }, { status: 400 });
  }

  const device = clean(beat.device, 32) ?? "default";
  const ttl = Math.min(Math.max(Number(beat.ttl) || DEFAULT_TTL, MIN_TTL), MAX_TTL);

  // Every beat is a sighting, including the one on the way to sleep or quit —
  // last-seen should read as the moment I stopped, not a TTL before it. The
  // explicit `off` is what makes quitting show up immediately.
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

  await redis(["HSET", KEY, device, JSON.stringify(stored)]);

  cached = null;

  return NextResponse.json({ ok: true });
}
