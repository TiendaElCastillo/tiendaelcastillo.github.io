"""Build one consolidated, chapter-based PDF report from Playwright JPEG captures."""
from __future__ import annotations

import json
import re
from pathlib import Path
from urllib.parse import urlparse, urlunparse

from PIL import Image
from reportlab.lib import colors
from reportlab.lib.utils import ImageReader
from reportlab.pdfgen import canvas


def _clean_url(value: str) -> str:
    parsed = urlparse(str(value))
    if parsed.scheme not in {"http", "https"} or not parsed.hostname:
        return "[URL no disponible]"
    return urlunparse((parsed.scheme, parsed.hostname, parsed.path or "/", "", "", ""))[:500]


def _clean_message(value: str) -> str:
    message = str(value).splitlines()[0] if value else ""
    message = re.sub(r"https?://[^\s)]+", lambda match: _clean_url(match.group(0)), message)
    message = re.sub(r"(?i)(bearer\s+)[A-Za-z0-9._~+/=-]+", r"\1[redacted]", message)
    message = re.sub(r"(?i)(token|apikey|api_key|authorization|password|secret)(\s*[:=]\s*)[^\s,;]+", r"\1\2[redacted]", message)
    return re.sub(r"[\r\n\t]+", " ", message)[:240]


def _clean_error(item: dict) -> dict:
    output = {"type": str(item.get("type", "error"))[:40], "message": _clean_message(item.get("message", ""))}
    if item.get("url"):
        output["url"] = _clean_url(item["url"])
    if item.get("status") is not None:
        output["status"] = int(item["status"])
    return output


def _group_summary(group: dict, captures: list[dict], results: list[dict]) -> list[str]:
    rows = [f"Páginas configuradas: {len(group.get('pages', []))}"]
    group_captures = [item for item in captures if item.get("group_id") == group["id"]]
    rows.append(f"Capturas incorporadas: {len(group_captures)}")
    pages = [item for item in results if item.get("group_id") == group["id"]]
    failed = [item for item in pages if item.get("navigation_error") or (item.get("http_status") and item["http_status"] >= 400)]
    truncated = [item for item in pages if item.get("truncated")]
    rows.append(f"Navegaciones con error HTTP o de carga: {len(failed)}")
    rows.append(f"Páginas cuyo scroll superó el límite de capturas: {len(truncated)}")
    for item in pages:
        status = f"HTTP {item['http_status']}" if item.get("http_status") is not None else "sin respuesta HTTP"
        note = " - ERROR: " + str(item["navigation_error"]) if item.get("navigation_error") else ""
        if item.get("truncated"):
            note += " - captura parcial por límite"
        rows.append(f"• {item.get('page_name')} ({item.get('viewport')}): {status}; {item.get('screenshot_count', 0)} capturas{note}")
    return rows


def _draw_master_cover(pdf: canvas.Canvas, groups: list[dict], captures: list[dict], results: list[dict], generated_at: str) -> None:
    width, height = 612, 792
    pdf.setPageSize((width, height))
    pdf.setFillColor(colors.HexColor("#0B2347"))
    pdf.rect(0, height - 235, width, 235, stroke=0, fill=1)
    pdf.setFillColor(colors.white)
    pdf.setFont("Helvetica-Bold", 23)
    pdf.drawString(42, height - 66, "Tienda El Castillo")
    pdf.setFont("Helvetica", 16)
    pdf.drawString(42, height - 98, "Auditoría visual de producción")
    pdf.setFont("Helvetica", 10)
    pdf.drawString(42, height - 125, "Páginas públicas + checkout interactivo simulado · escritorio y móvil")
    pdf.setFillColor(colors.HexColor("#102D5A"))
    pdf.setFont("Helvetica-Bold", 18)
    pdf.drawString(42, height - 282, "Contenido del informe")
    pdf.setFillColor(colors.HexColor("#425466"))
    pdf.setFont("Helvetica", 10)
    pdf.drawString(42, height - 306, f"Generado: {generated_at}")
    pdf.drawString(42, height - 326, f"Capítulos: {len(groups)}  |  Capturas: {len(captures)}  |  Vistas de página: {len(results)}")
    pdf.drawString(42, height - 346, "Viewports: escritorio 1365 × 900 y móvil 390 × 844")
    y = height - 392
    for index, group in enumerate(groups, start=1):
        if y < 90:
            break
        group_captures = [item for item in captures if item.get("group_id") == group["id"]]
        pdf.setFillColor(colors.HexColor("#102D5A"))
        pdf.setFont("Helvetica-Bold", 11)
        pdf.drawString(48, y, f"{index}. {group['title']}")
        y -= 17
        pdf.setFillColor(colors.HexColor("#425466"))
        pdf.setFont("Helvetica", 9)
        pdf.drawString(62, y, f"{len(group.get('pages', []))} páginas configuradas · {len(group_captures)} capturas")
        y -= 25
    pdf.setFillColor(colors.HexColor("#6B7280"))
    pdf.setFont("Helvetica-Oblique", 8)
    pdf.drawString(42, 48, "El checkout se simula localmente; no se contacta Supabase real ni se despacha a Central One.")
    pdf.showPage()


