-- 開け方を追加：shake ふる / envelope 封筒 / key 鍵 / balloon 風船 / gacha ガチャ / frost くもりガラス
-- ミニゲーム：memory 神経衰弱 / catch ハートキャッチ / slide スライドパズル / timing タイミング
--           whack もぐらたたき / maze 迷路 / numbers 数字タッチ / simon 順番おぼえ
-- どれも開ける前後の見せ方だけで、中身が届くのは今までどおり open_gift を呼んだとき
alter table surprise.gifts drop constraint gifts_reveal_check;
alter table surprise.gifts add constraint gifts_reveal_check
  check (reveal in ('', 'scratch', 'ribbon', 'quiz', 'shake', 'envelope', 'key', 'balloon', 'gacha', 'frost',
                    'memory', 'catch', 'slide', 'timing', 'whack', 'maze', 'numbers', 'simon'));
