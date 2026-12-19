"""
load_data.py
Loads the 9 Olist Brazilian E-Commerce CSV files into MySQL 8, or falls back
automatically to SQLite (data/olist.db) if MySQL 8 is unavailable or cannot
authenticate.

Usage:
    python scripts/load_data.py

Optional MySQL environment variables:
    MYSQL_HOST (default: localhost)
    MYSQL_PORT (default: 3306)
    MYSQL_USER (default: root)
    MYSQL_PASSWORD (default: empty)
    MYSQL_DATABASE (default: olist_ecommerce)
"""

from __future__ import annotations

import os
import re
import sqlite3
import sys
from pathlib import Path
from typing import Any

import pandas as pd

PROJECT_ROOT = Path(__file__).resolve().parent.parent
RAW_DIR = PROJECT_ROOT / "data" / "raw"
SCHEMA_PATH = PROJECT_ROOT / "sql" / "01_schema.sql"
SQLITE_DB_PATH = PROJECT_ROOT / "data" / "olist.db"

# Load order respects foreign key dependencies
TABLE_LOAD_ORDER: list[tuple[str, str]] = [
    ("customers", "olist_customers_dataset.csv"),
    ("sellers", "olist_sellers_dataset.csv"),
    ("product_category_translation", "product_category_name_translation.csv"),
    ("products", "olist_products_dataset.csv"),
    ("orders", "olist_orders_dataset.csv"),
    ("order_items", "olist_order_items_dataset.csv"),
    ("order_payments", "olist_order_payments_dataset.csv"),
    ("order_reviews", "olist_order_reviews_dataset.csv"),
    ("geolocation", "olist_geolocation_dataset.csv"),
]

ZIP_COLUMNS = {
    "customer_zip_code_prefix",
    "seller_zip_code_prefix",
    "geolocation_zip_code_prefix",
}


def strip_sql_comments(sql_text: str) -> str:
    """Remove -- single-line comments while preserving SQL statements."""
    lines = [
        line for line in sql_text.splitlines() if not line.lstrip().startswith("--")
    ]
    return "\n".join(lines)


def adapt_schema_for_sqlite(mysql_ddl: str) -> str:
    """Translate MySQL 8 schema DDL into SQLite-compatible DDL."""
    sql_clean = strip_sql_comments(mysql_ddl)
    # Remove MySQL database creation and selection statements
    sql_clean = re.sub(
        r"CREATE\s+DATABASE\s+IF\s+NOT\s+EXISTS\s+[^;]+;",
        "",
        sql_clean,
        flags=re.IGNORECASE | re.DOTALL,
    )
    sql_clean = re.sub(r"USE\s+\w+\s*;", "", sql_clean, flags=re.IGNORECASE)
    # Remove MySQL table engine clauses
    sql_clean = re.sub(r"\)\s*ENGINE\s*=\s*InnoDB", ")", sql_clean, flags=re.IGNORECASE)
    # Convert surrogate AUTO_INCREMENT PK for SQLite
    sql_clean = re.sub(
        r"INT\s+AUTO_INCREMENT\s+PRIMARY\s+KEY",
        "INTEGER PRIMARY KEY AUTOINCREMENT",
        sql_clean,
        flags=re.IGNORECASE,
    )
    return sql_clean


def get_connection() -> tuple[str, Any]:
    """
    Attempt MySQL 8 connection first; fall back to SQLite automatically if
    MySQL is unavailable or credentials fail.
    """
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
            charset="utf8mb4",
            autocommit=False,
        )
        print(f"[DB] Connected to MySQL 8 at {host}:{port} as '{user}' (db: {database}).")
        return "mysql", conn
    except Exception as exc:
        print(
            f"[DB] MySQL unavailable ({exc.__class__.__name__}: {exc}). "
            f"Falling back to SQLite at {SQLITE_DB_PATH}."
        )
        SQLITE_DB_PATH.parent.mkdir(parents=True, exist_ok=True)
        if SQLITE_DB_PATH.exists():
            SQLITE_DB_PATH.unlink()
        conn = sqlite3.connect(SQLITE_DB_PATH)
        conn.execute("PRAGMA foreign_keys = ON;")
        conn.execute("PRAGMA journal_mode = WAL;")
        conn.execute("PRAGMA synchronous = NORMAL;")
        return "sqlite", conn


