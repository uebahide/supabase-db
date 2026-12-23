-- サプライズカレンダー：受け取る人の画面の設定（贈る人が設定で選ぶ）
-- 例：{"fall": "snow" | "hearts" | "sparkle" | "none", "theme": "auto" | "xmas" | "plain", "note": "上に出すひとこと"}
-- 中身の形はアプリ側（lib/screen）で決める。ここではオブジェクトであることと大きさだけ確かめる
alter table surprise.calendars
  add column if not exists screen jsonb not null default '{}'::jsonb;
alter table surprise.calendars drop constraint if exists calendars_screen_check;
alter table surprise.calendars add constraint calendars_screen_check
  check (jsonb_typeof(screen) = 'object' and pg_column_size(screen) < 4000);

-- 受け取る人にも画面の設定を渡す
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
  return res || jsonb_build_object('doors_total', total, 'doors_opened', opened, 'box_style', c.box_style, 'box_pick', c.box_pick, 'music', c.music, 'screen', c.screen);
end;
$$;

