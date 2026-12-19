#!/usr/bin/env python3
"""
Exports core StoreFlow ERP tables from PostgreSQL to a formatted Excel (.xlsx)
snapshot, explicitly forcing text format (@) on identifiers, phones, barcodes,
and legal codes so Excel never strips leading zeros or converts numbers to
scientific notation.
"""

from __future__ import annotations

import datetime as dt
import json
import os
import sys
from decimal import Decimal
from zoneinfo import ZoneInfo

import openpyxl
from openpyxl.styles import Alignment, Font, PatternFill
from openpyxl.utils import get_column_letter
import psycopg2

ALGIERS_TZ = ZoneInfo("Africa/Algiers")

TEXT_PRESERVE_COLUMNS = {
    "id",
    "party_id",
    "driver_id",
    "created_by",
    "user_id",
    "product_id",
    "transaction_id",
    "parent_transaction_id",
    "original_transaction_id",
    "original_transaction_item_id",
    "pre_order_id",
    "converted_transaction_id",
    "order_id",
    "register_id",
    "cash_register_id",
    "expense_category_id",
    "linked_transaction_id",
    "category_id",
    "target_id",
    "phone",
    "barcode",
    "reference",
    "product_reference",
    "rc",
    "nif",
    "nis",
    "ai",
}

EXPORT_TABLES: list[tuple[str, str]] = [
    ("Profiles", "SELECT * FROM public.profiles ORDER BY role, name"),
    ("Products", "SELECT * FROM public.products ORDER BY name"),
    ("Categories", "SELECT * FROM public.categories ORDER BY name"),
    ("Transactions", "SELECT * FROM public.transactions ORDER BY created_at DESC"),
    ("Transaction_Items", "SELECT * FROM public.transaction_items ORDER BY created_at DESC"),
    ("Inventory_Batches", "SELECT * FROM public.inventory_batches ORDER BY created_at DESC"),
    ("Inventory_Consumptions", "SELECT * FROM public.inventory_consumptions ORDER BY created_at DESC"),
    ("Cash_Registers", "SELECT * FROM public.cash_registers ORDER BY created_at DESC"),
    ("Cash_Transactions", "SELECT * FROM public.cash_transactions ORDER BY created_at DESC"),
    ("Cash_Audit_Log", "SELECT * FROM public.cash_register_audit_log ORDER BY created_at DESC"),
    ("Pre_Orders", "SELECT * FROM public.pre_orders ORDER BY created_at DESC"),
    ("Pre_Order_Items", "SELECT * FROM public.pre_order_items ORDER BY id"),
    ("Expense_Categories", "SELECT * FROM public.expense_categories ORDER BY name"),
    ("KPI_Targets", "SELECT * FROM public.kpi_targets ORDER BY start_date DESC"),
    ("Collection_Reminders", "SELECT * FROM public.collection_reminders ORDER BY created_at DESC"),
    ("Transaction_Logs", "SELECT * FROM public.transaction_logs ORDER BY created_at DESC"),
    ("Company_Settings", "SELECT * FROM public.company_settings"),
    ("Orders", "SELECT * FROM public.orders ORDER BY created_at DESC"),
]

HEADER_FILL = PatternFill("solid", fgColor="1E293B")
HEADER_FONT = Font(bold=True, color="FFFFFF", size=10)
TITLE_FONT = Font(bold=True, color="0F172A", size=13)


def normalize_cell(val: object, col_name: str) -> tuple[object, str | None]:
    if val is None:
        return "", "@" if col_name.lower() in TEXT_PRESERVE_COLUMNS else None

    if isinstance(val, dt.datetime):
        local_dt = val.astimezone(ALGIERS_TZ) if val.tzinfo else val.replace(tzinfo=dt.timezone.utc).astimezone(ALGIERS_TZ)
        return local_dt.replace(tzinfo=None), "dd/mm/yyyy hh:mm:ss"

    if isinstance(val, dt.date):
        return val, "dd/mm/yyyy"

    if isinstance(val, Decimal):
        return float(val), "#,##0.00"

    if isinstance(val, (dict, list)):
        return json.dumps(val, ensure_ascii=False), "@"

    if col_name.lower() in TEXT_PRESERVE_COLUMNS:
        return str(val), "@"

    return val, None


