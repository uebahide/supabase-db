-- サプライズカレンダーの MCP（サーバー側から secret key で接続）が surprise スキーマを読み書きできるようにする
-- service_role は RLS を通らないので、MCP のコード側で MCP_USER_ID のデータだけに絞っている
grant usage on schema surprise to service_role;
grant select, insert, update, delete on all tables in schema surprise to service_role;
grant execute on all functions in schema surprise to service_role;
alter default privileges in schema surprise grant select, insert, update, delete on tables to service_role;
alter default privileges in schema surprise grant execute on functions to service_role;
