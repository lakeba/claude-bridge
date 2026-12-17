import { assert, assertFalse } from "jsr:@std/assert@1";
import { verifyPaddleSignature } from "./paddle.ts";

async function sign(body: string, ts: number, secret: string) {
  const key = await crypto.subtle.importKey("raw", new TextEncoder().encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const sig = await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(`${ts}:${body}`));
  return `ts=${ts};h1=${[...new Uint8Array(sig)].map((b) => b.toString(16).padStart(2, "0")).join("")}`;
}

Deno.test("accepts a valid Paddle signature", async () => {
  const ts = Math.floor(Date.now() / 1000);
  assert(await verifyPaddleSignature('{"a":1}', await sign('{"a":1}', ts, "s3cret"), "s3cret"));
});

Deno.test("rejects a tampered body, a wrong secret and an old timestamp", async () => {
  const ts = Math.floor(Date.now() / 1000);
  const header = await sign('{"a":1}', ts, "s3cret");
  assertFalse(await verifyPaddleSignature('{"a":2}', header, "s3cret"));
  assertFalse(await verifyPaddleSignature('{"a":1}', header, "other"));
  assertFalse(await verifyPaddleSignature('{"a":1}', await sign('{"a":1}', ts - 3600, "s3cret"), "s3cret"));
  assertFalse(await verifyPaddleSignature('{"a":1}', null, "s3cret"));
});
