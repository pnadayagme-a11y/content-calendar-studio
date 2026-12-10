-- Faniah Video Board: database setup
-- Paste this whole file into Supabase > SQL Editor > New query, then click Run.
-- Safe to run more than once.

create extension if not exists pgcrypto;

-- ---------- Tables ----------

create table if not exists public.profiles (
  id uuid primary key references auth.users on delete cascade,
  display_name text not null default '',
  bio text not null default 'Video editor · content calendar',
  avatar text,            -- small JPEG data URL
  cover text,             -- JPEG data URL
  drive_root_id text,     -- "Video Board" folder in the owner's Google Drive
  updated_at timestamptz not null default now()
);

create table if not exists public.boards (
  id uuid primary key default gen_random_uuid(),
  owner_id uuid not null default auth.uid() references auth.users on delete cascade,
  name text not null check (char_length(name) between 1 and 80),
  share_token text not null unique default encode(gen_random_bytes(16), 'hex'),
  drive_folder_id text,
  created_at timestamptz not null default now()
);

create table if not exists public.posts (
  id uuid primary key default gen_random_uuid(),
  board_id uuid not null references public.boards on delete cascade,
  date date not null,
  caption text not null default '',
  status text not null default 'pending' check (status in ('pending','approved','revision')),
  pub text not null default '' check (pub in ('','scheduled','published')),
  label text not null default '',
  drive_file_id text,
  file_name text,
  mime text,
  thumb_path text,
  added timestamptz not null default now()
);
create index if not exists posts_board_idx on public.posts (board_id, date);

create table if not exists public.comments (
  id uuid primary key default gen_random_uuid(),
  post_id uuid not null references public.posts on delete cascade,
  by_name text not null check (char_length(by_name) between 1 and 60),
  body text not null check (char_length(body) between 1 and 2000),
  from_owner boolean not null default false,
  done boolean not null default false,
  created_at timestamptz not null default now()
);
alter table public.comments add column if not exists done boolean not null default false;
create index if not exists comments_post_idx on public.comments (post_id, created_at);

create table if not exists public.day_entries (
  board_id uuid not null references public.boards on delete cascade,
  date date not null,
  note text not null default '',
  status text not null default 'pending' check (status in ('pending','approved','revision')),
  pub text not null default '' check (pub in ('','scheduled','published')),
  label text not null default '',
  primary key (board_id, date)
);

create table if not exists public.pools (
  id uuid primary key default gen_random_uuid(),
  board_id uuid not null references public.boards on delete cascade,
  name text not null check (char_length(name) between 1 and 120),
  created_at timestamptz not null default now()
);
create index if not exists pools_board_idx on public.pools (board_id);

-- ---------- Security: owners see only their own data ----------

alter table public.profiles    enable row level security;
alter table public.boards      enable row level security;
alter table public.posts       enable row level security;
alter table public.comments    enable row level security;
alter table public.day_entries enable row level security;
alter table public.pools       enable row level security;

-- Signed-in users reach their own rows (RLS below decides which). Clients without login only use the functions further down.
grant select, insert, update, delete on public.profiles, public.boards, public.posts, public.comments, public.day_entries, public.pools to authenticated;

drop policy if exists "own profile" on public.profiles;
create policy "own profile" on public.profiles for all to authenticated
  using (id = auth.uid()) with check (id = auth.uid());

drop policy if exists "own boards" on public.boards;
create policy "own boards" on public.boards for all to authenticated
  using (owner_id = auth.uid()) with check (owner_id = auth.uid());

drop policy if exists "own posts" on public.posts;
create policy "own posts" on public.posts for all to authenticated
  using (exists (select 1 from public.boards b where b.id = board_id and b.owner_id = auth.uid()))
  with check (exists (select 1 from public.boards b where b.id = board_id and b.owner_id = auth.uid()));

drop policy if exists "own comments" on public.comments;
create policy "own comments" on public.comments for all to authenticated
  using (exists (select 1 from public.posts p join public.boards b on b.id = p.board_id
                 where p.id = post_id and b.owner_id = auth.uid()))
  with check (exists (select 1 from public.posts p join public.boards b on b.id = p.board_id
                 where p.id = post_id and b.owner_id = auth.uid()));

