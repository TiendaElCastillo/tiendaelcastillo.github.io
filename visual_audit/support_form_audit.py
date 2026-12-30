"""Focused, read-only Playwright comparison of customer support labels on mobile."""
from __future__ import annotations

import argparse
import json
import shutil
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

from PIL import Image, ImageDraw, ImageFont
from playwright.sync_api import sync_playwright

from visual_audit.interactive_checkout import (
    PROFILE,
    SyntheticBackend,
    _navigate_store_view,
    start_local_site,
)

ROOT = Path(__file__).resolve().parents[1]
EXPECTED_BEFORE = "Pagué, pero no aparece mi pedido"
EXPECTED_AFTER = "Pagué, pero no aparece mi pedido"
EXPECTED_REFERENCE_BEFORE = "Folio EC-XXXXXXXX o referencia del pago (opcional)"
EXPECTED_REFERENCE_AFTER = "Ej. EC-XXXXXXXX / ref. bancaria"


def _font(size: int, bold: bool = False):
    candidates = [
        Path("/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf" if bold else "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf"),
        Path("/usr/share/fonts/truetype/liberation2/LiberationSans-Bold.ttf" if bold else "/usr/share/fonts/truetype/liberation2/LiberationSans-Regular.ttf"),
    ]
    for candidate in candidates:
        if candidate.is_file():
            return ImageFont.truetype(str(candidate), size=size)
    return ImageFont.load_default()


