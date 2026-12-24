# 資料庫規則測試（本機 PostgreSQL 16 以上）

```
createuser -s 自己; psql postgres -c "create role anon" -c "create role authenticated"
createdb t; psql t -f dev/pgtest/stub.sql; psql t -f db/schema.sql; psql t -f dev/pgtest/seed.sql
psql t -f dev/pgtest/t_案管理者權限.sql     # NOTICE 都應該是「ok … blocked」
psql t -f dev/pgtest/t_28_速度與防呆.sql    # NOTICE 都應該是 ok，沒有 BAD
```
stub.sql 用 `test.uid` 模擬 `auth.uid()`，並建立最小的 auth、storage schema。
