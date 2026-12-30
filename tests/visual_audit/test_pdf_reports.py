import json
import re
from pathlib import Path

import pytest
from PIL import Image

from visual_audit.build_reports import build_reports, check_artifact_size

GROUPS = [
    {"id": f"0{i}-group-{i}", "title": f"Grupo {i}", "pages": []}
    for i in range(1, 7)
]


def make_capture(tmp_path: Path, group_id: str, index: int = 1):
    image_path = tmp_path / f"{group_id}-{index}.jpg"
    Image.new("RGB", (390, 844), "white").save(image_path, format="JPEG", quality=70)
    return {
        "group_id": group_id,
        "group_title": group_id,
        "page_name": "Página de prueba",
        "url": "https://tiendaelcastillo.github.io/pagina",
        "viewport_name": "mobile",
        "viewport_width": 390,
        "viewport_height": 844,
        "scroll_y": 0,
        "screenshot_index": index,
        "screenshot_path": str(image_path),
        "http_status": 200,
        "error": None,
        "truncated": False,
    }


def test_builds_one_nonempty_consolidated_pdf(tmp_path):
    captures = [make_capture(tmp_path, group["id"]) for group in GROUPS]
    output = tmp_path / "out"
    reports = build_reports(captures, GROUPS, output, "2026-12-25T12:00:00Z")
    assert len(reports) == 1
    assert reports[0].name == "auditoria-visual-tienda-el-castillo.pdf"
    assert reports[0].exists() and reports[0].read_bytes().startswith(b"%PDF-")
    assert len(reports[0].read_bytes()) > 1000


def test_empty_groups_still_get_one_consolidated_pdf(tmp_path):
    output = tmp_path / "out"
    reports = build_reports([], GROUPS, output, "2026-12-25T12:00:00Z")
    assert len(reports) == 1
    assert reports[0].name == "auditoria-visual-tienda-el-castillo.pdf"
    assert reports[0].stat().st_size > 1000


def test_size_guard_rejects_oversized_artifact(tmp_path):
    (tmp_path / "large.bin").write_bytes(b"x" * 1024)
    with pytest.raises(ValueError, match="exceeds"):
        check_artifact_size(tmp_path, max_bytes=100)


def test_summary_never_keeps_query_strings(tmp_path):
    from visual_audit.build_reports import write_summary

    capture = make_capture(tmp_path, GROUPS[0]["id"])
    capture["url"] = "https://tiendaelcastillo.github.io/pagina?token=private#anchor"
    output = tmp_path / "summary.json"
    write_summary([capture], output, "2026-12-25T12:00:00Z")
    data = json.loads(output.read_text(encoding="utf-8"))
    assert "token" not in output.read_text(encoding="utf-8")
    assert data["captures"][0]["url"] == "https://tiendaelcastillo.github.io/pagina"


def test_pdf_contains_cover_and_capture_page_objects(tmp_path):
    captures = [make_capture(tmp_path, GROUPS[0]["id"])]
    reports = build_reports(captures, GROUPS, tmp_path / "out", "2026-12-25T12:00:00Z")
    payload = reports[0].read_bytes()
    assert len(re.findall(rb"/Type\s*/Page\b", payload)) >= 13


def test_summary_redacts_diagnostics_urls_and_messages(tmp_path):
    from visual_audit.build_reports import write_summary

    capture = make_capture(tmp_path, GROUPS[0]["id"])
    capture["diagnostics"] = [{
        "type": "request_failed",
        "url": "https://tiendaelcastillo.github.io/api?token=secret",
        "message": "Failed https://tiendaelcastillo.github.io/api?token=secret Bearer abc123",
    }]
    output = tmp_path / "summary.json"
    write_summary([capture], output, "2026-12-25T12:00:00Z")
    data = json.loads(output.read_text(encoding="utf-8"))
    serialized = output.read_text(encoding="utf-8")
    assert "token=secret" not in serialized
    assert "abc123" not in serialized
    assert "?" not in data["captures"][0]["diagnostics"][0].get("url", "")


def test_summary_declares_analytics_and_write_blocking(tmp_path):
    from visual_audit.build_reports import write_summary

    output = tmp_path / "summary.json"
    write_summary([], output, "2026-12-25T12:00:00Z")
    safety = json.loads(output.read_text(encoding="utf-8"))["safety"]
    assert safety["mutating_http_requests_blocked"] is True
    assert safety["analytics_requests_blocked"] is True
