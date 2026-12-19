-- サプライズカレンダー：受け取る人が自分でお菓子箱の見た目を選べるようにする（贈る側が設定でオンにしたときだけ）
alter table surprise.calendars
  add column if not exists box_pick boolean not null default false;

-- 以前からの曜日つきカレンダー（plain=ノーマル）も見た目として選べるようにする
alter table surprise.calendars drop constraint if exists calendars_box_style_check;
alter table surprise.calendars add constraint calendars_box_style_check
  check (box_style in ('mix', 'arch', 'round', 'present', 'plain'));

-- 受け取る人にも「選べるかどうか」を渡す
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
  return res || jsonb_build_object('doors_total', total, 'doors_opened', opened, 'box_style', c.box_style, 'box_pick', c.box_pick);
end;
$$;

-- 受け取る人が見た目を選ぶ。贈る側がオンにしているカレンダーだけ、決まった5種類だけ
create or replace function surprise.set_box_style(p_token uuid, p_style text) returns text
language plpgsql security definer set search_path = '' as $$
declare
  c surprise.calendars;
begin
  if p_style is null or p_style not in ('mix', 'arch', 'round', 'present', 'plain') then
    raise exception 'その見た目はえらべません' using errcode = '22023';
  end if;
  select * into c from surprise.calendars where share_token = p_token for update;
  if not found then raise exception 'カレンダーが見つかりません' using errcode = 'P0002'; end if;
  if not c.box_pick then raise exception '見た目はえらべません' using errcode = 'P0001'; end if;
  update surprise.calendars set box_style = p_style where id = c.id;
  return p_style;
end;
$$;

revoke all on function surprise.set_box_style(uuid, text) from public;
grant execute on function surprise.set_box_style(uuid, text) to anon, authenticated, service_role;
