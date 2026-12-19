"""
run_sql.py
Executes SQL scripts (02_data_cleaning.sql, 03_business_analysis.sql,
04_views_for_powerbi.sql) against MySQL 8, or falls back automatically to
SQLite (data/olist.db) with dialect adaptation.

Captures SELECT / WITH query results and optionally exports them as CSVs to
insights/query_outputs/.
"""

from __future__ import annotations

import argparse
import os
import re
import sqlite3
import sys
from pathlib import Path
from typing import Any

import pandas as pd

PROJECT_ROOT = Path(__file__).resolve().parent.parent
SQLITE_DB_PATH = PROJECT_ROOT / "data" / "olist.db"
OUTPUT_DIR = PROJECT_ROOT / "insights" / "query_outputs"


def get_connection() -> tuple[str, Any]:
    """Connect to MySQL 8 if reachable, otherwise fall back to SQLite."""
    host = os.getenv("MYSQL_HOST", "localhost")
    port = int(os.getenv("MYSQL_PORT", "3306"))
    user = os.getenv("MYSQL_USER", "root")
    password = os.getenv("MYSQL_PASSWORD", "")
    database = os.getenv("MYSQL_DATABASE", "olist_ecommerce")

    try:
        import pymysql  # type: ignore

        conn = pymysql.connect(
            host=host,
            port=port,
            user=user,
            password=password,
            database=database,
            charset="utf8mb4",
            autocommit=False,
        )
        print(f"[DB] Using MySQL 8 ({host}:{port}/{database}).")
        return "mysql", conn
    except Exception as exc:
        if not SQLITE_DB_PATH.exists():
            raise FileNotFoundError(
                f"SQLite fallback DB not found at {SQLITE_DB_PATH}. "
                "Run 'python scripts/load_data.py' first."
            ) from exc
        print(
            f"[DB] MySQL unavailable ({exc.__class__.__name__}). "
            f"Using SQLite fallback ({SQLITE_DB_PATH})."
        )
        conn = sqlite3.connect(SQLITE_DB_PATH)
        conn.execute("PRAGMA foreign_keys = ON;")
        return "sqlite", conn


def adapt_statement_for_sqlite(stmt: str) -> str:
    """Translate MySQL 8 analytical syntax to SQLite 3.42+ equivalents."""
    s = stmt.strip()
    if not s:
        return ""
    if re.match(r"^\s*USE\s+\w+\s*$", s, flags=re.IGNORECASE):
        return ""

    # DATE_FORMAT(expr, '%Y-%m') -> STRFTIME('%Y-%m', expr)
    s = re.sub(
        r"DATE_FORMAT\s*\(\s*([^,]+?)\s*,\s*'([^']+)'\s*\)",
        r"STRFTIME('\2', \1)",
        s,
        flags=re.IGNORECASE,
    )

    # YEAR(expr) -> CAST(STRFTIME('%Y', expr) AS INTEGER)
    s = re.sub(
        r"\bYEAR\s*\(\s*([^()]+?)\s*\)",
        r"CAST(STRFTIME('%Y', \1) AS INTEGER)",
        s,
        flags=re.IGNORECASE,
    )

    # MONTH(expr) -> CAST(STRFTIME('%m', expr) AS INTEGER)
    s = re.sub(
        r"\bMONTH\s*\(\s*([^()]+?)\s*\)",
        r"CAST(STRFTIME('%m', \1) AS INTEGER)",
        s,
        flags=re.IGNORECASE,
    )

    # TIMESTAMPDIFF(SECOND, start, end) -> (JULIANDAY(end) - JULIANDAY(start)) * 86400.0
    s = re.sub(
        r"TIMESTAMPDIFF\s*\(\s*SECOND\s*,\s*([^,]+?)\s*,\s*([^)]+?)\s*\)",
        r"((JULIANDAY(\2) - JULIANDAY(\1)) * 86400.0)",
        s,
        flags=re.IGNORECASE,
    )

    # TIMESTAMPDIFF(HOUR, start, end) -> (JULIANDAY(end) - JULIANDAY(start)) * 24.0
    s = re.sub(
        r"TIMESTAMPDIFF\s*\(\s*HOUR\s*,\s*([^,]+?)\s*,\s*([^)]+?)\s*\)",
        r"((JULIANDAY(\2) - JULIANDAY(\1)) * 24.0)",
        s,
        flags=re.IGNORECASE,
    )

    # DATEDIFF(end, start) -> (JULIANDAY(end) - JULIANDAY(start))
    s = re.sub(
        r"DATEDIFF\s*\(\s*([^,]+?)\s*,\s*([^)]+?)\s*\)",
        r"(JULIANDAY(\1) - JULIANDAY(\2))",
        s,
        flags=re.IGNORECASE,
    )

    # CONCAT(a, b, ...) -> (a || b || ...)
    def _replace_concat(match: re.Match[str]) -> str:
        inner = match.group(1)
        parts = [p.strip() for p in inner.split(",")]
        return "(" + " || ".join(parts) + ")"

    s = re.sub(r"\bCONCAT\s*\(([^()]+)\)", _replace_concat, s, flags=re.IGNORECASE)

    # CREATE OR REPLACE VIEW -> DROP VIEW IF EXISTS + CREATE VIEW handled by pre-drop in SQL
    s = re.sub(
        r"CREATE\s+OR\s+REPLACE\s+VIEW",
        "CREATE VIEW IF NOT EXISTS",
        s,
        flags=re.IGNORECASE,
    )

    return s


