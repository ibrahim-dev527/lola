# LOLA: Quick Guide (v2.4)

**Full step-by-step setup, live checks and documentation: open `setup.html`** (https://lola-dun.vercel.app/setup.html). This file is the short version.

## Files
```
join.html                    the public sign-up page the course rep sees (name + phone only)
index.html                   the whole app (CSS + JavaScript inside; Supabase address + publishable key at the top)
setup.html                   setup wizard, live health checks, documentation
manifest.webmanifest, sw.js  install-as-app + offline helper (must be separate files)
logo-96.png, favicon-32.png, apple-touch-icon.png, icon-*.png, og-image.png   your logo and share image
vercel.json, .gitignore      security headers + class-link address; keeps keys.private.txt out of GitHub
api/join.js                  puts the class name in the WhatsApp link preview (upload the api folder)
vendor/                      the code libraries (Supabase, charts, Excel) hosted on your own site, so nothing loads from other websites
keys.private.example.txt     notes template for your private values (copy to keys.private.txt; never upload)
supabase/LOLA_SETUP.sql      ONE SQL file for a brand-new project (deletes nothing; stops if already installed)
supabase/LOLA_GROUP_LINKS.sql  v2.4 update for an already-installed project (class sign-up links)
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

## Update to v2.4: class sign-up links (do these 3 things in this order)
1. Supabase > SQL Editor > New query > paste all of `supabase/LOLA_GROUP_LINKS.sql` > Run. (Safe to run twice; deletes nothing.)
2. Supabase > Edge Functions > `lola-api` > replace the code with the new `index.ts` > Deploy (Verify JWT stays OFF).
3. Upload EVERYTHING in this zip to GitHub, same names (Vercel redeploys): all pages, `api` folder, `supabase` folder, images. Open `setup.html` > UPDATE v2.4 > Check the update. Open LOLA > Settings: it should say version 2.4.

How to use it
- Contact Groups > New class link > type the class name (e.g. Level 100 Procurement) > Create link. The share screen opens: tap Send on WhatsApp.
- The link looks like `lola-dun.vercel.app/join/level-100-procurement-k7x2`. The class sees only a blank form: full name and phone number. The same number cannot be registered twice in one class.
- Open the class in Contact Groups to watch the number of registered people go up live. Download PDF / CSV gives the full class list.
- Sending: Composer > Choose recipients > tap the class list. Tap again to remove it.

## Security (v2.4)
- Open `setup.html` > SECURITY > Run security check. It tests your live site from the outside.
- Turn on 2-step login for your GitHub, Vercel and Supabase accounts. Whoever controls them controls LOLA.
- Keep "Allow new users to sign up" OFF in Supabase. Use a long unique admin password.
- Close each class link when registration ends (class > Manage this list > Close link).
- Class links made before this update use a shorter code. Open the class > Manage this list > Make a new link to get a stronger one (the old link then stops working).
