#!/usr/bin/env python3
"""Parse Project Order SQL migrations with PostgreSQL's grammar (no DB writes)."""
from pathlib import Path
import sys

try:
    from pglast import parse_sql
except ImportError as exc:
    raise SystemExit("Install pglast before running this check: python -m pip install pglast") from exc

migration_paths = [
    Path("supabase/migrations/20261216150000_project_order_schema_payroll.sql"),
    Path("supabase/migrations/20261216160000_project_order_atomic_hpp.sql"),
]
failed = False
for path in migration_paths:
    if not path.is_file():
        print(f"FAIL: missing migration {path}")
        failed = True
        continue
    sql = path.read_text(encoding="utf-8")
    try:
        statements = parse_sql(sql)
        print(f"PASS: PostgreSQL grammar parsed {path} ({len(statements)} top-level statements)")
    except Exception as exc:
        print(f"FAIL: PostgreSQL grammar error in {path}: {exc}")
        failed = True

if failed:
    sys.exit(1)
