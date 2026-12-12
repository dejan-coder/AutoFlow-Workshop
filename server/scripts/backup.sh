#!/usr/bin/env bash
# Egen kopia av databasen, utöver molnleverantörens automatiska backup.
# Kräver pg_dump (PostgreSQL 16 eller nyare) på datorn där skriptet körs.
#
#   DATABASE_URL='postgres://...' ./server/scripts/backup.sh [mapp]
#
# Återställning (skriver över innehållet i måldatabasen!):
#   pg_restore --clean --if-exists --no-owner --no-acl -d "$DATABASE_URL" autoflow-ÅÅÅÅMMDD-TTMM.dump
set -euo pipefail

: "${DATABASE_URL:?Sätt DATABASE_URL till databasens adress}"
dir="${1:-backups}"
mkdir -p "$dir"
file="$dir/autoflow-$(date +%Y%m%d-%H%M).dump"

pg_dump --format=custom --no-owner --no-acl --file="$file" "$DATABASE_URL"
echo "Backup sparad: $file ($(du -h "$file" | cut -f1))"