def _capture_one(browser, root: Path, snapshot: str, viewport: dict[str, Any], output: Path) -> dict[str, Any]:
    server, thread, base_url = start_local_site(root)
    backend = SyntheticBackend(profile=PROFILE)
    context = browser.new_context(
        viewport={"width": viewport["width"], "height": viewport["height"]},
        device_scale_factor=1,
        is_mobile=True,
        has_touch=True,
        color_scheme="light",
        locale="es-CU",
        service_workers="block",
        reduced_motion="reduce",
    )
    page = context.new_page()
    page.route("**/*", backend.route)
    if hasattr(page, "route_web_socket"):
        page.route_web_socket("**/realtime/v1/websocket*", lambda socket: socket.close())
    page_errors: list[str] = []
    page.on("pageerror", lambda error: page_errors.append(str(error).splitlines()[0][:240]))

    try:
        response = page.goto(base_url + "/", wait_until="domcontentloaded", timeout=45000)
        if not response or response.status >= 400:
            raise RuntimeError(f"No cargó el snapshot {snapshot}: HTTP {response.status if response else 'sin respuesta'}")
        page.wait_for_load_state("networkidle", timeout=12000)
        page.locator("#auth").wait_for(state="visible", timeout=15000)
        page.locator("#email").fill(PROFILE["email"])
        page.locator("#password").fill("clave-ficticia-de-auditoria")
        page.locator("#authSubmit").click()
        page.wait_for_function(
            "() => document.querySelector('#store') && !document.querySelector('#store').classList.contains('hidden')",
            timeout=20000,
        )

        _navigate_store_view(page, "profile")
        page.locator("#profileView [onclick=\"showView('help')\"]").click()
        page.locator("#helpView").wait_for(state="visible", timeout=10000)
        page.locator("#helpView [onclick=\"showView('support')\"]").first.click()
        page.locator("#supportView").wait_for(state="visible", timeout=10000)
        selector = page.locator("#supportIssue")
        selector.wait_for(state="visible", timeout=10000)
        selector.select_option("payment")
        page.locator("#supportGuidance").wait_for(state="visible", timeout=10000)
        page.wait_for_timeout(150)

        metrics = selector.evaluate(
            """el => {
              const rect = el.getBoundingClientRect();
              const style = getComputedStyle(el);
              return {
                selectedValue: el.value,
                selectedLabel: el.selectedOptions[0]?.textContent?.trim() || "",
                width: Math.round(rect.width),
                height: Math.round(rect.height),
                fontSize: style.fontSize,
                optionLabels: Array.from(el.options).map(option => ({
                  value: option.value,
                  label: option.textContent.trim(),
                  length: option.textContent.trim().length
                })),
                guidance: document.querySelector("#supportGuidance")?.innerText?.trim() || "",
                submitVisible: !document.querySelector("#supportSubmitButton")?.hidden,
                supportViewVisible: !document.querySelector("#supportView")?.classList.contains("hidden")
              };
            }"""
        )
        expected = EXPECTED_BEFORE if snapshot.startswith("ANTES") else EXPECTED_AFTER
        if metrics["selectedValue"] != "payment" or metrics["selectedLabel"] != expected:
            raise RuntimeError(
                f"Etiqueta seleccionada inesperada en {snapshot}: "
                f"{metrics['selectedValue']} / {metrics['selectedLabel']!r}"
            )
        if not metrics["guidance"] or not metrics["submitVisible"]:
            raise RuntimeError("El formulario no mostró sus indicaciones y botón de envío al seleccionar el motivo.")
        if page_errors:
            raise RuntimeError(f"Errores JavaScript en soporte: {page_errors[:5]}")

        layout_metrics = page.evaluate(
            """() => {
              const input = document.querySelector("#supportReference");
              const style = input ? getComputedStyle(input) : null;
              const canvas = document.createElement("canvas");
              const context = canvas.getContext("2d");
              if (input && style && context) context.font = style.font;
              const placeholder = input?.placeholder || "";
              const availableWidth = input && style
                ? Math.max(0, input.clientWidth - parseFloat(style.paddingLeft) - parseFloat(style.paddingRight))
                : 0;
              const measuredWidth = context ? context.measureText(placeholder).width : Number.POSITIVE_INFINITY;

              const nav = document.querySelector("#bottomNav");
              const navStyle = nav ? getComputedStyle(nav) : null;
              const navVisible = !!nav && navStyle.display !== "none" && !nav.classList.contains("hidden");
              const supportTargets = ["#supportGuidance", "#supportSubmitButton", "#supportView .support-gate-panel .track-note", "#supportView .support-gate-panel > button.text-link"];
              const clearance = [];
              if (navVisible) {
                for (const selector of supportTargets) {
                  const target = document.querySelector(selector);
                  if (!target || target.hidden) {
                    clearance.push({ selector, present: false, clear: false });
                    continue;
                  }
                  const before = target.getBoundingClientRect();
                  const navTop = nav.getBoundingClientRect().top;
                  const maxScroll = Math.max(0, document.documentElement.scrollHeight - window.innerHeight);
                  const neededScroll = Math.max(0, before.bottom - (navTop - 12));
                  window.scrollTo({ top: Math.min(maxScroll, window.scrollY + neededScroll), behavior: "instant" });
                  const after = target.getBoundingClientRect();
                  clearance.push({
                    selector,
                    present: true,
                    beforeBottom: Math.round(before.bottom),
                    afterBottom: Math.round(after.bottom),
                    navTop: Math.round(nav.getBoundingClientRect().top),
                    scrollY: Math.round(window.scrollY),
                    clear: after.bottom <= nav.getBoundingClientRect().top - 8
                  });
                }
              }
              return {
                referencePlaceholder: placeholder,
                referencePlaceholderLength: placeholder.length,
                referencePlaceholderMeasuredWidth: Math.round(measuredWidth),
                referenceInputAvailableWidth: Math.round(availableWidth),
                referencePlaceholderFits: measuredWidth <= availableWidth,
                bottomNavigationVisible: navVisible,
                bottomNavigationHeight: nav ? Math.round(nav.getBoundingClientRect().height) : 0,
                supportContentClearance: clearance,
                allSupportContentCanClearNavigation: navVisible && clearance.length === supportTargets.length && clearance.every(item => item.clear)
              };
            }"""
        )
        expected_reference = EXPECTED_REFERENCE_BEFORE if snapshot.startswith("ANTES") else EXPECTED_REFERENCE_AFTER
        if layout_metrics["referencePlaceholder"] != expected_reference:
            raise RuntimeError(
                f"Placeholder dinámico inesperado en {snapshot}: {layout_metrics['referencePlaceholder']!r}"
            )
        if not snapshot.startswith("ANTES") and not layout_metrics["referencePlaceholderFits"]:
            raise RuntimeError(f"El placeholder de referencia se corta en móvil: {layout_metrics}")
        if not layout_metrics["allSupportContentCanClearNavigation"]:
            raise RuntimeError(f"El contenido del soporte no puede desplazarse completamente por encima de la navegación fija: {layout_metrics}")

        page.screenshot(path=str(output), full_page=True, animations="disabled")
        result = {
            "snapshot": snapshot,
            "viewport": f"{viewport['width']}x{viewport['height']}",
            "http_status": response.status,
            **metrics,
            **layout_metrics,
            "synthetic_login": True,
            "real_supabase_contacted": False,
            "supabase_requests_intercepted": backend.supabase_intercept_count,
            "support_ticket_create_calls": 0,
            "synthetic_order_count": backend.order_create_count,
            "unexpected_write_attempts": backend.unexpected_write_attempts,
            "central_one_dispatch_attempts": backend.central_one_attempts,
            "blocked_external_mutations": backend.blocked_external_mutations,
            "external_navigation_attempts": backend.external_navigation_attempts,
            "page_errors": page_errors,
            "screenshot": output.name,
        }
        if (
            backend.unexpected_write_attempts
            or backend.central_one_attempts
            or backend.blocked_external_mutations
            or backend.external_navigation_attempts
            or backend.order_create_count
        ):
            raise RuntimeError(f"El auditor detectó una mutación o navegación no permitida: {result}")
        return result
    finally:
        context.close()
        server.shutdown()
        server.server_close()
        thread.join(timeout=5)


