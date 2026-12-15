#!/bin/sh
set -eu
# The maintenance job alone mounts the MySQL socket and holds bootstrap credentials.
root_sql() {
  MYSQL_PWD="$MYSQL_ROOT_PASSWORD" mysql --protocol=socket -uroot
}
migrate() {
  MYSQL_PWD="$MIGRATION_PASSWORD" mysql -hmysql -umall_migrate "$1"
}
for secret in "$MIGRATION_PASSWORD" "$BUYER_PASSWORD" "$SELLER_PASSWORD" "$ADMIN_PASSWORD" "$COMMERCE_PASSWORD" "$ISSUER_PASSWORD"; do
  case "$secret" in *[!a-f0-9]*|'') exit 1;; esac
  [ "${#secret}" -ge 32 ] || exit 1
done
root_sql <<SQL
CREATE USER IF NOT EXISTS 'mall_migrate'@'%' IDENTIFIED BY '$MIGRATION_PASSWORD';
CREATE USER IF NOT EXISTS 'mall_issuer'@'%' IDENTIFIED BY '$ISSUER_PASSWORD';
SQL
for role in buyer seller admin commerce; do
  case "$role" in
    buyer) pass=$BUYER_PASSWORD;;
    seller) pass=$SELLER_PASSWORD;;
    admin) pass=$ADMIN_PASSWORD;;
    commerce) pass=$COMMERCE_PASSWORD;;
  esac
  schema=${role}_auth
  if [ "$role" = commerce ]; then schema=commerce; fi
  root_sql <<SQL
CREATE DATABASE IF NOT EXISTS $schema CHARACTER SET utf8mb4;
CREATE USER IF NOT EXISTS 'mall_$role'@'%' IDENTIFIED BY '$pass';
GRANT CREATE, ALTER, INDEX, REFERENCES, SELECT ON $schema.* TO 'mall_migrate'@'%';
SQL
  if [ "$role" = commerce ]; then
    root_sql <<SQL
GRANT SELECT ON commerce.* TO 'mall_commerce'@'%';
SQL
    continue
  fi
  migrate "$schema" < /migrations/auth.sql
  root_sql <<SQL
USE $schema;
CREATE TRIGGER IF NOT EXISTS revoke_banned_sessions AFTER UPDATE ON users
FOR EACH ROW UPDATE sessions SET revoked_at=UTC_TIMESTAMP()
 WHERE NEW.status='banned' AND OLD.status<>'banned' AND user_id=NEW.id AND revoked_at IS NULL;
GRANT SELECT, INSERT ON $schema.users TO 'mall_$role'@'%';
GRANT SELECT, INSERT, UPDATE(revoked_at) ON $schema.sessions TO 'mall_$role'@'%';
SQL
done
migrate admin_auth < /migrations/admin.sql
root_sql <<SQL
GRANT SELECT, UPDATE(used_by,used_at) ON admin_auth.invites TO 'mall_admin'@'%';
GRANT INSERT ON admin_auth.invites TO 'mall_issuer'@'%';
SQL
