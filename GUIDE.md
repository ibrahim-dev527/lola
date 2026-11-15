# LOLA: Quick Guide

**The full, step-by-step setup lives in `setup.html`** (open it from your Vercel address, or from the zip on a computer). It has live checks for every step, a SQL generator that fills in your email, and complete documentation. This file is the short version.

## Files
```
index.html                   the whole app (CSS + JavaScript inside; your Supabase address and publishable key already filled in)
setup.html                   setup wizard + documentation + health checks
manifest.webmanifest, sw.js  install-as-app + offline helper (must be separate files)
logo-96.png, favicon-32.png, apple-touch-icon.png, icon-*.png   your logo
vercel.json                  security headers
supabase/LOLA_SETUP.sql      ONE SQL file: wipes "public", builds everything, run once
supabase/functions/lola-api/index.ts   the secure backend (one function)
```

## The 8 steps (details and checks are in setup.html)
1. **Check** the project is reachable.
2. **Run `LOLA_SETUP.sql` once** in Supabase SQL Editor (use the setup page to fill in your admin email and the wipe confirmation). It erases the project's `public` area first. Use a NEW project if other sites share this one.
3. **Authentication:** turn OFF "Allow new users to sign up", then add ONE user with the exact admin email. The database links it as admin by itself.
4. **Edge Function:** create `lola-api`, paste the code, turn **Verify JWT OFF**, add the single secret `ARKESEL_API_KEY`.
5. **GitHub + Vercel:** upload all files, import into Vercel, deploy.
6. **Supabase URL settings:** Site URL and Redirect URL = your Vercel address.
7. **Arkesel:** API key (into the secret only), register Sender ID, note your price and balance unit.
8. **Sign in**, open Settings, enter Sender ID, price and balance unit, press Test connection. Then run the safe test list (send to yourself first).

## What the SQL file sets up for you
16 tables with Row Level Security, phone normalisation (024... / 233... / +233...), consent rules, the sending engine (atomic claiming so nothing double-sends), analytics helpers, private auto-generated webhook and scheduler secrets, a one-admin rule, and the every-minute scheduler job (needs pg_cron and pg_net; you get a clear notice if they must be enabled).

## Security in one paragraph
Your Arkesel key lives only in a Supabase secret. The publishable key in `index.html` is public by design. Only your admin login can read or write data. The server re-checks consent for every message at send time. Never share secret keys or the service_role key with anyone.

## Honest limits
Tested here with a real local Postgres (all SQL, security, sending-engine and rollup logic), simulated app screens, and unit tests (SMS segments, personalisation). Not yet tested against your live Supabase and Arkesel accounts: run setup.html's checks and the safe test list. Two Arkesel addresses (balance, status lookup) could not be confirmed from their public pages; see step 7 in setup.html.

## Added in the latest version
- **Storage:** `LOLA_SETUP.sql` also creates two private buckets (`lola-backups`, `lola-imports`) that only the admin can use. Settings has "Save to cloud" for backups; imports archive the original file.
- **Sign-in:** animated login with a show/hide password eye on every password box (it re-hides itself on submit and after 20 seconds).
- **Share previews:** Open Graph tags and `og-image.png`. Replace `https://YOUR-VERCEL-ADDRESS` (2 places in `index.html`) with your real address.
- **Keys:** see the table in `setup.html` step 0 and `keys.private.example.txt`. Publishable key and URL live at the top of `index.html`; the Arkesel key lives only in a Supabase secret.
