CREATE TABLE IF NOT EXISTS favorites (
 buyer_id BIGINT UNSIGNED NOT NULL, product_id BIGINT UNSIGNED NOT NULL,
 created_at DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
 PRIMARY KEY(buyer_id,product_id), FOREIGN KEY(product_id) REFERENCES products(id)
) ENGINE=InnoDB;

CREATE TABLE IF NOT EXISTS recent_views (
 id BIGINT PRIMARY KEY AUTO_INCREMENT,
 buyer_id BIGINT UNSIGNED NOT NULL, product_id BIGINT UNSIGNED NOT NULL,
 UNIQUE(buyer_id,product_id), INDEX(buyer_id,id), FOREIGN KEY(product_id) REFERENCES products(id)
) ENGINE=InnoDB;

CREATE TABLE IF NOT EXISTS reviews (
 seller_order_id BIGINT NOT NULL, product_id BIGINT UNSIGNED NOT NULL,
 rating TINYINT NOT NULL CHECK(rating BETWEEN 1 AND 5),
 comment VARCHAR(500) NOT NULL,
 created_at DATETIME(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
 PRIMARY KEY(seller_order_id,product_id), INDEX(product_id,created_at),
 FOREIGN KEY(seller_order_id,product_id) REFERENCES order_items(seller_order_id,product_id)
) ENGINE=InnoDB;
