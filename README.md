# Content Calendar Studio

A content calendar for video editors. Upload videos straight to Google Drive, track approval and posting status, avoid repeating pools too soon, and share a private board link with each client.

- **Owner (editor):** signs in, manages boards, uploads, edits notes, pools and statuses.
- **Clients:** open their board link (`?b=...`), watch videos, comment and set approval status. No login.

## Stack

- `index.html`: the whole app, no build step
- **Supabase:** board data (see `supabase/schema.sql`)
- **Google Drive:** video files, via the `drive.file` scope (the app only sees files it uploads)
- **Vercel:** hosting

## Setup

1. **Supabase:** open SQL Editor > New query, paste `supabase/schema.sql`, click Run.
2. **Supabase auth:** Authentication > URL Configuration > set Site URL to the Vercel URL.
3. **Vercel:** import this repo. Framework preset: Other. No build command.
4. **Google Cloud:** Google Auth Platform > Clients > Content Calendar Studio Web > Authorized JavaScript origins > add the Vercel URL (https, no trailing slash).
5. **Sign in with Google:** in that same Google client, add `https://jkpztwzggvvlazxlzkuq.supabase.co/auth/v1/callback` under Authorized redirect URIs. Then in Supabase > Authentication > Sign In / Providers > Google, turn it on and paste the Google Client ID and Client secret. In Supabase > Authentication > URL Configuration, add `<Vercel URL>/app/` to Redirect URLs.

The Supabase URL, publishable key and Google Client ID live at the top of the script in `index.html`. They are safe to be public. Never put a Supabase secret/service_role key or the Google client secret in this repo.
