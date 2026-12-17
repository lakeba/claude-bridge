// Paddle → Supabase: keeps public.subscriptions in step with Paddle. Configure in Paddle:
// Developer tools → Notifications → URL https://<project>.supabase.co/functions/v1/paddle-webhook,
// events subscription.* ; put its secret key in PADDLE_WEBHOOK_SECRET.
import { verifyPaddleSignature } from "../_shared/paddle.ts";
import { admin, json } from "../_shared/supabase.ts";

Deno.serve(async (req) => {
  const raw = await req.text();
  const ok = await verifyPaddleSignature(raw, req.headers.get("Paddle-Signature"), Deno.env.get("PADDLE_WEBHOOK_SECRET") ?? "");
  if (!ok) return json({ error: "bad signature" }, 401);

  const event = JSON.parse(raw);
  const db = admin();
  // Each delivery is applied once.
  const { error: dup } = await db.from("paddle_events").insert({ event_id: event.event_id, event_type: event.event_type });
  if (dup) return json({ ok: true, duplicate: true });

  if (String(event.event_type).startsWith("subscription.")) {
    const s = event.data;
    const userId = s?.custom_data?.user_id;
    if (!userId) return json({ ok: true, ignored: "no user_id in custom_data" });
    const { error } = await db.from("subscriptions").upsert({
      user_id: userId,
      status: s.status,
      plan: "pro",
      current_period_end: s.current_billing_period?.ends_at ?? null,
      paddle_customer_id: s.customer_id,
      paddle_subscription_id: s.id,
      updated_at: new Date().toISOString(),
    });
    if (error) {
      await db.from("paddle_events").delete().eq("event_id", event.event_id); // let Paddle retry
      return json({ error: error.message }, 500);
    }
  }
  return json({ ok: true });
});