def main() -> int:
    if len(sys.argv) < 2:
        print("Usage: export_erp_excel.py <output_path.xlsx>", file=sys.stderr)
        return 1

    output_path = sys.argv[1]
    db_url = os.environ.get("SUPABASE_DB_URL", "").strip()
    if not db_url:
        print("ERROR: SUPABASE_DB_URL environment variable is required.", file=sys.stderr)
        return 1

    wb = openpyxl.Workbook()
    meta_ws = wb.active
    meta_ws.title = "_METADATA"

    now_algiers = dt.datetime.now(ALGIERS_TZ).strftime("%Y-%m-%d %H:%M:%S")
    meta_ws.append(["StoreFlow ERP — Snapshot Excel de Sauvegarde"])
    meta_ws["A1"].font = TITLE_FONT
    meta_ws.append(["Exporté le (Africa/Algiers)", now_algiers])
    meta_ws.append([])
    meta_ws.append(["Table / Onglet", "Nombre de lignes"])
    for cell in meta_ws[4]:
        cell.fill = HEADER_FILL
        cell.font = HEADER_FONT

    conn = psycopg2.connect(db_url)
    try:
        conn.set_session(readonly=True, autocommit=True)
        with conn.cursor() as cur:
            # Business summary strip on _METADATA
            cur.execute("""
                SELECT
                    COUNT(*) FILTER (WHERE role = 'customer') AS customers_count,
                    COALESCE(SUM(total_debt) FILTER (WHERE role = 'customer'), 0) AS customers_debt,
                    COUNT(*) FILTER (WHERE role = 'supplier') AS suppliers_count,
                    COALESCE(SUM(total_debt) FILTER (WHERE role = 'supplier'), 0) AS suppliers_debt,
                    (SELECT COUNT(*) FROM public.products) AS products_count,
                    (SELECT COALESCE(SUM(remaining_quantity * unit_cost), 0) FROM public.inventory_batches WHERE remaining_quantity > 0) AS fifo_value
                FROM public.profiles;
            """)
            kpi_row = cur.fetchone()

            for sheet_name, query in EXPORT_TABLES:
                ws = wb.create_sheet(title=sheet_name[:31])
                cur.execute(query)
                cols = [desc[0] for desc in cur.description]
                rows = cur.fetchall()

                ws.append(cols)
                ws.freeze_panes = "A2"
                for idx, cell in enumerate(ws[1], start=1):
                    cell.fill = HEADER_FILL
                    cell.font = HEADER_FONT
                    cell.alignment = Alignment(horizontal="left", vertical="center")

                max_widths = [len(c) + 4 for c in cols]
                for row_idx, db_row in enumerate(rows, start=2):
                    for col_idx, raw_val in enumerate(db_row, start=1):
                        col_name = cols[col_idx - 1]
                        val, num_fmt = normalize_cell(raw_val, col_name)
                        cell = ws.cell(row=row_idx, column=col_idx, value=val)
                        if num_fmt:
                            cell.number_format = num_fmt
                        val_len = len(str(val))
                        if val_len + 2 > max_widths[col_idx - 1]:
                            max_widths[col_idx - 1] = min(val_len + 2, 48)

                for col_idx, width in enumerate(max_widths, start=1):
                    ws.column_dimensions[get_column_letter(col_idx)].width = min(max(width, 12), 48)

                ws.auto_filter.ref = f"A1:{get_column_letter(len(cols))}{max(len(rows) + 1, 1)}"
                meta_ws.append([sheet_name, len(rows)])

        if kpi_row:
            meta_ws.append([])
            meta_ws.append(["Résumé Financier Rapide", "Valeur"])
            for cell in meta_ws[meta_ws.max_row]:
                cell.fill = HEADER_FILL
                cell.font = HEADER_FONT
            meta_ws.append(["Clients (Nombre)", int(kpi_row[0] or 0)])
            meta_ws.append(["Total Créances Clients (DA)", float(kpi_row[1] or 0)])
            meta_ws.append(["Fournisseurs (Nombre)", int(kpi_row[2] or 0)])
            meta_ws.append(["Total Dettes Fournisseurs (DA)", float(kpi_row[3] or 0)])
            meta_ws.append(["Produits au Catalogue", int(kpi_row[4] or 0)])
            meta_ws.append(["Valorisation Stock FIFO (DA)", float(kpi_row[5] or 0)])

        meta_ws.column_dimensions["A"].width = 36
        meta_ws.column_dimensions["B"].width = 24
    finally:
        conn.close()

    os.makedirs(os.path.dirname(os.path.abspath(output_path)), exist_ok=True)
    wb.save(output_path)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
