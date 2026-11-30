// Kelp — password-only login. Finds who the password belongs to and signs them in.
// After 10 wrong tries from one connection it locks for 15 minutes.
import { json, getEnv, adminClient, codeHash, authPassword, cleanPw, createAccount } from "../lib/kelp.mjs";

export default async (req, context) => {
  if (req.method !== "POST") return json({ error: "method_not_allowed" }, 405);
  const E = getEnv();
  if (!E) return json({ error: "server_not_configured" }, 500);
  let body;
  try { body = await req.json(); } catch { return json({ error: "bad_request" }, 400); }
  const pw = cleanPw(body.password);
  if (!pw || pw.length > 72) return json({ error: "bad" }, 401);

  const sb = adminClient(E);
  const ip = (context && context.ip) || req.headers.get("x-nf-client-connection-ip") || req.headers.get("x-forwarded-for") || "unknown";
  const since = new Date(Date.now() - 15 * 60 * 1000).toISOString();
  const { count } = await sb.from("login_fails").select("ip", { count: "exact", head: true }).eq("ip", ip).gte("at", since);
  if ((count || 0) >= 10) return json({ error: "locked" }, 429);

  let { data: p } = await sb.from("profiles").select("id, username").eq("code_hash", codeHash(E, pw)).maybeSingle();

  // First ever login: create the admin from KELP_FIRST_ADMIN_PASSWORD (only while no admin exists).
  if (!p) {
    const first = cleanPw(process.env.KELP_FIRST_ADMIN_PASSWORD);
    if (first && pw === first) {
      const { count: admins } = await sb.from("profiles").select("id", { count: "exact", head: true }).eq("role", "admin");
      if (!admins) {
        try { p = await createAccount(sb, E, { label: "Admin", role: "admin", staff_key: null, password: pw }); }
        catch (e) { return json({ error: e.message }, 500); }
      }
    }
  }

  if (!p) {
    await sb.from("login_fails").insert({ ip });
    await sb.from("login_fails").delete().lt("at", new Date(Date.now() - 86400000).toISOString());
    return json({ error: "bad" }, 401);
  }

  const { data, error } = await sb.auth.signInWithPassword({ email: `${p.username}@${E.domain}`, password: authPassword(E, pw) });
  if (error || !data.session) return json({ error: "bad" }, 401);
  await sb.from("login_fails").delete().eq("ip", ip);
  return json({ access_token: data.session.access_token, refresh_token: data.session.refresh_token });
};