def split_sql_statements(sql_text: str) -> list[tuple[str, str]]:
    """
    Split a SQL script into (header_comment, statement) pairs on semicolons,
    preserving preceding comment labels for display and output naming.
    """
    results: list[tuple[str, str]] = []
    comment_buf: list[str] = []
    stmt_buf: list[str] = []

    for line in sql_text.splitlines():
        stripped = line.strip()
        if not stmt_buf and (stripped.startswith("--") or stripped == ""):
            if stripped.startswith("--") and not set(stripped.lstrip("- ")).issubset({"=", "-"}):
                comment_buf.append(stripped.lstrip("- ").strip())
            continue

        # Strip inline '--' comments when accumulating statement lines
        code_part = line
        if stripped.startswith("--"):
            continue
        stmt_buf.append(code_part)
        if stripped.endswith(";"):
            full_stmt = "\n".join(stmt_buf).rstrip(";").strip()
            label = " | ".join(comment_buf[-2:]) if comment_buf else "Statement"
            if full_stmt:
                results.append((label, full_stmt))
            stmt_buf = []
            comment_buf = []

    if stmt_buf:
        full_stmt = "\n".join(stmt_buf).rstrip(";").strip()
        if full_stmt:
            label = " | ".join(comment_buf[-2:]) if comment_buf else "Statement"
            results.append((label, full_stmt))
    return results


def is_result_query(stmt: str) -> bool:
    """Return True if the statement returns rows (SELECT or WITH)."""
    first_kw = stmt.lstrip().split(None, 1)[0].upper() if stmt.strip() else ""
    return first_kw in {"SELECT", "WITH"}


def run_sql_file(sql_path: Path, save_prefix: str | None = None) -> list[pd.DataFrame]:
    """Execute all statements in sql_path and print/export result sets."""
    sql_text = sql_path.read_text(encoding="utf-8")
    statements = split_sql_statements(sql_text)
    db_type, conn = get_connection()
    dataframes: list[pd.DataFrame] = []

    if save_prefix:
        OUTPUT_DIR.mkdir(parents=True, exist_ok=True)

    try:
        cursor = conn.cursor()
        query_idx = 0
        for label, raw_stmt in statements:
            stmt = adapt_statement_for_sqlite(raw_stmt) if db_type == "sqlite" else raw_stmt
            if not stmt:
                continue

            if is_result_query(stmt):
                query_idx += 1
                df = pd.read_sql_query(stmt, conn)
                dataframes.append(df)
                print(f"\n=== [{query_idx:02d}] {label} ({len(df)} rows) ===")
                if len(df) <= 30:
                    print(df.to_string(index=False))
                else:
                    print(df.head(15).to_string(index=False))
                    print(f"... ({len(df) - 15} more rows)")
                if save_prefix:
                    out_csv = OUTPUT_DIR / f"{save_prefix}_{query_idx:02d}.csv"
                    df.to_csv(out_csv, index=False)
            else:
                cursor.execute(stmt)
                conn.commit()
        cursor.close()
        print(f"\n[DONE] Executed {sql_path.name} successfully ({query_idx} result sets).")
        return dataframes
    finally:
        conn.close()


def main() -> int:
    parser = argparse.ArgumentParser(description="Execute a project SQL script.")
    parser.add_argument("sql_file", help="Path to SQL file (relative to project root or absolute)")
    parser.add_argument(
        "--save-prefix",
        default=None,
        help="Optional prefix to save SELECT query CSVs into insights/query_outputs/",
    )
    args = parser.parse_args()

    sql_path = Path(args.sql_file)
    if not sql_path.is_absolute():
        sql_path = PROJECT_ROOT / sql_path
    if not sql_path.exists():
        print(f"[ERROR] SQL file not found: {sql_path}")
        return 1

    run_sql_file(sql_path, save_prefix=args.save_prefix)
    return 0


if __name__ == "__main__":
    sys.exit(main())
