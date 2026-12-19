-- サプライズカレンダー：カレンダーを推しノートの推しと結びつける
-- 推しの誕生日・記念日は推しノート（oshi.oshis.data）からその都度読むので、ここでは推しの id だけ持つ。
-- 推しを消したら結びつきだけ外れる。

alter table surprise.calendars
  add column if not exists oshi_id uuid references oshi.oshis (id) on delete set null;

create index if not exists calendars_oshi_id_idx on surprise.calendars (oshi_id);
