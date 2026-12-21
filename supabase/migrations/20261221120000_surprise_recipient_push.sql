-- サプライズカレンダー：受け取る人の端末への通知（Web Push）
-- 毎朝、その日の扉が開けられるようになったら、ホーム画面に追加した受け取る人のスマホに知らせる。
-- 受け取る人はログインしないので、登録・解除はサーバー（service_role）が共有リンクの token を確かめてから行う。

create table if not exists surprise.recipient_push (
  id uuid primary key default gen_random_uuid(),
  calendar_id uuid not null references surprise.calendars (id) on delete cascade,
  endpoint text not null unique,
  p256dh text not null,
  auth text not null,
  device text not null default '',
  created_at timestamptz not null default now()
);
create index if not exists recipient_push_calendar_idx on surprise.recipient_push (calendar_id);
alter table surprise.recipient_push enable row level security;
-- anon / authenticated からは読めも書けもしない（policy なし）。サーバーだけが使う
revoke all on surprise.recipient_push from anon, authenticated;
grant select, insert, update, delete on surprise.recipient_push to service_role;
