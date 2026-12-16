// Supabase Edge Function "push": verschickt Benachrichtigungen an die Geräte deines Partners.
// Einstellungen der Funktion: "Verify JWT" AUS (die App nutzt den neuen Publishable key).
import webpush from "npm:web-push@3.6.7";
import { createClient } from "npm:@supabase/supabase-js@2";

const sb = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!, {
  auth: { persistSession: false },
});
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-push-secret",
  "Access-Control-Allow-Methods": "GET, POST, OPTIONS",
};
const json = (o: unknown, status = 200) =>
  new Response(JSON.stringify(o), { status, headers: { ...cors, "Content-Type": "application/json" } });

async function getCfg(k: string): Promise<string | null> {
  const { data } = await sb.from("push_config").select("v").eq("k", k).maybeSingle();
  return data?.v ?? null;
}

// VAPID-Schlüssel werden beim ersten Aufruf erzeugt und in push_config gespeichert.
async function vapid() {
  let pub = await getCfg("vapid_public"), priv = await getCfg("vapid_private");
  if (!pub || !priv) {
    const k = webpush.generateVAPIDKeys();
    await sb.from("push_config").upsert([{ k: "vapid_public", v: k.publicKey }, { k: "vapid_private", v: k.privateKey }], { onConflict: "k", ignoreDuplicates: true });
    pub = await getCfg("vapid_public"); priv = await getCfg("vapid_private");
  }
  return { pub: pub!, priv: priv! };
}

async function send(userIds: string[], payload: Record<string, unknown>) {
  if (!userIds.length) return { sent: 0, removed: 0 };
  const { data: subs } = await sb.from("push_subs").select("id,sub").in("user_id", userIds);
  if (!subs?.length) return { sent: 0, removed: 0 };
  const { pub, priv } = await vapid();
  webpush.setVapidDetails("https://dom15819.github.io/side-quests/", pub, priv);
  let sent = 0; const dead: string[] = [];
  await Promise.all(subs.map(async (s) => {
    try { await webpush.sendNotification(s.sub, JSON.stringify(payload), { TTL: 86400, urgency: "high" }); sent++; }
    catch (e) { const c = (e as { statusCode?: number }).statusCode; if (c === 404 || c === 410) dead.push(s.id); else console.error("push", c, String(e)); }
  }));
  if (dead.length) await sb.from("push_subs").delete().in("id", dead);
  return { sent, removed: dead.length };
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response(null, { headers: cors });
  try {
    if (req.method === "GET") return json({ key: (await vapid()).pub });

    const body = await req.json().catch(() => ({}));

    // Test aus der App: nur an die eigenen Geräte des angemeldeten Nutzers
    if (body.test) {
      const token = (req.headers.get("authorization") || "").replace(/^Bearer /i, "");
      const { data: { user } } = await sb.auth.getUser(token);
      if (!user) return json({ error: "not signed in" }, 401);
      return json(await send([user.id], { title: "Side Quests", body: "Test: Benachrichtigungen funktionieren.", tag: "sq-test" }));
    }

    // Anstoß durch die Datenbank (Trigger auf activity)
    const secret = await getCfg("hook_secret");
    if (!secret || req.headers.get("x-push-secret") !== secret) return json({ error: "forbidden" }, 403);
    const r = body.record;
    if (!r?.couple_id || !r?.text) return json({ error: "bad request" }, 400);
    if (/nimmt sich|als Belohnung an|takes on|as a reward/.test(r.text)) return json({ skipped: "solo" });   // Solo-Einträge betreffen nur den Absender
    const { data: members } = await sb.from("members").select("user_id").eq("couple_id", r.couple_id);
    const ids = (members ?? []).map((m) => m.user_id).filter((id) => id !== r.actor);
    return json(await send(ids, { title: "Side Quests", body: r.text, tag: "sq-" + r.id }));
  } catch (e) {
    console.error(e);
    return json({ error: String(e) }, 500);
  }
});