def _pdf_page(image_path: Path, heading: str) -> Image.Image:
    original = Image.open(image_path).convert("RGB")
    width, height = original.size
    header_height = 62
    page = Image.new("RGB", (width, height + header_height), "white")
    draw = ImageDraw.Draw(page)
    draw.text((18, 8), "TIENDA EL CASTILLO · CENTRO DE SOPORTE", fill="#15345A", font=_font(10, True))
    draw.text((18, 32), heading, fill="#526783", font=_font(12, False))
    page.paste(original, (0, header_height))
    return page


def run_audit(baseline: Path, output: Path) -> Path:
    baseline = Path(baseline)
    if not (baseline / "index.html").is_file():
        raise FileNotFoundError(f"Falta el snapshot main: {baseline}")
    if not (ROOT / "index.html").is_file():
        raise FileNotFoundError(f"Falta el snapshot candidato: {ROOT}")
    if output.exists():
        shutil.rmtree(output)
    output.mkdir(parents=True, exist_ok=True)

    snapshots = [("ANTES · main", baseline), ("DESPUÉS · candidato", ROOT)]
    viewports = [
        {"width": 390, "height": 844},
        {"width": 360, "height": 800},
    ]
    results: list[dict[str, Any]] = []
    pdf_pages: list[Image.Image] = []
    generated_at = datetime.now(timezone.utc).replace(microsecond=0).isoformat()

    with sync_playwright() as playwright:
        browser = playwright.chromium.launch(headless=True)
        try:
            for viewport in viewports:
                for snapshot, root in snapshots:
                    slug = "antes" if snapshot.startswith("ANTES") else "despues"
                    name = f"soporte-{slug}-{viewport['width']}.png"
                    path = output / name
                    item = _capture_one(browser, root, snapshot, viewport, path)
                    results.append(item)
                    pdf_pages.append(_pdf_page(path, f"{snapshot} · móvil {viewport['width']} × {viewport['height']}"))
        finally:
            browser.close()

    pdf_path = output / "comparacion-soporte-movil.pdf"
    pdf_pages[0].save(pdf_path, "PDF", save_all=True, append_images=pdf_pages[1:], resolution=120)

    summary = {
        "generated_at": generated_at,
        "scope": "Solo el formulario del Centro de soporte del cliente; sin administración ni checkout.",
        "viewports": ["390x844", "360x800"],
        "snapshots": ["ANTES · main", "DESPUÉS · candidato"],
        "selected_reason_value": "payment",
        "expected_selected_labels": {
            "before": EXPECTED_BEFORE,
            "after": EXPECTED_AFTER,
        },
        "expected_reference_placeholders": {
            "before": EXPECTED_REFERENCE_BEFORE,
            "after": EXPECTED_REFERENCE_AFTER,
        },
        "no_support_ticket_submitted": True,
        "no_synthetic_orders_created": True,
        "all_supabase_requests_intercepted": True,
        "real_supabase_contacted": False,
        "results": results,
    }
    (output / "resumen-soporte.json").write_text(
        json.dumps(summary, ensure_ascii=False, indent=2) + "\n",
        encoding="utf-8",
    )
    (output / "README.txt").write_text(
        "Comparación Playwright del selector de motivos del Centro de soporte.\n"
        "Incluye cuatro capturas: antes/después en 390 px y 360 px, un PDF y resumen JSON.\n"
        "La sesión utiliza un perfil ficticio; Supabase queda interceptado. No se envía ningún ticket.\n",
        encoding="utf-8",
    )
    return pdf_path


def main() -> None:
    parser = argparse.ArgumentParser(description="Comparación focalizada del formulario móvil de soporte")
    parser.add_argument("--baseline", type=Path, required=True)
    parser.add_argument("--output", type=Path, default=ROOT / "support-audit-output")
    args = parser.parse_args()
    report = run_audit(args.baseline, args.output)
    print(f"Generated focused support audit: {report} ({report.stat().st_size} bytes)")


if __name__ == "__main__":
    main()
