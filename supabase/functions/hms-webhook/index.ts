// 100ms webhook (dashboard > Developer > Webhooks). No user JWT: 100ms sends
// the header we configure there, `x-hms-webhook-secret: <HMS_WEBHOOK_SECRET>`.
// room.end.success -> class ended (if the teacher's End class didn't already)
// peer.leave.success -> left_at on the attendance row (user_id is our user id)
import { json, options, safeEqual } from "../_shared/auth.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";
import { interpretWebhook } from "../_shared/hms.ts";

Deno.serve(async (req) => {
  const preflight = options(req); if (preflight) return preflight;
  if (req.method !== "POST") return json({ error: "Use POST" }, 405);
  const secret = Deno.env.get("HMS_WEBHOOK_SECRET") ?? "";
  if (!secret || !safeEqual(req.headers.get("x-hms-webhook-secret") ?? "", secret)) return json({ error: "Authentication required" }, 403);

  let event = null;
  try { event = await req.json(); } catch { return json({ error: "Bad JSON" }, 400); }
  const action = interpretWebhook(event);
  if (action.kind === "ignore") return json({ ok: true, ignored: true });

  const admin = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);
  const { data: session } = await admin.from("live_sessions").select("id, status").eq("meeting_id", action.roomId).maybeSingle();
  if (!session) return json({ ok: true, ignored: "unknown room" });
  const now = new Date().toISOString();

  if (action.kind === "room-closed" && session.status === "live") {
    await admin.from("live_sessions").update({ status: "ended", actual_end: action.at ?? now, updated_at: now }).eq("id", session.id);
    await admin.from("session_participants").update({ left_at: action.at ?? now }).eq("session_id", session.id).is("left_at", null);
  } else if (action.kind === "peer-left") {
    await admin.from("session_participants").update({ left_at: action.at ?? now }).eq("session_id", session.id).eq("user_id", action.userId).is("left_at", null);
  }
  return json({ ok: true });
});
