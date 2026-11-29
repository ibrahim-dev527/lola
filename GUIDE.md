# LOLA: Quick Guide

**Full step-by-step setup, live checks and documentation: open `setup.html`** (https://lola-dun.vercel.app/setup.html). This file is the short version.

## Files
```
index.html                   the whole app (CSS + JavaScript inside; Supabase address + publishable key at the top)
setup.html                   setup wizard, live health checks, documentation
manifest.webmanifest, sw.js  install-as-app + offline helper (must be separate files)
logo-96.png, favicon-32.png, apple-touch-icon.png, icon-*.png, og-image.png   your logo and share image
vercel.json, .gitignore      security headers; keeps keys.private.txt out of GitHub
keys.private.example.txt     notes template for your private values (copy to keys.private.txt; never upload)
supabase/LOLA_SETUP.sql      ONE SQL file for a brand-new project (deletes nothing; stops if already installed)
supabase/functions/lola-api/index.ts   the secure backend (one function)
```

## Steps
1. Run `supabase/LOLA_SETUP.sql` once in the new project's SQL Editor (copy it from setup.html step 2).
2. Authentication: turn OFF "Allow new users to sign up", then Add user (your email + password). That first user becomes admin. Use the same email and password to sign in to LOLA.
3. Edge Functions: create `lola-api`, paste the code, Verify JWT OFF. (Optional secret: `ALLOWED_ORIGIN=https://lola-dun.vercel.app`.)
4. Upload all files to GitHub (Vercel redeploys).
5. Authentication > URL Configuration: Site URL and Redirect URLs = `https://lola-dun.vercel.app` (and `/**`).
6. Arkesel: API > Generate new key > Copy. In LOLA, Settings, paste it in the Connect Arkesel box and Save key. Then enter Sender ID, price per SMS and balance unit = SMS credits, and press Test connection. (setup.html START HERE has every tap.)
7. Run the safe test list in setup.html (send to yourself first).

## Where keys live
Supabase URL + publishable key: top of `index.html` (public by design). Arkesel key: pasted in LOLA Settings (stored only on the server; cannot be read back). Admin email/password: Supabase Authentication only. Webhook/scheduler secrets: generated in your database.

## Honest limits
Tested here: the SQL on a real local Postgres (including permissions), the SMS counting and status mapping, and all app screens with simulated data. Not tested against your live Supabase and Arkesel accounts. Arkesel's delivery-status lookup address is the one item not confirmed from public docs: setup.html step 7e explains how to confirm it with one test.
