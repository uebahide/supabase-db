-- サプライズカレンダー：受け取る人の画面の「お菓子箱」の見た目を選べるようにする
-- mix=いろいろな大きさ / arch=上が丸い観音開きの扉 / round=まるい窓 / present=小さなプレゼント
alter table surprise.calendars
  add column if not exists box_style text not null default 'mix'
  check (box_style in ('mix', 'arch', 'round', 'present'));

-- 受け取る人にも見た目の種類だけ渡す（recipient_calendar が使う）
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
  return res || jsonb_build_object('doors_total', total, 'doors_opened', opened, 'box_style', c.box_style);
end;
$$;
