-- QRチケット：ギフトのカードに ticket: true が付いていると、扉を開けたときにチケットが1枚発行される。
-- 受け取る人は「わたしのチケット」で未使用のものだけを見られ、QR（推測できない code）を見せて使う。
-- 使用済みにできるのは贈る人（ログイン本人）だけ。使用済みは受け取る人の一覧から消える。
create table surprise.tickets (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users (id) on delete cascade,
  calendar_id uuid not null references surprise.calendars (id) on delete cascade,
  gift_date date not null,
  card_id text not null,
  name text not null default '',
  emoji text not null default '🎟️',
  code text not null unique default replace(gen_random_uuid()::text, '-', '') || replace(gen_random_uuid()::text, '-', ''),
  used_at timestamptz,        -- 贈る人が使用済みにした時刻
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (calendar_id, gift_date, card_id)
);
create index on surprise.tickets (user_id);
alter table surprise.tickets enable row level security;
create policy "tickets_own" on surprise.tickets for all to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
grant select, update, delete on surprise.tickets to authenticated;
grant select, insert, update, delete on surprise.tickets to service_role;
create trigger tickets_set_updated_at before update on surprise.tickets
  for each row execute function core.set_updated_at();

-- 扉を開けたら、そのギフトのチケットを発行する（何度呼ばれても1枚ずつ）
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
    where calendar_id = c.id and date = p_date and opened_at is null and active;
  select * into g from surprise.gifts
    where calendar_id = c.id and date = p_date and (active or opened_at is not null);
  if not found then raise exception 'この日のギフトはありません' using errcode = 'P0002'; end if;
  insert into surprise.tickets (user_id, calendar_id, gift_date, card_id, name, emoji)
  select g.user_id, c.id, g.date, x->>'id', coalesce(nullif(x->>'brand', ''), 'チケット'), g.emoji
  from jsonb_array_elements(g.cards) x
  where coalesce((x->>'ticket')::boolean, false) and coalesce(x->>'id', '') <> ''
  on conflict (calendar_id, gift_date, card_id) do nothing;
  return jsonb_build_object('date', g.date, 'opened', true, 'opened_at', g.opened_at,
    'emoji', g.emoji, 'title', g.title, 'message', g.message, 'cards', g.cards);
end;
$$;

-- 受け取る人：まだ使っていないチケットの一覧
create or replace function surprise.recipient_tickets(p_token uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare
  c surprise.calendars;
begin
  select * into c from surprise.calendars where share_token = p_token;
  if not found then return '[]'::jsonb; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('code', t.code, 'name', t.name, 'emoji', t.emoji,
      'gift_date', t.gift_date) order by t.gift_date, t.created_at)
    from surprise.tickets t where t.calendar_id = c.id and t.used_at is null), '[]'::jsonb);
end;
$$;

revoke all on function surprise.recipient_tickets(uuid) from public;
grant execute on function surprise.recipient_tickets(uuid) to anon, authenticated, service_role;
