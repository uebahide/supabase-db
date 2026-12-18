-- チケットのデザイン：カードの style（a〜g など）をチケットにも持たせ、受け取る人にも返す。
-- 空のときはアプリ側で既定のデザインにする。
alter table surprise.tickets add column style text not null default '';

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
  insert into surprise.tickets (user_id, calendar_id, gift_date, card_id, name, emoji, style)
  select g.user_id, c.id, g.date, x->>'id', coalesce(nullif(x->>'brand', ''), 'チケット'), g.emoji,
    case when x->>'style' ~ '^[a-z]{1,12}$' then x->>'style' else '' end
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
      'gift_date', t.gift_date, 'style', t.style) order by t.gift_date, t.created_at)
    from surprise.tickets t where t.calendar_id = c.id and t.used_at is null), '[]'::jsonb);
end;
$$;

revoke all on function surprise.recipient_tickets(uuid) from public;
grant execute on function surprise.recipient_tickets(uuid) to anon, authenticated, service_role;