def execute_schema(db_type: str, conn: Any) -> None:
    """Execute 01_schema.sql against the active database connection."""
    schema_sql = SCHEMA_PATH.read_text(encoding="utf-8")
    if db_type == "sqlite":
        sqlite_ddl = adapt_schema_for_sqlite(schema_sql)
        conn.executescript(sqlite_ddl)
        conn.commit()
    else:
        cursor = conn.cursor()
        cleaned = strip_sql_comments(schema_sql)
        for stmt in cleaned.split(";"):
            stmt = stmt.strip()
            if stmt:
                cursor.execute(stmt)
        conn.commit()
        cursor.close()
    print("[SCHEMA] Tables and indexes created successfully.")


def prepare_dataframe(table_name: str, csv_path: Path) -> pd.DataFrame:
    """Read raw CSV with safe types, normalize known column typos, and handle nulls."""
    dtype_overrides: dict[str, Any] = {col: str for col in ZIP_COLUMNS}
    df = pd.read_csv(csv_path, dtype=dtype_overrides, low_memory=False)

    # Fix well-known Olist source typos in products CSV
    if table_name == "products":
        df = df.rename(
            columns={
                "product_name_lenght": "product_name_length",
                "product_description_lenght": "product_description_length",
            }
        )

    # Zero-pad 5-digit Brazilian zip code prefixes
    for col in ZIP_COLUMNS.intersection(df.columns):
        df[col] = df[col].astype(str).str.strip().str.zfill(5)

    # Trim string whitespace and convert pandas NaN/NaT to Python None for SQL NULL
    df = df.where(pd.notnull(df), None)
    return df


def insert_dataframe(
    db_type: str,
    conn: Any,
    table_name: str,
    df: pd.DataFrame,
    batch_size: int = 10000,
) -> int:
    """Batch-insert DataFrame rows into target table and return rows inserted."""
    cols = list(df.columns)
    col_list = ", ".join(cols)
    placeholder = "%s" if db_type == "mysql" else "?"
    placeholders = ", ".join([placeholder] * len(cols))
    insert_sql = f"INSERT INTO {table_name} ({col_list}) VALUES ({placeholders})"

    # Convert rows via itertuples to native Python types (avoiding numpy scalars)
    records: list[tuple[Any, ...]] = []
    for row in df.itertuples(index=False, name=None):
        cleaned_row = tuple(
            None if (v is None or (isinstance(v, float) and pd.isna(v))) else (
                v.item() if hasattr(v, "item") else v
            )
            for v in row
        )
        records.append(cleaned_row)

    cursor = conn.cursor()
    total = len(records)
    for start in range(0, total, batch_size):
        batch = records[start : start + batch_size]
        cursor.executemany(insert_sql, batch)
    conn.commit()
    cursor.close()
    return total


def verify_row_counts(conn: Any, expected: dict[str, int]) -> bool:
    """Query COUNT(*) for every table and verify it matches the source CSV row count."""
    cursor = conn.cursor()
    all_ok = True
    print("\n[VERIFY] Row Count Verification:")
    print(f"  {'Table':<32} {'CSV Rows':>12} {'DB Rows':>12} {'Status':>10}")
    print("  " + "-" * 70)
    for table_name, csv_count in expected.items():
        cursor.execute(f"SELECT COUNT(*) FROM {table_name}")
        db_count = cursor.fetchone()[0]
        ok = csv_count == db_count
        if not ok:
            all_ok = False
        status = "OK" if ok else "MISMATCH"
        print(f"  {table_name:<32} {csv_count:>12,} {db_count:>12,} {status:>10}")
    cursor.close()
    return all_ok


def main() -> int:
    missing = [csv for _, csv in TABLE_LOAD_ORDER if not (RAW_DIR / csv).exists()]
    if missing:
        print(f"[ERROR] Missing CSV file(s) in {RAW_DIR}: {missing}")
        return 1

    db_type, conn = get_connection()
    try:
        execute_schema(db_type, conn)
        expected_counts: dict[str, int] = {}
        for table_name, csv_name in TABLE_LOAD_ORDER:
            csv_path = RAW_DIR / csv_name
            df = prepare_dataframe(table_name, csv_path)
            inserted = insert_dataframe(db_type, conn, table_name, df)
            expected_counts[table_name] = len(df)
            print(f"[LOAD] {table_name:<30} <- {csv_name} ({inserted:,} rows)")

        ok = verify_row_counts(conn, expected_counts)
        if not ok:
            print("\n[ERROR] Row count mismatch detected!")
            return 1

        print(f"\n[DONE] All 9 tables loaded and verified ({db_type.upper()}).")
        return 0
    finally:
        conn.close()


if __name__ == "__main__":
    sys.exit(main())
