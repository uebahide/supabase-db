-- 推しノートのカレンダーを止める直前に、もう一度ギフトを同期する
-- （12/8 の引っ越し後に推しノート側で開けたドア・書き換えたギフトを surprise に反映する）
-- 新しいアプリ側で開封済みのギフトは変更しない。何度流しても同じ結果になる。

create or replace function pg_temp.try_date(t text) returns date language plpgsql immutable as $f$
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
  nm text;
begin
  if to_regclass('oshi.oshis') is null then return; end if;
  for r in
    select o.id, o.user_id, o.data from oshi.oshis o
    where jsonb_typeof(o.data->'gifts') = 'array'   -- 空になった推しも、消したギフトを反映するために含める
  loop
    nm := coalesce(r.data->>'name', '');
    -- 12/8 の引っ越しで作ったカレンダー（同じ持ち主・同じ名前）を探す。なければ作る
    select c.id into cal from surprise.calendars c
    where c.user_id = r.user_id and c.recipient_name = nm
      and c.title = coalesce(nullif(nm, ''), 'だれか') || 'へのドア'
    order by c.created_at limit 1;
    if cal is null then
      if jsonb_array_length(r.data->'gifts') = 0 then continue; end if;
      insert into surprise.calendars (user_id, title, recipient_name, color)
      values (r.user_id, coalesce(nullif(nm, ''), 'だれか') || 'へのドア', nm, coalesce(r.data->>'color', '#ff6fa8'))
      returning id into cal;
    end if;

    if jsonb_typeof(r.data->'giftLock') = 'object' then
      update surprise.calendars set gift_lock = r.data->'giftLock' where id = cal;
    end if;

    -- 推しノートのギフトを上書き（新アプリで開封済みのものはそのまま）
    insert into surprise.gifts (user_id, calendar_id, date, emoji, title, message, cards, opened_at)
    select distinct on (pg_temp.try_date(g->>'date'))
      r.user_id, cal, pg_temp.try_date(g->>'date'), coalesce(g->>'emoji', '🎁'), coalesce(g->>'title', ''),
      coalesce(g->>'message', ''), coalesce(g->'cards', '[]'::jsonb),
      case when jsonb_typeof(g->'openedAt') = 'number' then to_timestamp((g->>'openedAt')::double precision / 1000) end
    from jsonb_array_elements(r.data->'gifts') g
    where pg_temp.try_date(g->>'date') is not null
      and not coalesce(r.data->'giftTombstones', '[]'::jsonb) ? (g->>'id')
    order by pg_temp.try_date(g->>'date')
    on conflict (calendar_id, date) do update
      set emoji = excluded.emoji, title = excluded.title, message = excluded.message,
          cards = excluded.cards, opened_at = excluded.opened_at
      where surprise.gifts.opened_at is null;

    -- 推しノートで消したギフト（まだ開けていないもの）は消す
    delete from surprise.gifts s
    where s.calendar_id = cal and s.opened_at is null
      and not exists (
        select 1 from jsonb_array_elements(r.data->'gifts') g
        where pg_temp.try_date(g->>'date') = s.date
          and not coalesce(r.data->'giftTombstones', '[]'::jsonb) ? (g->>'id')
      );
  end loop;
end;
$$;
