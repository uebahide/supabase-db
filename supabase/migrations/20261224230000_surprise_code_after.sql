-- サプライズカレンダー：扉の演出（ミニゲームなど）のあとに、もう一つ合言葉（認証番号）を入れないと開かない扉
-- gifts.quiz に "after": true を入れると、reveal が quiz 以外でも合言葉を確かめる（受け取る画面では演出のあとに聞く）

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
            'emoji', g.emoji, 'title', g.title, 'message', g.message, 'cards', g.cards, 'effect', g.effect,
            'photos', g.photos)
        else
          jsonb_build_object('date', g.date, 'opened', false, 'ready', g.date <= today, 'reveal', g.reveal)
          || case when (g.reveal = 'quiz' or coalesce((g.quiz->>'after')::boolean, false)) and g.date <= today then
               jsonb_build_object('quiz', jsonb_build_object('q', coalesce(g.quiz->>'q', ''), 'hint', coalesce(g.quiz->>'hint', ''), 'after', coalesce((g.quiz->>'after')::boolean, false)))
             else '{}'::jsonb end
        end order by g.date)
      from surprise.gifts g where g.calendar_id = c.id and (g.active or g.opened_at is not null)), '[]'::jsonb)
  ) || surprise.recipient_extras(c);
end;
$$;

create or replace function surprise.open_gift(p_token uuid, p_date date, p_answer text default null) returns jsonb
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
  select * into g from surprise.gifts
    where calendar_id = c.id and date = p_date and (active or opened_at is not null);
  if not found then raise exception 'この日のギフトはありません' using errcode = 'P0002'; end if;
  if g.opened_at is null and (g.reveal = 'quiz' or coalesce((g.quiz->>'after')::boolean, false)) and jsonb_typeof(g.quiz->'a') = 'array'
     and jsonb_array_length(g.quiz->'a') > 0
     and not exists (
       select 1 from jsonb_array_elements_text(g.quiz->'a') a
       where surprise.norm_answer(a) <> '' and surprise.norm_answer(a) = surprise.norm_answer(p_answer)) then
    raise exception '合言葉がちがいます' using errcode = 'P0001';
  end if;
  update surprise.gifts set opened_at = now()
    where id = g.id and opened_at is null and active
    returning * into g;
  if not found then
    select * into g from surprise.gifts where calendar_id = c.id and date = p_date;
  end if;
  insert into surprise.tickets (user_id, calendar_id, gift_date, card_id, name, emoji, style)
  select g.user_id, c.id, g.date, x->>'id', coalesce(nullif(x->>'brand', ''), 'チケット'), g.emoji,
    case when x->>'style' ~ '^[a-z]{1,12}$' then x->>'style' else '' end
  from jsonb_array_elements(g.cards) x
  where coalesce((x->>'ticket')::boolean, false) and coalesce(x->>'id', '') <> ''
  on conflict (calendar_id, gift_date, card_id) do nothing;
  return jsonb_build_object('date', g.date, 'opened', true, 'opened_at', g.opened_at,
    'emoji', g.emoji, 'title', g.title, 'message', g.message, 'cards', g.cards, 'effect', g.effect,
    'photos', g.photos);
end;
$$;
