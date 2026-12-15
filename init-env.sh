#!/bin/sh
set -eu
umask 077
set -C
{
  for key in MYSQL_ROOT_PASSWORD MIGRATION_PASSWORD ISSUER_PASSWORD BUYER_PASSWORD SELLER_PASSWORD ADMIN_PASSWORD COMMERCE_PASSWORD RABBIT_PASSWORD JWT_KEY CODE_KEY; do
    value=$(openssl rand -hex 32)
    printf '%s=%s\n' "$key" "$value"
  done
} > .env
