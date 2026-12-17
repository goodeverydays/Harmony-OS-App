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
    migrate commerce < /migrations/commerce.sql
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

for schema in buyer_auth seller_auth; do
  migrate "$schema" < /migrations/ban.sql
  root_sql <<SQL
USE $schema;
CREATE TRIGGER IF NOT EXISTS enqueue_ban AFTER UPDATE ON users
FOR EACH ROW INSERT INTO outbox(user_id,event_type)
 SELECT NEW.id,'account.banned' WHERE NEW.status='banned' AND OLD.status<>'banned';
CREATE OR REPLACE SQL SECURITY DEFINER VIEW account_summary AS
 SELECT id,status,CONCAT(LEFT(email,1),'***@***') AS masked_email,email FROM users;
GRANT SELECT ON $schema.account_summary TO 'mall_admin'@'%';
GRANT SELECT(id,status), UPDATE(status) ON $schema.users TO 'mall_admin'@'%';
GRANT SELECT(id,status) ON $schema.users TO 'mall_commerce'@'%';
SQL
done
root_sql <<'SQL'
REVOKE IF EXISTS SELECT ON commerce.* FROM 'mall_commerce'@'%';
GRANT SELECT,INSERT,UPDATE ON commerce.products TO 'mall_commerce'@'%';
GRANT SELECT,INSERT,UPDATE,DELETE ON commerce.carts TO 'mall_commerce'@'%';
GRANT SELECT,INSERT,UPDATE,DELETE ON commerce.addresses TO 'mall_commerce'@'%';
GRANT SELECT(id,seller_id,status,price_cents,stock,revision),UPDATE(status,revision) ON commerce.products TO 'mall_admin'@'%';
GRANT SELECT,INSERT ON commerce.admin_audit TO 'mall_admin'@'%';
SQL

# Order storage
migrate commerce < /migrations/orders.sql
root_sql <<'SQL'
GRANT SELECT,INSERT,UPDATE ON commerce.cart_versions TO 'mall_commerce'@'%';
GRANT SELECT,INSERT,UPDATE ON commerce.order_requests TO 'mall_commerce'@'%';
GRANT SELECT,INSERT,UPDATE ON commerce.orders TO 'mall_commerce'@'%';
GRANT SELECT,INSERT,UPDATE ON commerce.seller_orders TO 'mall_commerce'@'%';
GRANT SELECT,INSERT ON commerce.order_items TO 'mall_commerce'@'%';
GRANT SELECT,INSERT ON commerce.payments TO 'mall_commerce'@'%';
GRANT SELECT(id,user_id,event_type) ON buyer_auth.outbox TO 'mall_commerce'@'%';
GRANT SELECT(id,user_id,event_type) ON seller_auth.outbox TO 'mall_commerce'@'%';
GRANT SELECT(id,buyer_id,total_cents,status,created_at) ON commerce.orders TO 'mall_admin'@'%';
GRANT SELECT(id,order_id,seller_id,total_cents,status) ON commerce.seller_orders TO 'mall_admin'@'%';
SQL
root_sql <<'DDL'
INSERT INTO commerce.admission(lane,capacity) VALUES('checkout',100) ON DUPLICATE KEY UPDATE lane=lane;
GRANT SELECT,UPDATE(lane) ON commerce.admission TO 'mall_commerce'@'%';
GRANT SELECT,INSERT,UPDATE ON commerce.deliveries TO 'mall_commerce'@'%';
GRANT SELECT(published_at),UPDATE(published_at) ON buyer_auth.outbox TO 'mall_commerce'@'%';
GRANT SELECT(published_at),UPDATE(published_at) ON seller_auth.outbox TO 'mall_commerce'@'%';
DDL

# Buyer engagement
migrate commerce < /migrations/engagement.sql
root_sql <<'SQL'
GRANT SELECT,INSERT,UPDATE,DELETE ON commerce.favorites TO 'mall_commerce'@'%';
GRANT SELECT,INSERT,DELETE ON commerce.recent_views TO 'mall_commerce'@'%';
GRANT SELECT,INSERT ON commerce.reviews TO 'mall_commerce'@'%';
SQL
