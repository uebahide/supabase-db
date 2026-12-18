-- 日付ごとにギフトをオン・オフできるようにする
-- オフ（active = false）の日は、受け取る人のカレンダーに出ず、開けることもできない。
-- 開封済みのギフトは変更できない（既存のトリガー）ので、オフにはできず、そのまま見え続ける。
alter table surprise.gifts add column active boolean not null default true;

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
      from surprise.gifts g where g.calendar_id = c.id and (g.active or g.opened_at is not null)), '[]'::jsonb)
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
    where calendar_id = c.id and date = p_date and opened_at is null and active;
  select * into g from surprise.gifts
    where calendar_id = c.id and date = p_date and (active or opened_at is not null);
  if not found then raise exception 'この日のギフトはありません' using errcode = 'P0002'; end if;
  return jsonb_build_object('date', g.date, 'opened', true, 'opened_at', g.opened_at,
    'emoji', g.emoji, 'title', g.title, 'message', g.message, 'cards', g.cards);
end;
$$;

