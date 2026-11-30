# Kelp – setup guide

Kelp runs in two modes:
- **Demo mode** (works right now): open `index.html` and log in with the password `admin123`. Data stays on that one device.
- **Live mode**: every phone shares the same data. **Supabase** holds the data, **Netlify** puts the app online, and **GitHub** stores the code. All three are free. Setup takes about 20 minutes.

Do the steps in this order.

---

## Step 1 – Supabase (the database)

1. Go to **supabase.com**, sign up, and click **New project**.
   - Name: `kelp` · Region: **South Asia (Mumbai)**
   - Database password: click *Generate*, then save it somewhere safe.
   - Wait about 2 minutes while the project is created.
2. **Turn off sign-ups.** Go to **Authentication → Sign In / Providers**, switch **off** "Allow new users to sign up", and click **Save**. Leave **Email** switched on.
3. **Create the database.** Go to **SQL Editor → New query**. Open `supabase/schema.sql` from this folder, copy all of it, paste it in, and click **Run**.
   You should see: `Kelp database is ready | 11`.
4. **Copy three values** from **Project Settings → API Keys** (keep this tab open):
   - **Project URL**, e.g. `https://abcd1234.supabase.co`. It's also shown on the project's home page.
   - **Publishable key** (`sb_publishable_…`). This one is safe to put in the app.
   - **Secret key** (`sb_secret_…`). Click *Reveal*. **Never put this in any file.** It goes only into Netlify in Step 4.
   - If your project shows "anon" and "service_role" keys instead, use anon as the publishable key and service_role as the secret key.

## Step 2 – Put two values into the app

Open `config.js` in Notepad (Windows) or TextEdit (Mac) and replace the two placeholders:

```js
supabaseUrl: "https://abcd1234.supabase.co",
supabaseKey: "sb_publishable_xxxxxxxxxxxx"
```

Save the file.

## Step 3 – GitHub (stores the code)

1. Go to **github.com**, sign up or log in, then click **+ → New repository**.
   Name: `kelp` · choose **Private** · click **Create repository**.
2. On the new empty page, click the link **"uploading an existing file"**.
3. Open the `kelp` folder on your computer, select **everything inside it**, and drag it onto the GitHub page. That's:
   `index.html`, `config.js`, `netlify.toml`, `package.json`, `README.md`, `.gitignore`, and the **folders** `netlify` and `supabase`.
   Use Chrome or Edge so the folders upload too. On a Mac, press Cmd+Shift+. in Finder to see `.gitignore`. It's fine if it's skipped.
4. Click **Commit changes**.
5. **Check:** the repo should show `netlify/functions/login.mjs`, `netlify/functions/staff-account.mjs` and `netlify/lib/kelp.mjs`. If they're missing, the folders didn't upload. Drag the `netlify` folder in again by itself.

## Step 4 – Netlify (puts the app online)

1. Go to **netlify.com** and click **Sign up with GitHub**.
2. Click **Add new project → Import an existing project → GitHub**, allow access, and pick **kelp**.
3. Leave all the build settings as they are.
4. Click **Add environment variables** (it may be under "Advanced") and add these four:

   | Key | Value |
   |---|---|
   | `SUPABASE_URL` | your Project URL from Step 1.4 |
   | `SUPABASE_SECRET_KEY` | your **secret** key from Step 1.4 |
   | `KELP_LOGIN_SECRET` | any long random sentence, at least 16 characters, e.g. `blue mango kite river 7731 lamp`. **Never change it later.** Changing it would stop every password from working. |
   | `KELP_FIRST_ADMIN_PASSWORD` | the password **you** will use to log in as admin the first time |

5. Click **Deploy kelp**. After about a minute you get a link like `random-name-123.netlify.app`.
6. If you added the variables after the first deploy, go to **Deploys → Trigger deploy → Deploy project** so they take effect.
7. Optional: give it a nicer name under **Project configuration → Change project name**, e.g. `pitti-kelp`.

## Step 5 – First login and adding everyone

1. Open your Netlify link and type your `KELP_FIRST_ADMIN_PASSWORD`. Kelp creates your admin account and logs you in.
2. Go to **Staff → Edit** for each person. Type a **password** for them, pick **Staff** or **Supervisor**, and press **Save login**.
   - **Every password must be different.** Kelp works out who is logging in from the password alone. It tells you if one is already taken.
   - Use at least 6 characters, and avoid easy ones like `123456`. Something like `babitha42` is fine.
   - Give Seema and Madhuri **Supervisor** access so they can see everyone and mark attendance.
   - Set each person's **Weekly off** day so it doesn't count as "not marked".
3. Add other admins (e.g. Naveen or Aditi) under **Password → Admin logins**.
4. On each staff phone: open the link, log in once, then use the browser menu → **Add to Home screen**. It opens like an app and stays logged in.
5. Check-in pop-ups: keep Kelp open on your phone or computer. When someone taps "I'm here", you get a pop-up with a chime. Turn the sound on or off, and try a test pop-up, under **Password → Check-in alerts**.

## Changing things later

Edit any file on GitHub (open it → pencil icon → **Commit changes**). Netlify updates the live app in about 30 seconds.

## If something goes wrong

| Problem | Fix |
|---|---|
| Still says "Demo mode" online | `config.js` still has the placeholder values (Step 2). |
| "Login changes work only after the app is on Netlify" | The `netlify` folder didn't upload (Step 3.5). |
| First admin password says "Wrong password" | Check `KELP_FIRST_ADMIN_PASSWORD` in Netlify, then trigger a new deploy (Step 4.6). |
| "Could not save" on every login | One of the four Netlify variables is missing or mistyped. Fix it, then trigger a deploy. |
| "Too many wrong tries" | 10 wrong passwords from one connection locks it for 15 minutes. Wait, then try again. |
| Someone forgot their password | Admin → Staff → Edit → type a new password → **Save login**. |
| A staff member left | Staff → **Remove** (tap twice). Their login stops working and their history is kept. |
