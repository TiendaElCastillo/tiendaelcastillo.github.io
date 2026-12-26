from pathlib import Path
import json
import re

from PIL import Image

from visual_audit.build_reports import build_reports, write_summary

GROUPS = [
    {"id": f"0{i}-group-{i}", "title": f"Grupo {i}", "pages": []}
    for i in range(1, 7)
]


def _capture(tmp_path: Path, group_id: str):
    image_path = tmp_path / f"{group_id}.jpg"
    Image.new("RGB", (390, 844), "white").save(image_path, format="JPEG", quality=65)
    return {
        "group_id": group_id,
        "group_title": group_id,
        "page_name": "Página de prueba",
        "url": "https://tiendaelcastillo.github.io/pagina",
        "viewport_name": "mobile",
        "viewport_width": 390,
        "viewport_height": 844,
        "scroll_y": 0,
        "screenshot_index": 1,
        "screenshot_path": str(image_path),
        "http_status": 200,
        "truncated": False,
    }


def test_build_reports_creates_one_pdf_with_six_chapters(tmp_path):
    captures = [_capture(tmp_path, group["id"]) for group in GROUPS]
    output = tmp_path / "out"

    reports = build_reports(captures, GROUPS, output, "2026-12-26T12:00:00Z")

    assert len(reports) == 1
    assert reports[0].name == "auditoria-visual-tienda-el-castillo.pdf"
    payload = reports[0].read_bytes()
    assert payload.startswith(b"%PDF-")
    assert len(re.findall(rb"/Type\s*/Page\b", payload)) >= 13
    assert list(output.glob("*.pdf")) == reports


def test_empty_six_chapter_audit_still_creates_one_pdf(tmp_path):
    report = build_reports([], GROUPS, tmp_path / "out", "2026-12-26T12:00:00Z")

    assert len(report) == 1
    assert report[0].name == "auditoria-visual-tienda-el-castillo.pdf"
    assert report[0].stat().st_size > 1000


def test_summary_reports_one_pdf_not_six(tmp_path):
    output = tmp_path / "summary.json"

    write_summary([], output, "2026-12-26T12:00:00Z")

    summary = json.loads(output.read_text(encoding="utf-8"))
    assert summary["report_count"] == 1
    assert summary["report_files"] == ["auditoria-visual-tienda-el-castillo.pdf"]


def test_summary_records_synthetic_checkout_without_real_side_effects(tmp_path):
    output = tmp_path / "summary.json"
    interaction = {
        "executed": True,
        "synthetic_order_count": 4,
        "central_one_dispatch_attempts": 0,
        "real_supabase_contacted": False,
    }

    write_summary([], output, "2026-12-26T12:00:00Z", interaction_summary=interaction)

    summary = json.loads(output.read_text(encoding="utf-8"))
    assert summary["safety"]["real_supabase_contacted"] is False
    assert summary["safety"]["real_central_one_contacted"] is False
    assert summary["safety"]["central_one_dispatch_attempts"] == 0
    assert summary["safety"]["synthetic_orders_created"] == 4
    assert summary["interactive_checkout"] == interaction
