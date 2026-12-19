-- サプライズカレンダー：ホーム画面に追加したアプリへの通知（Web Push）
-- 推しノートの特別な日が近いのに扉が空のとき、贈る人のスマホに知らせる。

-- 通知を受け取る端末（贈る人のもの）
create table if not exists surprise.push_subscriptions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users (id) on delete cascade,
  endpoint text not null unique,
  p256dh text not null,
  auth text not null,
  device text not null default '',
  created_at timestamptz not null default now()
);
create index if not exists push_subscriptions_user_idx on surprise.push_subscriptions (user_id);
alter table surprise.push_subscriptions enable row level security;
drop policy if exists "push_subscriptions_own" on surprise.push_subscriptions;
create policy "push_subscriptions_own" on surprise.push_subscriptions for all to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());
grant select, insert, update, delete on surprise.push_subscriptions to authenticated;
grant select, insert, update, delete on surprise.push_subscriptions to service_role;

-- 同じ知らせを二度送らないための記録（毎日の送信処理だけが使う）
create table if not exists surprise.push_log (
  user_id uuid not null references auth.users (id) on delete cascade,
  key text not null,
  sent_at timestamptz not null default now(),
  primary key (user_id, key)
);
alter table surprise.push_log enable row level security;
grant select, insert, delete on surprise.push_log to service_role;

-- Web Push の鍵（VAPID）。最初に必要になったときにサーバーが作って入れる。service_role だけが読める
create table if not exists surprise.push_config (
  id int primary key default 1 check (id = 1),
  public_key text not null,
  private_key text not null,
  created_at timestamptz not null default now()
);
alter table surprise.push_config enable row level security;
revoke all on surprise.push_config from anon, authenticated;
grant select, insert on surprise.push_config to service_role;
