-- サプライズカレンダー: surprise スキーマ
-- 贈る人（ログインしたユーザー）が日付ごとにギフトを入れ、受け取る人は共有リンク（share_token）から
-- ログインなしでドアを開ける。受け取る人の読み書きは下の SECURITY DEFINER 関数だけを通す。

insert into core.apps (slug, name) values ('surprise', 'サプライズカレンダー') on conflict do nothing;

create schema if not exists surprise;
grant usage on schema surprise to authenticated;
grant usage on schema surprise to anon;   -- 受け取る人用の関数を呼ぶため（テーブルには触れない）

-- カレンダー（贈る相手ごとに1つ）
create table surprise.calendars (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users (id) on delete cascade,
  title text not null default '',
  recipient_name text not null default '',
  color text not null default '#ff6fa8',
  timezone text not null default 'Europe/Budapest',   -- 「今日」を決めるタイムゾーン
  share_token uuid not null unique default gen_random_uuid(),   -- 受け取る人のリンク
  gift_lock jsonb,                                    -- 準備画面のパスワード（{salt, hash}、PBKDF2）
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index on surprise.calendars (user_id);
alter table surprise.calendars enable row level security;
create policy "calendars_own" on surprise.calendars for all to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
grant select, insert, update, delete on surprise.calendars to authenticated;
create trigger calendars_set_updated_at before update on surprise.calendars
  for each row execute function core.set_updated_at();

-- ギフト（1日1つ）
create table surprise.gifts (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users (id) on delete cascade,
  calendar_id uuid not null references surprise.calendars (id) on delete cascade,
  date date not null,
  emoji text not null default '🎁',
  title text not null default '',
  message text not null default '',
  cards jsonb not null default '[]'::jsonb,   -- [{id, brand, amount, code, pin, url, image}]
  opened_at timestamptz,                      -- ドアを開けた時刻。入ったら変更・削除できない
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (calendar_id, date)
);
create index on surprise.gifts (user_id);
alter table surprise.gifts enable row level security;
-- 書き込み先のカレンダーも自分のものでなければならない（他人のカレンダーにギフトを差し込めないように）
create policy "gifts_own" on surprise.gifts for all to authenticated
  using (user_id = (select auth.uid()))
  with check (
    user_id = (select auth.uid())
    and exists (select 1 from surprise.calendars c where c.id = calendar_id and c.user_id = (select auth.uid()))
  );
grant select, insert, update, delete on surprise.gifts to authenticated;
create trigger gifts_set_updated_at before update on surprise.gifts
  for each row execute function core.set_updated_at();

-- 開けたギフトは、贈る人でも変更・削除できない（カレンダーごと消すときの連鎖削除だけは通す）
create or replace function surprise.protect_opened_gift() returns trigger
language plpgsql set search_path = '' as $$
begin
  if old.opened_at is not null and pg_trigger_depth() = 1 then
    raise exception '開けたギフトは変更できません' using errcode = 'P0001';
  end if;
  return case when tg_op = 'DELETE' then old else new end;
end;
$$;
create trigger gifts_protect_opened before update or delete on surprise.gifts
  for each row execute function surprise.protect_opened_gift();

-- 受け取る人：カレンダーを見る。開けていないギフトは日付と「開けられるか」だけを返し、中身は返さない
create or replace function surprise.recipient_calendar(p_token uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  c surprise.calendars;
  today date;
begin
  select * into c from surprise.calendars where share_token = p_token;
  if not found then return null; end if;
  today := (now() at time zone c.timezone)::date;
  return jsonb_build_object(
    'title', c.title,
    'recipient_name', c.recipient_name,
    'color', c.color,
    'today', today,
    'gifts', coalesce((
      select jsonb_agg(
        case when g.opened_at is not null then
          jsonb_build_object('date', g.date, 'opened', true, 'opened_at', g.opened_at,
            'emoji', g.emoji, 'title', g.title, 'message', g.message, 'cards', g.cards)
        else
          jsonb_build_object('date', g.date, 'opened', false, 'ready', g.date <= today)
        end order by g.date)
      from surprise.gifts g where g.calendar_id = c.id), '[]'::jsonb)
  );
end;
$$;

-- 受け取る人：ドアを開ける。その日になっていれば開封済みにして中身を返す
create or replace function surprise.open_gift(p_token uuid, p_date date) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  c surprise.calendars;
  g surprise.gifts;
begin
  select * into c from surprise.calendars where share_token = p_token;
  if not found then raise exception 'カレンダーが見つかりません' using errcode = 'P0002'; end if;
  if p_date > (now() at time zone c.timezone)::date then
    raise exception 'まだ開けられません' using errcode = 'P0001';
  end if;
  update surprise.gifts set opened_at = now()
    where calendar_id = c.id and date = p_date and opened_at is null;
  select * into g from surprise.gifts where calendar_id = c.id and date = p_date;
  if not found then raise exception 'この日のギフトはありません' using errcode = 'P0002'; end if;
  return jsonb_build_object('date', g.date, 'opened', true, 'opened_at', g.opened_at,
    'emoji', g.emoji, 'title', g.title, 'message', g.message, 'cards', g.cards);
end;
$$;

revoke all on function surprise.recipient_calendar(uuid) from public;
revoke all on function surprise.open_gift(uuid, date) from public;
grant execute on function surprise.recipient_calendar(uuid) to anon, authenticated;
grant execute on function surprise.open_gift(uuid, date) to anon, authenticated;

-- 推しノートに入れていたギフトを引っ越す（1回だけ。推しごとに1つのカレンダーにする）
-- 2026-02-30 のような存在しない日付は 1 件でもあると全体が止まるので、読めない日付は飛ばす
create function pg_temp.try_date(t text) returns date language plpgsql immutable as $f$
begin
  if t !~ '^\d{4}-\d{2}-\d{2}$' then return null; end if;
  return t::date;
exception when others then
  return null;
end;
$f$;

do $$
declare
  r record;
  cal uuid;
begin
  if to_regclass('oshi.oshis') is null then return; end if;
  for r in
    select o.id, o.user_id, o.data from oshi.oshis o
    where jsonb_typeof(o.data->'gifts') = 'array' and jsonb_array_length(o.data->'gifts') > 0
  loop
    insert into surprise.calendars (user_id, title, recipient_name, color, gift_lock)
    values (r.user_id, coalesce(nullif(r.data->>'name', ''), 'だれか') || 'へのドア',
            coalesce(r.data->>'name', ''), coalesce(r.data->>'color', '#ff6fa8'),
            case when jsonb_typeof(r.data->'giftLock') = 'object' then r.data->'giftLock' end)
    returning id into cal;
    insert into surprise.gifts (user_id, calendar_id, date, emoji, title, message, cards, opened_at)
    select distinct on (pg_temp.try_date(g->>'date'))
      r.user_id, cal, pg_temp.try_date(g->>'date'), coalesce(g->>'emoji', '🎁'), coalesce(g->>'title', ''),
      coalesce(g->>'message', ''), coalesce(g->'cards', '[]'::jsonb),
      case when jsonb_typeof(g->'openedAt') = 'number' then to_timestamp((g->>'openedAt')::double precision / 1000) end
    from jsonb_array_elements(r.data->'gifts') g
    where pg_temp.try_date(g->>'date') is not null
      and not coalesce(r.data->'giftTombstones', '[]'::jsonb) ? (g->>'id')
    order by pg_temp.try_date(g->>'date');
  end loop;
end;
$$;

-- 忘れずに: 本番反映後に Integrations > Data API > Settings > Exposed schemas で surprise にチェック
--          Authentication > URL Configuration > Redirect URLs にアプリのURLを追加
