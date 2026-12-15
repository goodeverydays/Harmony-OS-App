-- Reference schema from Database.ets
PRAGMA foreign_keys=ON;

CREATE TABLE IF NOT EXISTS users (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  username TEXT NOT NULL UNIQUE COLLATE NOCASE,
  salt BLOB NOT NULL, password_hash BLOB NOT NULL
);

CREATE TABLE IF NOT EXISTS favorites (
  user_id INTEGER NOT NULL REFERENCES users(id),
  product_id INTEGER NOT NULL,
  PRIMARY KEY(user_id, product_id)
);

CREATE TABLE IF NOT EXISTS recent_views (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  user_id INTEGER NOT NULL REFERENCES users(id),
  product_id INTEGER NOT NULL,
  UNIQUE(user_id, product_id)
);

CREATE TABLE IF NOT EXISTS cart (
  user_id INTEGER NOT NULL REFERENCES users(id),
  product_id INTEGER NOT NULL,
  quantity INTEGER NOT NULL CHECK(quantity > 0),
  selected INTEGER NOT NULL DEFAULT 1 CHECK(selected IN (0,1)),
  PRIMARY KEY(user_id, product_id)
);

CREATE TABLE IF NOT EXISTS addresses (
  id INTEGER PRIMARY KEY AUTOINCREMENT, user_id INTEGER NOT NULL REFERENCES users(id),
  recipient TEXT NOT NULL, phone TEXT NOT NULL, detail TEXT NOT NULL,
  is_default INTEGER NOT NULL DEFAULT 0 CHECK(is_default IN (0,1))
);

CREATE UNIQUE INDEX IF NOT EXISTS idx_default_address ON addresses(user_id) WHERE is_default=1;

CREATE TABLE IF NOT EXISTS orders (
  id INTEGER PRIMARY KEY AUTOINCREMENT, user_id INTEGER NOT NULL REFERENCES users(id),
  order_no TEXT NOT NULL UNIQUE, total INTEGER NOT NULL CHECK(total > 0),
  status TEXT NOT NULL CHECK(status IN ('待付款','待收货','已完成','已取消')),
  recipient TEXT NOT NULL, phone TEXT NOT NULL, address TEXT NOT NULL, created_at INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS order_events (
  id INTEGER PRIMARY KEY AUTOINCREMENT, order_id INTEGER NOT NULL REFERENCES orders(id),
  status TEXT NOT NULL CHECK(status IN ('待收货','已完成','已取消')),
  occurred_at INTEGER NOT NULL,
  UNIQUE(order_id, status)
);

CREATE INDEX IF NOT EXISTS idx_orders_user ON orders(user_id,id);

CREATE TABLE IF NOT EXISTS order_items (
  id INTEGER PRIMARY KEY AUTOINCREMENT, order_id INTEGER NOT NULL REFERENCES orders(id),
  product_id INTEGER NOT NULL, name TEXT NOT NULL,
  price INTEGER NOT NULL CHECK(price > 0), quantity INTEGER NOT NULL CHECK(quantity > 0),
  UNIQUE(order_id,product_id)
);

CREATE TABLE IF NOT EXISTS reviews (
  id INTEGER PRIMARY KEY AUTOINCREMENT, order_item_id INTEGER NOT NULL UNIQUE REFERENCES order_items(id),
  rating INTEGER NOT NULL CHECK(rating BETWEEN 1 AND 5), content TEXT NOT NULL, created_at INTEGER NOT NULL
);
