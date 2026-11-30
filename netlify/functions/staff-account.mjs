// Kelp — set, change and remove passwords. Admin only, except "change_own".
import { json, getEnv, adminClient, cleanPw, MIN_PW, passwordTaken, createAccount, setPassword } from "../lib/kelp.mjs";

const ROLES = ["admin", "supervisor", "staff"];

export default async (req) => {
  if (req.method !== "POST") return json({ error: "method_not_allowed" }, 405);
  const E = getEnv();
  if (!E) return json({ error: "server_not_configured" }, 500);
  const sb = adminClient(E);

  const token = (req.headers.get("authorization") || "").replace(/^Bearer\s+/i, "");
  if (!token) return json({ error: "not_logged_in" }, 401);
  const { data: who, error: whoErr } = await sb.auth.getUser(token);
  if (whoErr || !who?.user) return json({ error: "not_logged_in" }, 401);
  const { data: me } = await sb.from("profiles").select("id, role").eq("id", who.user.id).maybeSingle();
  if (!me) return json({ error: "not_logged_in" }, 401);

  let body;
  try { body = await req.json(); } catch { return json({ error: "bad_request" }, 400); }
  const password = cleanPw(body.password);
  if (password && (password.length < MIN_PW || password.length > 72)) return json({ error: "short" }, 400);

  try {
    if (body.op === "change_own") {
      if (!password) return json({ error: "short" }, 400);
      if (await passwordTaken(sb, E, password, me.id)) return json({ error: "password_taken" }, 409);
      await setPassword(sb, E, me.id, password);
      return json({ ok: true });
    }

    if (me.role !== "admin") return json({ error: "not_admin" }, 403);

    const findExisting = async () => {
      if (body.id) return (await sb.from("profiles").select("*").eq("id", body.id).maybeSingle()).data;
      if (body.staff_key) return (await sb.from("profiles").select("*").eq("staff_key", body.staff_key).maybeSingle()).data;
      return null;
    };

    if (body.op === "delete") {
      const ex = await findExisting();
      if (!ex) return json({ ok: true });
      if (ex.id === me.id) return json({ error: "self" }, 400);
      const { error } = await sb.auth.admin.deleteUser(ex.id); // profile row goes with it
      if (error) return json({ error: error.message }, 400);
      return json({ ok: true });
    }

    if (body.op !== "upsert") return json({ error: "bad_op" }, 400);
    const role = ROLES.includes(body.role) ? body.role : "staff";
    const staff_key = role === "admin" ? null : body.staff_key || null;
    const label = String(body.label || "").trim().slice(0, 40) || null;
    if (role !== "admin" && !staff_key) return json({ error: "bad_request" }, 400);
    if (staff_key) {
      const { data: s } = await sb.from("staff").select("key").eq("key", staff_key).maybeSingle();
      if (!s) return json({ error: "no_such_staff" }, 400);
    }

    const ex = role === "admin" && !body.id ? null : await findExisting();
    if (password && (await passwordTaken(sb, E, password, ex && ex.id))) return json({ error: "password_taken" }, 409);

    if (ex) {
      if (ex.id === me.id && role !== "admin") return json({ error: "self" }, 400);
      if (password) await setPassword(sb, E, ex.id, password);
      const { error } = await sb.from("profiles").update({ role, staff_key, label: label || ex.label }).eq("id", ex.id);
      if (error) return json({ error: error.message }, 400);
      return json({ ok: true });
    }
    if (!password) return json({ error: "password_required" }, 400);
    await createAccount(sb, E, { label, role, staff_key, password });
    return json({ ok: true });
  } catch (e) {
    return json({ error: e.message || "failed" }, 500);
  }
};
