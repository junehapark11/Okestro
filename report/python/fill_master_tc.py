#!/usr/bin/env python3
# report/python/fill_master_tc.py — merge CSV → master_tc xlsx (tc_id 기준)

from __future__ import annotations

import argparse
import csv
import sys
from pathlib import Path

PRODUCT_SHEET_TOKEN = {
    "contrabass": "CONTRABASS",
    "viola": "VIOLA",
    "ceph": "SDS+",
}

TC_ID_COL = 5   # E
RESULT_COL = 13  # M
REMARK_COL = 15  # O
DATA_START_ROW = 5


def _norm(s: str | None) -> str:
    return (s or "").strip()


def _load_csv_rows(csv_path: Path) -> dict[str, dict[str, str]]:
    rows: dict[str, dict[str, str]] = {}
    with csv_path.open(encoding="utf-8-sig", newline="") as fh:
        reader = csv.DictReader(fh)
        for raw in reader:
            tc_id = _norm(raw.get("tc_id"))
            if not tc_id:
                continue
            note = _norm(raw.get("Note"))
            if not note:
                note = _norm(raw.get("note"))
            rows[tc_id] = {
                "result": _norm(raw.get("result")).upper(),
                "automation_id": _norm(raw.get("automation_id")),
                "note": note,
            }
    return rows


def _find_product_sheet(wb, product: str):
    token = PRODUCT_SHEET_TOKEN[product]
    for name in wb.sheetnames:
        if token in name:
            return wb[name]
    raise ValueError(f"제품 탭을 찾을 수 없습니다: {token} (시트: {wb.sheetnames})")


def _build_remark(entry: dict[str, str]) -> str | None:
    result = entry["result"]
    if result not in ("FAIL", "BLOCK"):
        return None
    aid = entry["automation_id"]
    note = entry["note"]
    if aid and note:
        return f"{aid} | {note}"
    if aid:
        return aid
    return note


def fill_master_tc(xlsx_path: Path, csv_path: Path, product: str) -> dict:
    from openpyxl import load_workbook

    csv_rows = _load_csv_rows(csv_path)
    if not csv_rows:
        raise ValueError(f"CSV에 tc_id 데이터가 없습니다: {csv_path}")

    wb = load_workbook(xlsx_path)
    ws = _find_product_sheet(wb, product)

    updated = 0
    remarks = 0
    matched: set[str] = set()

    for row in range(DATA_START_ROW, ws.max_row + 1):
        tc_val = ws.cell(row=row, column=TC_ID_COL).value
        if tc_val is None:
            continue
        tc_id = str(tc_val).strip()
        if not tc_id.startswith("INT-"):
            continue
        if tc_id not in csv_rows:
            continue

        entry = csv_rows[tc_id]
        ws.cell(row=row, column=RESULT_COL, value=entry["result"])
        updated += 1
        matched.add(tc_id)

        remark = _build_remark(entry)
        if remark is not None:
            ws.cell(row=row, column=REMARK_COL, value=remark)
            remarks += 1

    wb.save(xlsx_path)

    missing_in_xlsx = sorted(set(csv_rows.keys()) - matched)
    return {
        "updated": updated,
        "remarks": remarks,
        "csv_total": len(csv_rows),
        "missing_in_xlsx": missing_in_xlsx,
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="merge CSV 결과를 master_tc xlsx 제품 탭에 반영")
    parser.add_argument("--product", required=True, choices=sorted(PRODUCT_SHEET_TOKEN))
    parser.add_argument("--csv", required=True, type=Path)
    parser.add_argument("--xlsx", required=True, type=Path)
    args = parser.parse_args(argv)

    csv_path = args.csv.resolve()
    xlsx_path = args.xlsx.resolve()

    if not csv_path.is_file():
        print(f"❌ CSV 없음: {csv_path}", file=sys.stderr)
        return 1
    if not xlsx_path.is_file():
        print(f"❌ XLSX 없음: {xlsx_path}", file=sys.stderr)
        return 1

    try:
        stats = fill_master_tc(xlsx_path, csv_path, args.product)
    except Exception as exc:  # noqa: BLE001 — CLI 진입점
        print(f"❌ 결과 반영 실패: {exc}", file=sys.stderr)
        return 1

    print(f"✅ 결과 반영 완료: {stats['updated']} / {stats['csv_total']} TC")
    print(f"   · 비고(FAIL/BLOCK): {stats['remarks']}건")
    if stats["missing_in_xlsx"]:
        preview = ", ".join(stats["missing_in_xlsx"][:8])
        extra = len(stats["missing_in_xlsx"]) - 8
        if extra > 0:
            preview += f" 외 {extra}건"
        print(f"   · xlsx 탭에 없는 tc_id: {preview}", file=sys.stderr)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
