// POST (signed in) → { url } of the Paddle customer portal, to manage or cancel Pro.
import { paddle } from "../_shared/paddle.ts";
import { admin, callingUser, cors, json } from "../_shared/supabase.ts";

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: cors });
  const user = await callingUser(req);
  if (!user) return json({ error: "Sign in first." }, 401);
  const { data: sub } = await admin().from("subscriptions")
    .select("paddle_customer_id, paddle_subscription_id").eq("user_id", user.id).maybeSingle();
  if (!sub?.paddle_customer_id) return json({ error: "No Pro subscription on this account." }, 404);
  try {
    const session = await paddle(`/customers/${sub.paddle_customer_id}/portal-sessions`, {
      method: "POST",
      body: sub.paddle_subscription_id ? { subscription_ids: [sub.paddle_subscription_id] } : {},
    });
    return json({ url: session?.data?.urls?.general?.overview });
  } catch (e) {
    return json({ error: String(e) }, 502);
  }
});