drop policy if exists "own days" on public.day_entries;
create policy "own days" on public.day_entries for all to authenticated
  using (exists (select 1 from public.boards b where b.id = board_id and b.owner_id = auth.uid()))
  with check (exists (select 1 from public.boards b where b.id = board_id and b.owner_id = auth.uid()));

drop policy if exists "own pools" on public.pools;
create policy "own pools" on public.pools for all to authenticated
  using (exists (select 1 from public.boards b where b.id = board_id and b.owner_id = auth.uid()))
  with check (exists (select 1 from public.boards b where b.id = board_id and b.owner_id = auth.uid()));

-- ---------- Client link: no login, only through these functions ----------

create or replace function public.client_board(p_token text)
returns json language plpgsql stable security definer set search_path = public as $$
declare b public.boards;
begin
  select * into b from public.boards where share_token = p_token;
  if not found then return null; end if;
  return json_build_object(
    'board', json_build_object('id', b.id, 'name', b.name),
    'owner', (select json_build_object('display_name', pr.display_name, 'bio', pr.bio, 'avatar', pr.avatar, 'cover', pr.cover)
              from public.profiles pr where pr.id = b.owner_id),
    'posts', coalesce((
      select json_agg(json_build_object(
        'id', p.id, 'date', p.date, 'caption', p.caption, 'status', p.status, 'pub', p.pub,
        'drive_file_id', p.drive_file_id, 'file_name', p.file_name, 'thumb_path', p.thumb_path, 'added', p.added,
        'comments', coalesce((select json_agg(json_build_object('id', c.id, 'by_name', c.by_name, 'body', c.body,
                       'from_owner', c.from_owner, 'done', c.done, 'created_at', c.created_at) order by c.created_at)
                     from public.comments c where c.post_id = p.id), '[]'::json)
      ) order by p.date, p.added)
      from public.posts p where p.board_id = b.id), '[]'::json),
    'days', coalesce((
      select json_agg(json_build_object('date', d.date, 'note', d.note, 'status', d.status, 'pub', d.pub))
      from public.day_entries d where d.board_id = b.id), '[]'::json)
  );
end $$;

create or replace function public.client_add_comment(p_token text, p_post uuid, p_by text, p_body text)
returns json language plpgsql security definer set search_path = public as $$
declare c public.comments;
begin
  if not exists (select 1 from public.posts p join public.boards b on b.id = p.board_id
                 where p.id = p_post and b.share_token = p_token) then
    raise exception 'not allowed';
  end if;
  insert into public.comments (post_id, by_name, body, from_owner)
  values (p_post, left(btrim(p_by), 60), left(btrim(p_body), 2000), false)
  returning * into c;
  return json_build_object('id', c.id, 'by_name', c.by_name, 'body', c.body, 'from_owner', c.from_owner, 'created_at', c.created_at);
end $$;

