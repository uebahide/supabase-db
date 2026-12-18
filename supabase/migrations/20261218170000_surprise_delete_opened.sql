-- 開けた扉も、贈る人が準備画面から消せるようにする（書き換えは今までどおりできない）
drop trigger gifts_protect_opened on surprise.gifts;
create trigger gifts_protect_opened before update on surprise.gifts
  for each row execute function surprise.protect_opened_gift();