def _draw_cover(pdf: canvas.Canvas, group: dict, captures: list[dict], results: list[dict], generated_at: str) -> None:
    width, height = 612, 792
    pdf.setPageSize((width, height))
    pdf.setFillColor(colors.HexColor("#0B2347"))
    pdf.rect(0, height - 158, width, 158, stroke=0, fill=1)
    pdf.setFillColor(colors.white)
    pdf.setFont("Helvetica-Bold", 21)
    pdf.drawString(42, height - 62, "Tienda El Castillo")
    pdf.setFont("Helvetica", 15)
    pdf.drawString(42, height - 91, "Auditoría visual y funcional")
    pdf.setFont("Helvetica-Bold", 18)
    pdf.setFillColor(colors.HexColor("#102D5A"))
    pdf.drawString(42, height - 202, group["title"])
    pdf.setFillColor(colors.HexColor("#425466"))
    pdf.setFont("Helvetica", 9)
    pdf.drawString(42, height - 222, f"Generado: {generated_at}")
    pdf.drawString(42, height - 237, "Estado: pantallas públicas y flujo de cliente con cuenta ficticia")
    pdf.drawString(42, height - 252, "Comparación main/candidato · escritorio 1365 × 900 y móvil 390 × 844")
    y = height - 292
    pdf.setFillColor(colors.HexColor("#102D5A"))
    pdf.setFont("Helvetica-Bold", 10)
    pdf.drawString(42, y, "Resumen de este documento")
    y -= 20
    pdf.setFillColor(colors.HexColor("#263238"))
    pdf.setFont("Helvetica", 9)
    for line in _group_summary(group, captures, results):
        if y < 58:
            break
        pdf.drawString(48, y, line[:105])
        y -= 15
    pdf.setFillColor(colors.HexColor("#6B7280"))
    pdf.setFont("Helvetica-Oblique", 8)
    pdf.drawString(42, 34, "Cuenta, pago, comprobante y pedido ficticios; sin escritura real ni envío a Central One.")
    pdf.showPage()


def _draw_capture(pdf: canvas.Canvas, capture: dict, generated_at: str) -> None:
    image_path = Path(capture["screenshot_path"])
    with Image.open(image_path) as image:
        image_width, image_height = image.size
    ratio = image_width / max(1, image_height)
    page_width = 730 if ratio >= 1 else 390
    margin = 18
    draw_width = page_width - margin * 2
    draw_height = draw_width / ratio
    header_height = 61
    footer_height = 23
    page_height = header_height + draw_height + footer_height + 18
    pdf.setPageSize((page_width, page_height))
    pdf.setFillColor(colors.HexColor("#0B2347"))
    pdf.rect(0, page_height - header_height, page_width, header_height, stroke=0, fill=1)
    pdf.setFillColor(colors.white)
    pdf.setFont("Helvetica-Bold", 10)
    pdf.drawString(margin, page_height - 19, str(capture.get("page_name", "Página"))[:95])
    pdf.setFont("Helvetica", 7)
    viewport = f"{capture.get('viewport_name')} {capture.get('viewport_width')} × {capture.get('viewport_height')}"
    pdf.drawString(margin, page_height - 32, f"{viewport}  |  Scroll: {capture.get('scroll_y', 0)} px  |  Captura {capture.get('screenshot_index', 1)}")
    pdf.drawString(margin, page_height - 45, _clean_url(capture.get("url", ""))[:120])
    image_y = footer_height + 4
    pdf.drawImage(
        ImageReader(str(image_path)),
        margin,
        image_y,
        width=draw_width,
        height=draw_height,
        preserveAspectRatio=True,
        anchor="c",
        mask="auto",
    )
    pdf.setFillColor(colors.HexColor("#6B7280"))
    pdf.setFont("Helvetica", 6.5)
    pdf.drawString(margin, 8, f"Tienda El Castillo  |  Auditoría visual  |  {generated_at}")
    pdf.showPage()


