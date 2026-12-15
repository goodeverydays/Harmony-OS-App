CREATE TABLE IF NOT EXISTS invites (
  digest BINARY(32) PRIMARY KEY,
  bound_email VARCHAR(254) CHARACTER SET ascii COLLATE ascii_bin,
  expires_at DATETIME NOT NULL,
  used_by BIGINT UNSIGNED UNIQUE,
  used_at DATETIME NULL,
  FOREIGN KEY (used_by) REFERENCES users(id),
  CHECK ((used_by IS NULL) = (used_at IS NULL))
) ENGINE=InnoDB;
