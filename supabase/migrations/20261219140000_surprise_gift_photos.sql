-- 手紙といっしょに写真を入れられるようにする
-- gifts.photos : 写真（data URL）の配列。開けるまで受け取る人には届かない（今までの中身と同じ扱い）
-- ひみつの扉も calendars.secret->'photos' に写真を持てる
alter table surprise.gifts add column photos jsonb not null default '[]'::jsonb
  check (jsonb_typeof(photos) = 'array' and jsonb_array_length(photos) <= 6);

create or replace function surprise.recipient_extras(c surprise.calendars) returns jsonb
language plpgsql stable set search_path = '' as $$
declare
  total int;
  opened int;
  all_done boolean;
  n int;
  pieces jsonb;
  res jsonb := '{}'::jsonb;
begin
  select count(*), count(opened_at) into total, opened
    from surprise.gifts where calendar_id = c.id and (active or opened_at is not null);
  all_done := total > 0 and opened = total;
  if jsonb_typeof(c.puzzle->'pieces') = 'array' and jsonb_array_length(c.puzzle->'pieces') > 0 then
    n := jsonb_array_length(c.puzzle->'pieces');
    -- 扉の数よりピースが多くても少なくても、開けた割合で見せる。全部開けたら全部
    pieces := coalesce((
      select jsonb_agg(p.v order by p.k)
      from jsonb_array_elements(c.puzzle->'pieces') with ordinality p(v, k)
      where all_done or p.k <= (case when total = 0 then 0 else (n * opened) / total end)), '[]'::jsonb);
    res := res || jsonb_build_object('puzzle', jsonb_build_object(
      'w', c.puzzle->'w', 'h', c.puzzle->'h', 'cols', c.puzzle->'cols', 'rows', c.puzzle->'rows',
      'total', n, 'pieces', pieces));
  end if;
  if c.secret is not null then
    res := res || jsonb_build_object('secret',
      case when c.secret_opened_at is not null then
        jsonb_build_object('opened', true, 'emoji', c.secret->'emoji', 'title', c.secret->'title',
          'message', c.secret->'message', 'cards', coalesce(c.secret->'cards', '[]'::jsonb),
          'photos', coalesce(c.secret->'photos', '[]'::jsonb))
      else jsonb_build_object('opened', false, 'ready', all_done) end);
  end if;
  return res || jsonb_build_object('doors_total', total, 'doors_opened', opened);
end;
$$;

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
          || case when g.reveal = 'quiz' and g.date <= today then
               jsonb_build_object('quiz', jsonb_build_object('q', coalesce(g.quiz->>'q', ''), 'hint', coalesce(g.quiz->>'hint', '')))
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
  if g.opened_at is null and g.reveal = 'quiz' and jsonb_typeof(g.quiz->'a') = 'array'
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

create or replace function surprise.open_secret(p_token uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  c surprise.calendars;
  total int;
  opened int;
  today date;
begin
  select * into c from surprise.calendars where share_token = p_token for update;
  if not found or c.secret is null then raise exception 'ひみつの扉はありません' using errcode = 'P0002'; end if;
  if c.secret_opened_at is null then
    select count(*), count(opened_at) into total, opened
      from surprise.gifts where calendar_id = c.id and (active or opened_at is not null);
    if total = 0 or opened < total then
      raise exception 'まだ開けられません' using errcode = 'P0001';
    end if;
    update surprise.calendars set secret_opened_at = now() where id = c.id returning * into c;
  end if;
  today := (c.secret_opened_at at time zone c.timezone)::date;
  insert into surprise.tickets (user_id, calendar_id, gift_date, card_id, name, emoji, style)
  select c.user_id, c.id, today, 'secret:' || (x->>'id'), coalesce(nullif(x->>'brand', ''), 'チケット'),
    coalesce(nullif(c.secret->>'emoji', ''), '🗝️'),
    case when x->>'style' ~ '^[a-z]{1,12}$' then x->>'style' else '' end
  from jsonb_array_elements(coalesce(c.secret->'cards', '[]'::jsonb)) x
  where coalesce((x->>'ticket')::boolean, false) and coalesce(x->>'id', '') <> ''
  on conflict (calendar_id, gift_date, card_id) do nothing;
  return jsonb_build_object('opened', true, 'emoji', c.secret->'emoji', 'title', c.secret->'title',
    'message', c.secret->'message', 'cards', coalesce(c.secret->'cards', '[]'::jsonb),
    'photos', coalesce(c.secret->'photos', '[]'::jsonb), 'date', today);
end;
$$;
