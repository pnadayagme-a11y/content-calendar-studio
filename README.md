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

## Trial and payments

- Every new account gets a 14-day free trial (change `TRIAL_DAYS` and `PRICE` at the top of the script in `app/index.html`).
- After the trial, uploads are locked. Boards, videos and client links keep working.
- The **Subscribe** button emails `BILLING_EMAIL`. After the user pays (GCash, PayPal, Wise), mark them as paid in Supabase:
  1. Authentication > Users: copy the user's **UID**.
  2. Table Editor > `subscriptions` > Insert row: `user_id` = that UID, `paid_until` = the date their payment covers (e.g. one month from today), `note` = how they paid.
  3. To renew, edit `paid_until` to the next date.

### Payments: first time approved by you, renewals instant

- The Subscribe popup asks for sender name, amount, reference number and a receipt screenshot. Amounts under ₱299 are blocked.
- **First payment:** waits for you. Check it in your BPI app, then set `status` to `approved` in **Table Editor > payment_requests**. That gives the member 30 days automatically.
- **Later payments** from a member you approved before unlock instantly for 30 days. If one turns out wrong, set it to `rejected` and the 30 days are taken back.
- Receipts are in **Storage > receipts**.
- **Email alerts:** put a Web3Forms access key in `NOTIFY_KEY` at the top of the script in `app/index.html` (free at web3forms.com, sent to the email you sign up with).

## Admin panel

Open **/admin/** (for example `https://content-calendar-studio-lime.vercel.app/admin/`) while signed in with an admin account.

- **Payments:** see each payment with its receipt screenshot, amount and reference. Approve or reject with one click (approving gives 30 days; rejecting an instant unlock takes the 30 days back).
- **Users:** everyone who signed up, their plan (trial, member, ended), boards, videos and last sign-in. Give +30 days, lifetime access, or lock uploads.
- **Stats:** total users, new this week, on trial, paid members, payments to check, and approved pesos this month.
- Admins are listed in the `admins` table. Add one with: `insert into public.admins (user_id) values ('<user id>');`

## Automatic emails and weekly backup

`scripts/notify.mjs` runs on GitHub Actions (`.github/workflows/emails.yml`):

- **Every hour:** welcome email to new sign-ups, and reminders 3 days before and when a free trial or membership ends. Each email is sent once (see the `email_log` table).
- **Every Sunday:** a full database backup (`.json.gz`) is emailed to contentcalendarstudio2026@gmail.com. Videos are in each editor's Google Drive and are not included.
- Repository secrets needed: `SUPABASE_SERVICE_KEY` (Supabase secret key), `GMAIL_USER`, `GMAIL_APP_PASSWORD` (Google app password).
- Test by hand: **Actions > Emails and backup > Run workflow** with Dry run on.
