# Our Little Space ♡ — v2

A private chat for exactly two people. No email, no password, no Supabase Auth. One person creates a room and gets a **one-time code**; the other joins with their own username and that code, which stops working the moment they join.

## Features
**Chat:** text, emoji, "thinking of you" nudges, photos (auto-resized), videos (up to 50 MB), voice notes (up to 5 min), captions, full-screen photo view, Enter to send.
**Long distance:** partner's local time and time difference, online / last-seen, status and mood, days together, countdown to your next meeting, optional approximate distance (location rounded to ~10 km, opt-in, can be switched off), browser notifications and tab-title unread count, installable on a phone's home screen (PWA).

## What's inside (v3)
- **Chat:** reactions (⋯ menu or double-tap for ❤️), replies, unsend your own messages, "Seen ✓", "is typing…", emoji picker, photos, videos, voice notes.
- **Cute:** hugs 🤗, kisses 💋, "miss you" 🥺 and "thinking of you" 💗 that rain emoji on both screens, confetti on milestones (50, 100, 200… days together, and the day you meet).
- **Together:** question of the day (you see their answer once you've answered), shared bucket list ✨, memories gallery 📸, status/mood, local time, countdown, optional distance.
- Unsending hides a message for both of you; the media file itself stays in storage.

## Recovery code
When you create or join a space you get a personal recovery code (`XXXX-XXXX-XXXX-XXXX`). Save it. If you lose your phone or clear your browser, tap **Use a recovery code** on the start screen: that device gets back in, the old device is signed out, and you receive a fresh code. You can make a new code any time from the side panel (the old one stops working). Only a hash of the code is stored, so nobody, including you, can look it up later.

## 1. Create the free backend
1. Create a project at https://supabase.com/dashboard.
2. **SQL Editor → New query**, paste **all** of `supabase-schema.sql`, click **Run**. This creates the tables, the secure functions and the private `couple-media` storage bucket. It replaces earlier tables, so use a fresh project (or one you are happy to wipe).
3. **Project Settings → API**: copy the **Project URL** and the **anon / publishable key** (never the service_role key).

## 2. Connect the frontend
In `app.js` replace `YOUR_SUPABASE_URL` and `YOUR_SUPABASE_ANON_KEY`.

## 3. Deploy (free)
Upload the **contents** of this folder to GitHub, then on Render choose **New → Static Site**, blank build command, publish directory `.`. Netlify and Cloudflare Pages work too. Use HTTPS (voice notes, notifications and location need it; `localhost` also counts).

Local preview: `python -m http.server 8000` and open http://localhost:8000.

## How media is protected
Files are stored in a **private** bucket under `<room id>/<random name>`. Your browser sends its secret member token in an `x-member-token` header, and a storage policy only allows reading or writing a room's folder when that token belongs to the room. Viewing uses short-lived signed links.

## Privacy and limits
- The invite code, each browser's member token and your recovery code are the keys. Keep the recovery code private: anyone who has it can enter as you. "Leave this device" only removes the local key.
- Messages and media are stored in Supabase and are **not end-to-end encrypted**.
- Free Supabase plan: 1 GB file storage and 500 MB database, and projects pause after a week of inactivity. Videos are the main storage user.
- Only the newest 300 messages are loaded when you open the app.

## Troubleshooting
- **"Not connected yet"**: fill in the URL and key in `app.js`.
- **"Media storage refused the file"**: run the entire `supabase-schema.sql` again; check Storage shows a `couple-media` bucket and Authentication → Policies shows two `couple media` policies on `storage.objects`.
- **"Function not found"**: the SQL was not run in this project.
- **Voice note button does nothing**: allow microphone access; needs HTTPS.
