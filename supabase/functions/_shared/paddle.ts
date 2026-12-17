// Paddle Billing API helpers shared by the edge functions.
const ENV = Deno.env.get("PADDLE_ENV") ?? "sandbox";
export const PADDLE_API = ENV === "production" ? "https://api.paddle.com" : "https://sandbox-api.paddle.com";

export async function paddle(path: string, init: { method?: string; body?: unknown } = {}) {
  const res = await fetch(`${PADDLE_API}${path}`, {
    method: init.method ?? "GET",
    headers: {
      "Authorization": `Bearer ${Deno.env.get("PADDLE_API_KEY")}`,
      "Content-Type": "application/json",
    },
    body: init.body ? JSON.stringify(init.body) : undefined,
  });
  const json = await res.json().catch(() => ({}));
  if (!res.ok) throw new Error(`Paddle ${path}: ${res.status} ${JSON.stringify(json?.error ?? json)}`);
  return json;
}

const hex = (buf: ArrayBuffer) => [...new Uint8Array(buf)].map((b) => b.toString(16).padStart(2, "0")).join("");

/** Checks a `Paddle-Signature: ts=…;h1=…` header (HMAC-SHA256 of "ts:body"), within 5 minutes. */
export async function verifyPaddleSignature(rawBody: string, header: string | null, secret: string, now = Date.now()) {
  if (!header) return false;
  const parts = Object.fromEntries(header.split(";").map((p) => p.split("=") as [string, string]));
  const ts = Number(parts.ts);
  if (!ts || !parts.h1 || Math.abs(now / 1000 - ts) > 300) return false;
  const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const expected = hex(await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(`${parts.ts}:${rawBody}`)));
  if (expected.length !== parts.h1.length) return false;
  let diff = 0;
  for (let i = 0; i < expected.length; i++) diff |= expected.charCodeAt(i) ^ parts.h1.charCodeAt(i);
  return diff === 0;
}
