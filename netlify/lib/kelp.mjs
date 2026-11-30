// Shared helpers for the Kelp Netlify functions.
import { createClient } from "@supabase/supabase-js";
import { createHmac, randomBytes } from "node:crypto";

export const MIN_PW = 6;
export const json = (o, status = 200) =>
  new Response(JSON.stringify(o), { status, headers: { "content-type": "application/json", "cache-control": "no-store" } });

export function getEnv() {
  const url = process.env.SUPABASE_URL;
  const key = process.env.SUPABASE_SECRET_KEY || process.env.SUPABASE_SERVICE_ROLE_KEY;
  const sec = process.env.KELP_LOGIN_SECRET;
  const domain = (process.env.KELP_EMAIL_DOMAIN || "kelp.local").replace(/^@/, "");
  if (!url || !key || !sec || sec.length < 16) return null;
  return { url, key, sec, domain };
}

export const adminClient = (E) =>
  createClient(E.url, E.key, { auth: { persistSession: false, autoRefreshToken: false } });

// Passwords are never stored. We keep a keyed fingerprint (to find who a password
// belongs to and keep passwords unique) and give Supabase Auth a long derived password.
const hmac = (sec, s) => createHmac("sha256", sec).update(s).digest("hex");
export const codeHash = (E, pw) => hmac(E.sec, "code:" + pw);
export const authPassword = (E, pw) => hmac(E.sec, "auth:" + pw);
export const cleanPw = (p) => String(p == null ? "" : p).trim();

export async function passwordTaken(sb, E, pw, exceptId) {
  const { data } = await sb.from("profiles").select("id").eq("code_hash", codeHash(E, pw)).maybeSingle();
  return !!(data && data.id !== exceptId);
}

export async function createAccount(sb, E, { label, role, staff_key, password }) {
  const username = "u" + randomBytes(6).toString("hex");
  const { data, error } = await sb.auth.admin.createUser({
    email: `${username}@${E.domain}`, password: authPassword(E, password), email_confirm: true,
  });
  if (error) throw new Error(error.message);
  const { error: pErr } = await sb.from("profiles").insert({
    id: data.user.id, username, label: label || null, role, staff_key: staff_key || null, code_hash: codeHash(E, password),
  });
  if (pErr) { await sb.auth.admin.deleteUser(data.user.id); throw new Error(pErr.message); }
  return { id: data.user.id, username };
}

export async function setPassword(sb, E, id, password) {
  const { error } = await sb.auth.admin.updateUserById(id, { password: authPassword(E, password) });
  if (error) throw new Error(error.message);
  const { error: pErr } = await sb.from("profiles").update({ code_hash: codeHash(E, password) }).eq("id", id);
  if (pErr) throw new Error(pErr.message);
}
