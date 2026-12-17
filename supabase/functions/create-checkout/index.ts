// POST (signed in) → { url } of a Paddle checkout for Pro, tied to the user's account.
import { paddle } from "../_shared/paddle.ts";
import { callingUser, cors, json } from "../_shared/supabase.ts";

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: cors });
  const user = await callingUser(req);
  if (!user) return json({ error: "Sign in first." }, 401);
  try {
    const tx = await paddle("/transactions", {
      method: "POST",
      body: {
        items: [{ price_id: Deno.env.get("PADDLE_PRO_PRICE_ID"), quantity: 1 }],
        // Paddle copies custom_data to the subscription, which is how the webhook finds the user.
        custom_data: { user_id: user.id },
        ...(user.email ? { customer: { email: user.email } } : {}),
      },
    });
    const url = tx?.data?.checkout?.url;
    if (!url) return json({ error: "Paddle returned no checkout URL. Set a default payment link in Paddle." }, 502);
    return json({ url });
  } catch (e) {
    return json({ error: String(e) }, 502);
  }
});
