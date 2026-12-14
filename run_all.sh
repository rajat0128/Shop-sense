#!/usr/bin/env bash
# Builds the ShopSense database from scratch and runs every script in order.
# Usage:  ./run_all.sh [database_name]        (default: shopsense_db)
# Connection settings come from the usual PG* env vars (PGHOST, PGUSER, PGPASSWORD...).
set -euo pipefail
DB="${1:-shopsense_db}"
cd "$(dirname "$0")/sql"

createdb "$DB" 2>/dev/null || echo "Database $DB already exists — rebuilding schema."
mkdir -p ../output

for f in 01_schema.sql 02_seed_data.sql 03_functions_triggers.sql 04_views.sql \
         05_analytics_queries.sql 06_performance_tuning.sql 07_data_quality_checks.sql 08_trigger_tests.sql; do
  echo ">> $f"
  psql -d "$DB" -v ON_ERROR_STOP=1 -q -P pager=off -f "$f" > "../output/${f%.sql}.txt" 2>&1
done
echo "Done. Query results are in ./output/"