def build_reports(
    captures: list[dict],
    groups: list[dict],
    output_dir: Path,
    generated_at: str,
    results: list[dict] | None = None,
) -> list[Path]:
    """Create one PDF with a master cover and one chapter per configured group."""
    output_dir = Path(output_dir)
    output_dir.mkdir(parents=True, exist_ok=True)
    results = results or []
    filename = output_dir / "auditoria-visual-tienda-el-castillo.pdf"
    pdf = canvas.Canvas(str(filename), invariant=1, pageCompression=1)
    pdf.setTitle("Tienda El Castillo - auditoría visual de producción")
    pdf.setAuthor("Tienda El Castillo - auditoría automática")
    pdf.setSubject("Capturas visuales organizadas por capítulos para escritorio y móvil")
    _draw_master_cover(pdf, groups, captures, results, generated_at)

    for group in groups:
        group_captures = [item for item in captures if item.get("group_id") == group["id"]]
        _draw_cover(pdf, group, group_captures, results, generated_at)
        included = 0
        for capture in group_captures:
            if Path(capture["screenshot_path"]).is_file():
                _draw_capture(pdf, capture, generated_at)
                included += 1
        if included == 0:
            pdf.setPageSize((612, 792))
            pdf.setFillColor(colors.HexColor("#B91C1C"))
            pdf.setFont("Helvetica-Bold", 14)
            pdf.drawString(42, 730, "No se pudieron obtener capturas para este capítulo.")
            pdf.setFillColor(colors.black)
            pdf.setFont("Helvetica", 9)
            pdf.drawString(42, 710, "Consultar resumen-visual.json para errores de carga o navegación.")
            pdf.showPage()
    pdf.save()
    return [filename]


def write_summary(
    captures: list[dict],
    output_path: Path,
    generated_at: str,
    results: list[dict] | None = None,
    interaction_summary: dict | None = None,
    public_comparison: dict | None = None,
) -> None:
    results = results or []
    clean_captures = []
    for item in captures:
        clean_captures.append({
            "group_id": item.get("group_id"),
            "page_name": item.get("page_name"),
            "snapshot": item.get("snapshot"),
            "synthetic": bool(item.get("synthetic")),
            "requested_path": item.get("requested_path"),
            "url": _clean_url(item.get("url", "")),
            "viewport": item.get("viewport_name"),
            "viewport_width": item.get("viewport_width"),
            "viewport_height": item.get("viewport_height"),
            "scroll_y": item.get("scroll_y"),
            "screenshot_index": item.get("screenshot_index"),
            "http_status": item.get("http_status"),
            "truncated": bool(item.get("truncated")),
            "diagnostics": [_clean_error(err) for err in item.get("diagnostics", [])],
        })
    clean_results = []
    for item in results:
        clean_results.append({
            "group_id": item.get("group_id"),
            "page_name": item.get("page_name"),
            "snapshot": item.get("snapshot"),
            "path": item.get("path"),
            "viewport": item.get("viewport"),
            "http_status": item.get("http_status"),
            "navigation_error": _clean_message(item.get("navigation_error") or ""),
            "screenshot_count": item.get("screenshot_count", 0),
            "truncated": bool(item.get("truncated")),
            "diagnostics": [_clean_error(err) for err in item.get("diagnostics", [])],
        })
    data = {
        "generated_at": generated_at,
        "report_count": 1,
        "report_files": ["auditoria-visual-tienda-el-castillo.pdf"],
        "capture_count": len(clean_captures),
        "page_view_count": len(clean_results),
        "captures": clean_captures,
        "page_results": clean_results,
        "public_site_comparison": public_comparison,
        "safety": {
            "authenticated": False,
            "synthetic_authentication_only": bool(interaction_summary),
            "financial_actions_performed": False,
            "supabase_writes_performed": False,
            "real_supabase_contacted": False if interaction_summary else None,
            "synthetic_orders_created": int((interaction_summary or {}).get("synthetic_order_count", 0)),
            "real_central_one_contacted": False,
            "central_one_dispatch_attempts": int((interaction_summary or {}).get("central_one_dispatch_attempts", 0)) + int((interaction_summary or {}).get("admin_central_one_dispatch_attempts", 0)),
            "mutating_http_requests_blocked": True,
            "analytics_requests_blocked": True,
            "admin_pages_accessed": bool((interaction_summary or {}).get("admin_pages_accessed", False)),
        },
        "interactive_checkout": interaction_summary,
    }
    output_path = Path(output_path)
    output_path.parent.mkdir(parents=True, exist_ok=True)
    output_path.write_text(json.dumps(data, ensure_ascii=False, indent=2), encoding="utf-8")


def check_artifact_size(output_dir: Path, max_bytes: int = 40 * 1024 * 1024) -> int:
    total = sum(path.stat().st_size for path in Path(output_dir).rglob("*") if path.is_file())
    if total > max_bytes:
        raise ValueError(f"visual audit artifact exceeds {max_bytes} bytes (actual: {total})")
    return total