create or replace function public.client_set_status(p_token text, p_post uuid, p_status text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if p_status not in ('pending','approved','revision') then raise exception 'bad status'; end if;
  update public.posts p set status = p_status
  from public.boards b
  where p.id = p_post and b.id = p.board_id and b.share_token = p_token;
  if not found then raise exception 'not allowed'; end if;
end $$;

revoke all on function public.client_board(text) from public;
revoke all on function public.client_add_comment(text, uuid, text, text) from public;
revoke all on function public.client_set_status(text, uuid, text) from public;
grant execute on function public.client_board(text) to anon, authenticated;
grant execute on function public.client_add_comment(text, uuid, text, text) to anon, authenticated;
grant execute on function public.client_set_status(text, uuid, text) to anon, authenticated;

create or replace function public.client_set_pub(p_token text, p_post uuid, p_pub text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if p_pub not in ('','scheduled','published') then raise exception 'bad value'; end if;
  update public.posts p set pub = p_pub
  from public.boards b
  where p.id = p_post and b.id = p.board_id and b.share_token = p_token;
  if not found then raise exception 'not allowed'; end if;
end $$;
revoke all on function public.client_set_pub(text, uuid, text) from public;
grant execute on function public.client_set_pub(text, uuid, text) to anon, authenticated;

-- ---------- Thumbnail previews (small images, public) ----------

insert into storage.buckets (id, name, public) values ('thumbs', 'thumbs', true)
on conflict (id) do nothing;

drop policy if exists "thumbs owner write" on storage.objects;
create policy "thumbs owner write" on storage.objects for insert to authenticated
  with check (bucket_id = 'thumbs' and (storage.foldername(name))[1] = auth.uid()::text);

drop policy if exists "thumbs owner read" on storage.objects;
create policy "thumbs owner read" on storage.objects for select to authenticated
  using (bucket_id = 'thumbs' and (storage.foldername(name))[1] = auth.uid()::text);

drop policy if exists "thumbs owner update" on storage.objects;
create policy "thumbs owner update" on storage.objects for update to authenticated
  using (bucket_id = 'thumbs' and (storage.foldername(name))[1] = auth.uid()::text);

drop policy if exists "thumbs owner delete" on storage.objects;
create policy "thumbs owner delete" on storage.objects for delete to authenticated
  using (bucket_id = 'thumbs' and (storage.foldername(name))[1] = auth.uid()::text);

-- Lets each board choose what it tracks (Pool, Property, Product...) and its reuse rule.
-- Existing boards keep Pool and 2 weeks. Safe to run more than once.
alter table public.boards add column if not exists track_label text not null default 'Pool';
alter table public.boards add column if not exists track_days int not null default 14;
alter table public.boards add column if not exists track_on boolean not null default true;


-- ---------- Subscriptions (trial and paid plans) ----------
-- Each user gets a free trial from the day their account is created.
-- When someone pays, add a row here (Table Editor) with their user_id and paid_until date.
-- Users can only read their own row, never change it.
create table if not exists public.subscriptions (
  user_id uuid primary key references auth.users on delete cascade,
  paid_until timestamptz not null,
  note text,                              -- e.g. "GCash, founding member $5/mo"
  updated_at timestamptz not null default now()
);
alter table public.subscriptions enable row level security;
drop policy if exists "read own subscription" on public.subscriptions;
create policy "read own subscription" on public.subscriptions for select to authenticated
  using (user_id = auth.uid());


-- ---------- Payment requests (bank transfer reference numbers) ----------
-- Users submit their reference number from the Subscribe popup.
-- Check new rows in Table Editor > payment_requests, confirm in your bank app,
-- then add or update the user's row in subscriptions.
create table if not exists public.payment_requests (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users on delete cascade,
  email text not null default '',
  reference text not null check (char_length(reference) between 4 and 60),
  amount text,
  method text,
  created_at timestamptz not null default now()
);
alter table public.payment_requests enable row level security;
drop policy if exists "insert own payment request" on public.payment_requests;
create policy "insert own payment request" on public.payment_requests for insert to authenticated
  with check (user_id = auth.uid());
drop policy if exists "read own payment requests" on public.payment_requests;
create policy "read own payment requests" on public.payment_requests for select to authenticated
  using (user_id = auth.uid());


-- ---------- Instant unlock on payment (trust first, check later) ----------
-- A first payment waits for your approval. After you approve a member once,
-- their later payments unlock right away for 30 days.
-- Check each row in payment_requests against your bank app, then set status to
-- 'approved' or 'rejected'. Rejecting takes the 30 days away again.
alter table public.payment_requests add column if not exists sender_name text;
alter table public.payment_requests add column if not exists receipt_path text;
alter table public.payment_requests add column if not exists status text not null default 'pending';
alter table public.payment_requests drop constraint if exists payment_requests_status_check;
alter table public.payment_requests add constraint payment_requests_status_check check (status in ('pending', 'approved', 'rejected'));
create unique index if not exists payment_requests_reference_key on public.payment_requests (lower(reference));
drop policy if exists "insert own payment request" on public.payment_requests;
alter table public.payment_requests add column if not exists amount_sent numeric;
alter table public.payment_requests add column if not exists unlocked boolean not null default false;

drop function if exists public.submit_payment(text, text, text, text, text);
create or replace function public.submit_payment(p_reference text, p_sender text, p_receipt text, p_amount text, p_method text, p_sent numeric)
returns json language plpgsql security definer set search_path = public as $$
declare
  uid uuid := auth.uid();
  trusted boolean;
  v_until timestamptz;
begin
  if uid is null then raise exception 'Please sign in again.'; end if;
  p_reference := trim(coalesce(p_reference, ''));
  p_sender := trim(coalesce(p_sender, ''));
  if p_sent is null or p_sent < 299 then raise exception 'Amount is insufficient. Please send ₱299.'; end if;
  if char_length(p_reference) not between 4 and 60 then raise exception 'Please check your reference number.'; end if;
  if char_length(p_sender) not between 2 and 80 then raise exception 'Please type the sender name.'; end if;
  if coalesce(p_receipt, '') not like uid::text || '/%' then raise exception 'Please attach your receipt.'; end if;
  if exists (select 1 from payment_requests where lower(reference) = lower(p_reference)) then
    raise exception 'That reference number was already used.';
  end if;
  -- Instant unlock only for members you have approved before, with nothing pending or rejected.
  -- A first payment always waits for your approval.
  select exists (select 1 from payment_requests where user_id = uid and status = 'approved')
     and not exists (select 1 from payment_requests where user_id = uid and status <> 'approved')
    into trusted;
  insert into payment_requests (user_id, email, reference, sender_name, receipt_path, amount, method, amount_sent, unlocked)
  values (uid, coalesce((select email from auth.users where id = uid), ''), p_reference, p_sender, p_receipt, p_amount, p_method, p_sent, trusted);
  if trusted then
    insert into subscriptions (user_id, paid_until, note) values (uid, now() + interval '30 days', 'auto: check payment')
    on conflict (user_id) do update
      set paid_until = greatest(subscriptions.paid_until, now()) + interval '30 days', note = 'auto: check payment', updated_at = now()
    returning paid_until into v_until;
  end if;
  return json_build_object('unlocked', trusted, 'paid_until', v_until);
end $$;
revoke all on function public.submit_payment(text, text, text, text, text, numeric) from public;
grant execute on function public.submit_payment(text, text, text, text, text, numeric) to authenticated;

create or replace function public.on_payment_rejected() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  -- Approving a payment that did not unlock instantly gives the member 30 days.
  if new.status = 'approved' and old.status = 'pending' and not coalesce(old.unlocked, false) then
    insert into subscriptions (user_id, paid_until, note) values (new.user_id, now() + interval '30 days', 'approved')
    on conflict (user_id) do update
      set paid_until = greatest(subscriptions.paid_until, now()) + interval '30 days', note = 'approved', updated_at = now();
  end if;
  -- Rejecting a payment that unlocked instantly takes the 30 days back.
  if new.status = 'rejected' and old.status is distinct from 'rejected' and coalesce(old.unlocked, false) then
    update subscriptions set paid_until = paid_until - interval '30 days', note = 'payment rejected', updated_at = now()
    where user_id = new.user_id;
  end if;
  return new;
end $$;
drop trigger if exists payment_rejected on public.payment_requests;
create trigger payment_rejected after update of status on public.payment_requests
  for each row execute function public.on_payment_rejected();

-- Receipt screenshots (private: only you can see them in Supabase > Storage > receipts)
insert into storage.buckets (id, name, public) values ('receipts', 'receipts', false)
on conflict (id) do nothing;
drop policy if exists "receipts own upload" on storage.objects;
create policy "receipts own upload" on storage.objects for insert to authenticated
  with check (bucket_id = 'receipts' and (storage.foldername(name))[1] = auth.uid()::text);

-- ---------- Admin panel (/admin/) ----------
-- Only accounts listed in admins can use these functions or see receipts.
-- Add another admin: insert into public.admins (user_id) values ('<their user id>');
create table if not exists public.admins (
  user_id uuid primary key references auth.users on delete cascade
);
alter table public.admins enable row level security;   -- no policies: not readable through the API
insert into public.admins (user_id) values ('011abe1c-1dd3-4a89-9ee2-ad0220cf66bb')
on conflict (user_id) do nothing;

create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from admins where user_id = auth.uid());
$$;
revoke all on function public.is_admin() from public;
grant execute on function public.is_admin() to authenticated;

-- Stats for the cards at the top
create or replace function public.admin_overview(p_trial_days int default 14) returns json
language plpgsql stable security definer set search_path = public as $$
declare r json;
begin
  if not is_admin() then raise exception 'Not allowed'; end if;
  select json_build_object(
    'users', (select count(*) from auth.users),
    'new_7d', (select count(*) from auth.users where created_at > now() - interval '7 days'),
    'paid', (select count(*) from subscriptions s where s.paid_until > now() and s.paid_until < now() + interval '10 years'
             and not exists (select 1 from admins a where a.user_id = s.user_id)),
    'trial', (select count(*) from auth.users u where u.created_at > now() - make_interval(days => p_trial_days)
              and not exists (select 1 from subscriptions s where s.user_id = u.id)),
    'pending', (select count(*) from payment_requests where status = 'pending'),
    'revenue_month', (select coalesce(sum(amount_sent), 0) from payment_requests
                      where status = 'approved' and created_at >= date_trunc('month', now()))
  ) into r;
  return r;
end $$;

-- Payments list (newest first); p_status: 'pending', 'approved', 'rejected' or 'all'
create or replace function public.admin_payments(p_status text default 'pending') returns json
language plpgsql stable security definer set search_path = public as $$
declare r json;
begin
  if not is_admin() then raise exception 'Not allowed'; end if;
  select coalesce(json_agg(x order by x.created_at desc), '[]'::json) into r from (
    select pr.id, pr.user_id, pr.email, pr.sender_name, pr.reference, pr.amount, pr.amount_sent, pr.method,
           pr.receipt_path, pr.status, pr.unlocked, pr.created_at,
           p.display_name, s.paid_until
    from payment_requests pr
    left join profiles p on p.id = pr.user_id
    left join subscriptions s on s.user_id = pr.user_id
    where p_status = 'all' or pr.status = p_status
    limit 500
  ) x;
  return r;
end $$;

-- Approve or reject a pending payment (the payment trigger adds or takes back the 30 days)
create or replace function public.admin_set_payment(p_id uuid, p_status text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not is_admin() then raise exception 'Not allowed'; end if;
  if p_status not in ('approved', 'rejected') then raise exception 'Status must be approved or rejected'; end if;
  update payment_requests set status = p_status where id = p_id and status = 'pending';
  if not found then raise exception 'This payment was already handled. Refresh the list.'; end if;
end $$;

-- Users list with plan and activity
create or replace function public.admin_users() returns json
language plpgsql stable security definer set search_path = public as $$
declare r json;
begin
  if not is_admin() then raise exception 'Not allowed'; end if;
  select coalesce(json_agg(x order by x.created_at desc), '[]'::json) into r from (
    select u.id, u.email, u.created_at, u.last_sign_in_at,
           coalesce(u.raw_app_meta_data -> 'providers', '[]'::jsonb) as providers,
           p.display_name, s.paid_until, s.note,
           exists (select 1 from admins a where a.user_id = u.id) as is_admin,
           (select count(*) from boards b where b.owner_id = u.id) as boards,
           (select count(*) from posts po join boards b on b.id = po.board_id where b.owner_id = u.id) as videos,
           (select count(*) from payment_requests pr where pr.user_id = u.id and pr.status = 'pending') as pending
    from auth.users u
    left join profiles p on p.id = u.id
    left join subscriptions s on s.user_id = u.id
    limit 2000
  ) x;
  return r;
end $$;

-- Change a member's access by hand. p_action: 'add30' (adds 30 days), 'lifetime', or 'lock'
create or replace function public.admin_set_access(p_user uuid, p_action text) returns timestamptz
language plpgsql security definer set search_path = public as $$
declare v timestamptz;
begin
  if not is_admin() then raise exception 'Not allowed'; end if;
  if p_action = 'add30' then
    insert into subscriptions (user_id, paid_until, note) values (p_user, now() + interval '30 days', 'admin: +30 days')
    on conflict (user_id) do update set paid_until = greatest(subscriptions.paid_until, now()) + interval '30 days', note = 'admin: +30 days', updated_at = now()
    returning paid_until into v;
  elsif p_action = 'lifetime' then
    insert into subscriptions (user_id, paid_until, note) values (p_user, '2099-12-31', 'admin: lifetime')
    on conflict (user_id) do update set paid_until = '2099-12-31', note = 'admin: lifetime', updated_at = now()
    returning paid_until into v;
  elsif p_action = 'lock' then
    insert into subscriptions (user_id, paid_until, note) values (p_user, now(), 'admin: locked')
    on conflict (user_id) do update set paid_until = now(), note = 'admin: locked', updated_at = now()
    returning paid_until into v;
  else
    raise exception 'Unknown action';
  end if;
  return v;
end $$;

do $$ declare f text; begin
  foreach f in array array['admin_overview(int)', 'admin_payments(text)', 'admin_set_payment(uuid, text)', 'admin_users()', 'admin_set_access(uuid, text)'] loop
    execute 'revoke all on function public.' || f || ' from public';
    execute 'grant execute on function public.' || f || ' to authenticated';
  end loop;
end $$;

-- Let admins open receipt screenshots
drop policy if exists "receipts admin read" on storage.objects;
create policy "receipts admin read" on storage.objects for select to authenticated
  using (bucket_id = 'receipts' and public.is_admin());

-- ---------- Email log (welcome and reminder emails) ----------
-- The email script (scripts/notify.mjs, run by GitHub Actions) records each email here so
-- nobody gets the same email twice. Only the script's secret key can read or write it.
create table if not exists public.email_log (
  user_id uuid not null references auth.users on delete cascade,
  kind text not null,
  ref text not null,
  sent_at timestamptz not null default now(),
  primary key (user_id, kind, ref)
);
alter table public.email_log enable row level security;   -- no policies: not readable through the API

-- ---------- Board settings: show or hide parts of a board per client ----------
-- Turned off parts are hidden on the board and the client link, and the client link cannot change them.
alter table public.boards add column if not exists show_status boolean not null default true;   -- approval + posting status
alter table public.boards add column if not exists show_comments boolean not null default true;
alter table public.boards add column if not exists show_notes boolean not null default true;

create or replace function public.client_board(p_token text)
returns json language plpgsql stable security definer set search_path = public as $$
declare b public.boards;
begin
  select * into b from public.boards where share_token = p_token;
  if not found then return null; end if;
  return json_build_object(
    'board', json_build_object('id', b.id, 'name', b.name,
      'show_status', b.show_status, 'show_comments', b.show_comments, 'show_notes', b.show_notes),
    'owner', (select json_build_object('display_name', pr.display_name, 'bio', pr.bio, 'avatar', pr.avatar, 'cover', pr.cover)
              from public.profiles pr where pr.id = b.owner_id),
    'posts', coalesce((
      select json_agg(json_build_object(
        'id', p.id, 'date', p.date, 'caption', case when b.show_notes then p.caption else '' end,
        'status', p.status, 'pub', p.pub,
        'drive_file_id', p.drive_file_id, 'file_name', p.file_name, 'thumb_path', p.thumb_path, 'added', p.added,
        'comments', case when b.show_comments then coalesce((select json_agg(json_build_object('id', c.id, 'by_name', c.by_name, 'body', c.body,
                       'from_owner', c.from_owner, 'done', c.done, 'created_at', c.created_at) order by c.created_at)
                     from public.comments c where c.post_id = p.id), '[]'::json) else '[]'::json end
      ) order by p.date, p.added)
      from public.posts p where p.board_id = b.id), '[]'::json),
    'days', coalesce((
      select json_agg(json_build_object('date', d.date, 'note', case when b.show_notes then d.note else '' end, 'status', d.status, 'pub', d.pub))
      from public.day_entries d where d.board_id = b.id), '[]'::json)
  );
end $$;

create or replace function public.client_add_comment(p_token text, p_post uuid, p_by text, p_body text)
returns json language plpgsql security definer set search_path = public as $$
declare c public.comments;
begin
  if not exists (select 1 from public.posts p join public.boards b on b.id = p.board_id
                 where p.id = p_post and b.share_token = p_token and b.show_comments) then
    raise exception 'not allowed';
  end if;
  insert into public.comments (post_id, by_name, body, from_owner)
  values (p_post, left(btrim(p_by), 60), left(btrim(p_body), 2000), false)
  returning * into c;
  return json_build_object('id', c.id, 'by_name', c.by_name, 'body', c.body, 'from_owner', c.from_owner, 'created_at', c.created_at);
end $$;

create or replace function public.client_set_status(p_token text, p_post uuid, p_status text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if p_status not in ('pending','approved','revision') then raise exception 'bad status'; end if;
  update public.posts p set status = p_status
  from public.boards b
  where p.id = p_post and b.id = p.board_id and b.share_token = p_token and b.show_status;
  if not found then raise exception 'not allowed'; end if;
end $$;

create or replace function public.client_set_pub(p_token text, p_post uuid, p_pub text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if p_pub not in ('','scheduled','published') then raise exception 'bad value'; end if;
  update public.posts p set pub = p_pub
  from public.boards b
  where p.id = p_post and b.id = p.board_id and b.share_token = p_token and b.show_status;
  if not found then raise exception 'not allowed'; end if;
end $$;

-- ---------- Custom fields: each board adds its own fields under every video ----------
-- boards.fields: [{ id, name, type: text|select|link|date|check, options: [..], client: hide|view|edit }]
-- posts.custom:  { <field id>: value }
alter table public.boards add column if not exists fields jsonb not null default '[]'::jsonb;
alter table public.posts add column if not exists custom jsonb not null default '{}'::jsonb;

create or replace function public.client_board(p_token text)
returns json language plpgsql stable security definer set search_path = public as $$
declare b public.boards; hidden text[];
begin
  select * into b from public.boards where share_token = p_token;
  if not found then return null; end if;
  -- fields the client must not see, so their values are left out too
  select coalesce(array_agg(f->>'id'), '{}') into hidden
  from jsonb_array_elements(b.fields) f where coalesce(f->>'client', 'view') = 'hide';
  return json_build_object(
    'board', json_build_object('id', b.id, 'name', b.name,
      'show_status', b.show_status, 'show_comments', b.show_comments, 'show_notes', b.show_notes,
      'fields', coalesce((select jsonb_agg(f) from jsonb_array_elements(b.fields) f where coalesce(f->>'client', 'view') <> 'hide'), '[]'::jsonb)),
    'owner', (select json_build_object('display_name', pr.display_name, 'bio', pr.bio, 'avatar', pr.avatar, 'cover', pr.cover)
              from public.profiles pr where pr.id = b.owner_id),
    'posts', coalesce((
      select json_agg(json_build_object(
        'id', p.id, 'date', p.date, 'caption', case when b.show_notes then p.caption else '' end,
        'status', p.status, 'pub', p.pub, 'custom', p.custom - hidden,
        'drive_file_id', p.drive_file_id, 'file_name', p.file_name, 'thumb_path', p.thumb_path, 'added', p.added,
        'comments', case when b.show_comments then coalesce((select json_agg(json_build_object('id', c.id, 'by_name', c.by_name, 'body', c.body,
                       'from_owner', c.from_owner, 'done', c.done, 'created_at', c.created_at) order by c.created_at)
                     from public.comments c where c.post_id = p.id), '[]'::json) else '[]'::json end
      ) order by p.date, p.added)
      from public.posts p where p.board_id = b.id), '[]'::json),
    'days', coalesce((
      select json_agg(json_build_object('date', d.date, 'note', case when b.show_notes then d.note else '' end, 'status', d.status, 'pub', d.pub))
      from public.day_entries d where d.board_id = b.id), '[]'::json)
  );
end $$;

-- A client can fill in a field only when the board allows it (client = 'edit')
create or replace function public.client_set_field(p_token text, p_post uuid, p_field text, p_value text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if char_length(coalesce(p_value, '')) > 500 then raise exception 'too long'; end if;
  update public.posts p set custom = jsonb_set(p.custom, array[p_field], to_jsonb(coalesce(p_value, '')))
  from public.boards b
  where p.id = p_post and b.id = p.board_id and b.share_token = p_token
    and exists (select 1 from jsonb_array_elements(b.fields) f where f->>'id' = p_field and f->>'client' = 'edit');
  if not found then raise exception 'not allowed'; end if;
end $$;
revoke all on function public.client_set_field(text, uuid, text, text) from public;
grant execute on function public.client_set_field(text, uuid, text, text) to anon, authenticated;

-- ---------- Auto-post to Facebook and Instagram ----------
-- Pages an editor connected. Tokens stay server-side: no policy lets the app read this table.
create table if not exists public.social_pages (
  owner_id uuid not null references auth.users(id) on delete cascade,
  page_id text not null,
  page_name text not null default '',
  page_token text not null,
  ig_id text,
  ig_username text,
  user_token text,
  connected_at timestamptz not null default now(),
  primary key (owner_id, page_id)
);
alter table public.social_pages enable row level security;

alter table public.boards add column if not exists social_page text;
alter table public.posts add column if not exists publish_at timestamptz;
alter table public.posts add column if not exists publish_to text[] not null default '{}';
alter table public.posts add column if not exists publish_caption text not null default '';
alter table public.posts add column if not exists publish_state jsonb not null default '{}';
create index if not exists posts_publish_due on public.posts (publish_at) where publish_at is not null;

-- Names only, never tokens
create or replace function public.my_pages()
returns table (page_id text, page_name text, ig_username text, connected_at timestamptz)
language sql stable security definer set search_path = public as $$
  select page_id, page_name, ig_username, connected_at from public.social_pages
  where owner_id = auth.uid() order by page_name;
$$;
revoke all on function public.my_pages() from public;
grant execute on function public.my_pages() to authenticated;

create or replace function public.disconnect_pages()
returns void language sql security definer set search_path = public as $$
  delete from public.social_pages where owner_id = auth.uid();
$$;
revoke all on function public.disconnect_pages() from public;
grant execute on function public.disconnect_pages() to authenticated;
-- The cron job that runs supabase/functions/publisher every 5 minutes is set up separately
-- (autopost.sql given to the owner), because it contains the CRON_SECRET.
-- Each board remembers its usual posting time and networks: {"time":"18:00","to":["facebook","instagram"]}
alter table public.boards add column if not exists post_defaults jsonb not null default '{}';

-- Only approved videos can stay scheduled: if a video leaves Approved, its schedule is cleared
create or replace function public.clear_schedule_unapproved() returns trigger language plpgsql as $$
begin
  if new.status is distinct from 'approved' and old.status = 'approved' and new.publish_at is not null
     and not exists (select 1 from jsonb_each(new.publish_state) e where e.value->>'status' = 'done') then
    new.publish_at := null; new.publish_to := '{}'; new.publish_state := '{}';
    if new.pub = 'scheduled' then new.pub := ''; end if;
  end if;
  return new;
end $$;
drop trigger if exists posts_clear_schedule on public.posts;
create trigger posts_clear_schedule before update of status on public.posts
for each row execute function public.clear_schedule_unapproved();
-- The time a video should post, set on the card before approval ("18:00"); the date is the card's day
alter table public.posts add column if not exists plan_time text check (plan_time is null or plan_time ~ '^\d{2}:\d{2}$');

-- Day view: clients see each video's posting time (no tokens, captions or posting results)
create or replace function public.client_board(p_token text)
returns json language plpgsql stable security definer set search_path = public as $$
declare b public.boards; hidden text[];
begin
  select * into b from public.boards where share_token = p_token;
  if not found then return null; end if;
  -- fields the client must not see, so their values are left out too
  select coalesce(array_agg(f->>'id'), '{}') into hidden
  from jsonb_array_elements(b.fields) f where coalesce(f->>'client', 'view') = 'hide';
  return json_build_object(
    'board', json_build_object('id', b.id, 'name', b.name,
      'show_status', b.show_status, 'show_comments', b.show_comments, 'show_notes', b.show_notes,
      'fields', coalesce((select jsonb_agg(f) from jsonb_array_elements(b.fields) f where coalesce(f->>'client', 'view') <> 'hide'), '[]'::jsonb)),
    'owner', (select json_build_object('display_name', pr.display_name, 'bio', pr.bio, 'avatar', pr.avatar, 'cover', pr.cover)
              from public.profiles pr where pr.id = b.owner_id),
    'posts', coalesce((
      select json_agg(json_build_object(
        'id', p.id, 'date', p.date, 'caption', case when b.show_notes then p.caption else '' end,
        'status', p.status, 'pub', p.pub, 'custom', p.custom - hidden,
        'drive_file_id', p.drive_file_id, 'file_name', p.file_name, 'thumb_path', p.thumb_path, 'added', p.added,
        'plan_time', p.plan_time, 'publish_to', p.publish_to,
        'publish_at', case when cardinality(p.publish_to) > 0 then p.publish_at end,
        'comments', case when b.show_comments then coalesce((select json_agg(json_build_object('id', c.id, 'by_name', c.by_name, 'body', c.body,
                       'from_owner', c.from_owner, 'done', c.done, 'created_at', c.created_at) order by c.created_at)
                     from public.comments c where c.post_id = p.id), '[]'::json) else '[]'::json end
      ) order by p.date, p.added)
      from public.posts p where p.board_id = b.id), '[]'::json),
    'days', coalesce((
      select json_agg(json_build_object('date', d.date, 'note', case when b.show_notes then d.note else '' end, 'status', d.status, 'pub', d.pub))
      from public.day_entries d where d.board_id = b.id), '[]'::json)
  );
end $$;
