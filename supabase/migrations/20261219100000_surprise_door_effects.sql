-- 扉の開け方の演出・合言葉、開けるほど見えてくる写真、全部開けると出てくる「ひみつの扉」
--
-- gifts.reveal : '' ふつう / scratch こすって削る / ribbon 長押しでリボン / quiz 合言葉
-- gifts.effect : '' 紙吹雪 / snow 雪 / sparkle 金のきらめき / hearts ハート
-- gifts.quiz   : {"q": 質問, "hint": ヒント, "a": [答え, ...]}。答えは受け取る人に返さず、open_gift で確かめる
-- calendars.puzzle : {"w","h","cols","rows","pieces":[{"i": マス番号, "img": data URL}, ...]}（見える順）
--   受け取る人には、開けた扉の割合ぶんのピースだけを返す
-- calendars.secret : {"emoji","title","message","cards"}。全部の扉を開けると開けられる

alter table surprise.gifts add column reveal text not null default ''
  check (reveal in ('', 'scratch', 'ribbon', 'quiz'));
alter table surprise.gifts add column effect text not null default ''
  check (effect in ('', 'snow', 'sparkle', 'hearts'));
alter table surprise.gifts add column quiz jsonb;
alter table surprise.calendars add column puzzle jsonb;
alter table surprise.calendars add column secret jsonb;
alter table surprise.calendars add column secret_opened_at timestamptz;

-- 開けたひみつの扉は、贈る人でも書き換えられない
create or replace function surprise.protect_opened_secret() returns trigger
language plpgsql set search_path = '' as $$
begin
  if old.secret_opened_at is not null
     and (new.secret is distinct from old.secret or new.secret_opened_at is distinct from old.secret_opened_at) then
    raise exception '開けたひみつの扉は変更できません' using errcode = 'P0001';
  end if;
  return new;
end;
$$;
create trigger calendars_protect_secret before update on surprise.calendars
  for each row execute function surprise.protect_opened_secret();

-- 合言葉の答えをそろえる（全角半角・大文字小文字・空白・カタカナ/ひらがなの違いを無視）
create or replace function surprise.norm_answer(t text) returns text
language sql immutable set search_path = '' as $$
  select translate(lower(regexp_replace(normalize(coalesce(t, ''), nfkc), '[[:space:]]', '', 'g')),
    'ァアィイゥウェエォオカガキギクグケゲコゴサザシジスズセゼソゾタダチヂッツヅテデトドナニヌネノハバパヒビピフブプヘベペホボポマミムメモャヤュユョヨラリルレロヮワヰヱヲンヴヵヶ', 'ぁあぃいぅうぇえぉおかがきぎくぐけげこごさざしじすずせぜそぞただちぢっつづてでとどなにぬねのはばぱひびぴふぶぷへべぺほぼぽまみむめもゃやゅゆょよらりるれろゎわゐゑをんゔゕゖ');
$$;

-- 受け取る人に見える写真のピースと、ひみつの扉の状態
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
          'message', c.secret->'message', 'cards', coalesce(c.secret->'cards', '[]'::jsonb))
      else jsonb_build_object('opened', false, 'ready', all_done) end);
  end if;
  return res || jsonb_build_object('doors_total', total, 'doors_opened', opened);
end;
$$;
revoke all on function surprise.recipient_extras(surprise.calendars) from public, anon, authenticated;

-- 受け取る人：カレンダーを見る。開けていない扉は開け方と（その日になった合言葉の）質問だけを返す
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
            'emoji', g.emoji, 'title', g.title, 'message', g.message, 'cards', g.cards, 'effect', g.effect)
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

-- 受け取る人：ドアを開ける。合言葉の扉は答えが合っているときだけ開く
drop function surprise.open_gift(uuid, date);
create function surprise.open_gift(p_token uuid, p_date date, p_answer text default null) returns jsonb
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
    'emoji', g.emoji, 'title', g.title, 'message', g.message, 'cards', g.cards, 'effect', g.effect);
end;
$$;
revoke all on function surprise.open_gift(uuid, date, text) from public;
grant execute on function surprise.open_gift(uuid, date, text) to anon, authenticated, service_role;

-- 受け取る人：ひみつの扉を開ける。全部の扉を開けたあとだけ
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
    'message', c.secret->'message', 'cards', coalesce(c.secret->'cards', '[]'::jsonb), 'date', today);
end;
$$;
revoke all on function surprise.open_secret(uuid) from public;
grant execute on function surprise.open_secret(uuid) to anon, authenticated, service_role;
