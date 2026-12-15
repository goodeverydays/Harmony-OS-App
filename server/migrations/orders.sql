CREATE TABLE IF NOT EXISTS orders (
 id BIGINT PRIMARY KEY AUTO_INCREMENT,
 buyer_id BIGINT UNSIGNED NOT NULL,
 buyer_epoch BIGINT UNSIGNED NOT NULL,
 total_cents BIGINT NOT NULL CHECK(total_cents>0),
 status ENUM('pending','processing','partial_invalid','invalid','completed','cancelled') NOT NULL DEFAULT 'pending',
 recipient VARCHAR(40) NOT NULL, phone CHAR(11) NOT NULL, address VARCHAR(200) NOT NULL,
 created_at DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
 expires_at DATETIME(6) NOT NULL,
 paid_at DATETIME(6), cancelled_at DATETIME(6),
 INDEX(buyer_id,id), INDEX(status,expires_at)
) ENGINE=InnoDB;

CREATE TABLE IF NOT EXISTS seller_orders (
 id BIGINT PRIMARY KEY AUTO_INCREMENT,
 order_id BIGINT NOT NULL,
 seller_id BIGINT UNSIGNED NOT NULL,
 seller_epoch BIGINT UNSIGNED NOT NULL,
 total_cents BIGINT NOT NULL CHECK(total_cents>0),
 status ENUM('pending','paid','shipped','completed','invalid','cancelled') NOT NULL DEFAULT 'pending',
 tracking VARCHAR(100), shipped_at DATETIME(6), received_at DATETIME(6), invalid_at DATETIME(6),
 UNIQUE(order_id,seller_id), INDEX(seller_id,id),
 FOREIGN KEY(order_id) REFERENCES orders(id)
) ENGINE=InnoDB;

CREATE TABLE IF NOT EXISTS order_items (
 seller_order_id BIGINT NOT NULL,
 product_id BIGINT UNSIGNED NOT NULL,
 name VARCHAR(100) NOT NULL, price_cents BIGINT NOT NULL,
 quantity INT NOT NULL CHECK(quantity BETWEEN 1 AND 999),
 PRIMARY KEY(seller_order_id,product_id), INDEX(product_id),
 FOREIGN KEY(seller_order_id) REFERENCES seller_orders(id),
 FOREIGN KEY(product_id) REFERENCES products(id)
) ENGINE=InnoDB;

CREATE TABLE IF NOT EXISTS payments (
 order_id BIGINT PRIMARY KEY, amount_cents BIGINT NOT NULL,
 paid_at DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
 FOREIGN KEY(order_id) REFERENCES orders(id)
) ENGINE=InnoDB;

CREATE TABLE IF NOT EXISTS order_requests (
 id BIGINT PRIMARY KEY AUTO_INCREMENT, buyer_id BIGINT UNSIGNED NOT NULL,
 request_key VARBINARY(96) NOT NULL, fingerprint BINARY(32) NOT NULL,
 order_id BIGINT UNIQUE, state ENUM('queued','created','rejected','review') NOT NULL DEFAULT 'queued',
 payload JSON NOT NULL, created_at DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
 UNIQUE(buyer_id,request_key), INDEX(state,created_at),
 FOREIGN KEY(order_id) REFERENCES orders(id)
) ENGINE=InnoDB;

CREATE TABLE IF NOT EXISTS deliveries (
 kind ENUM('buyer','seller','checkout') NOT NULL,
 source_id BIGINT UNSIGNED NOT NULL,
 state ENUM('waiting','published','done','dead') NOT NULL DEFAULT 'waiting',
 failures INT NOT NULL DEFAULT 0,
 next_at DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
 finished_at DATETIME(6),
 PRIMARY KEY(kind,source_id), INDEX(state,next_at)
) ENGINE=InnoDB;

CREATE TABLE IF NOT EXISTS admission (
 lane VARCHAR(24) PRIMARY KEY, capacity INT NOT NULL CHECK(capacity BETWEEN 0 AND 1000)
) ENGINE=InnoDB;

-- Kept even when a buyer removes the last line. Recreating identical
-- lines must not revive a stale queued intent.
CREATE TABLE IF NOT EXISTS cart_versions (
 buyer_id BIGINT UNSIGNED PRIMARY KEY,
 revision BIGINT NOT NULL DEFAULT 0
) ENGINE=InnoDB;
