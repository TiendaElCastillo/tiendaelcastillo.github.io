"""Focused visual review of payment selector and customer checkout only.

Uses the repository's existing Playwright fixtures and request interceptor.
No real Supabase, Central One, account, payment, balance or order is contacted.
"""
from __future__ import annotations

import argparse
import tempfile
from datetime import datetime, timezone
from pathlib import Path

from playwright.sync_api import sync_playwright

from visual_audit.build_reports import build_reports, check_artifact_size, write_summary
from visual_audit.interactive_checkout import _make_synthetic_proof, _run_one_viewport

VIEWPORTS = [
    {"name": "desktop", "width": 1365, "height": 900, "is_mobile": False},
    {"name": "mobile", "width": 390, "height": 844, "is_mobile": True},
    {"name": "mobile-narrow", "width": 360, "height": 800, "is_mobile": True},
]
SNAPSHOTS = (("ANTES · main", "baseline"), ("DESPUÉS · candidato", "candidate"))
GROUPS = [
    {"id": "01-portada-y-catalogo", "title": "Entrada y catálogo"},
    {"id": "02-free-fire-y-booyah", "title": "Free Fire · selección de pago"},
    {"id": "05-pagos-y-seguimiento", "title": "Checkout · métodos y submétodos"},
    {"id": "07-cuenta-cliente", "title": "Cuenta cliente · vistas de referencia"},
]


def run_review(baseline: Path, candidate: Path, output: Path) -> list[Path]:
    baseline = Path(baseline)
    candidate = Path(candidate)
    output = Path(output)
    output.mkdir(parents=True, exist_ok=True)
    screenshot_dir = output / "captures"
    screenshot_dir.mkdir(parents=True, exist_ok=True)
    captures = []
    page_results = []
    viewport_results = []
    generated_at = datetime.now(timezone.utc).replace(microsecond=0).isoformat()

    with tempfile.TemporaryDirectory(prefix="tec-payment-review-") as temp:
        proof_path = Path(temp) / "comprobante-ficticio-no-pagar.png"
        _make_synthetic_proof(proof_path)
        with sync_playwright() as playwright:
            browser = playwright.chromium.launch(headless=True)
            try:
                for snapshot, source in SNAPSHOTS:
                    root = baseline if source == "baseline" else candidate
                    if not (root / "index.html").is_file():
                        raise FileNotFoundError(f"Falta el snapshot {source}: {root}")
                    for viewport in VIEWPORTS:
                        items, result = _run_one_viewport(
                            browser, root, snapshot, viewport, screenshot_dir, proof_path
                        )
                        captures.extend(items)
                        viewport_results.append(result)
                        for item in items:
                            page_results.append({
                                "group_id": item.get("group_id"),
                                "page_name": item.get("page_name"),
                                "snapshot": item.get("snapshot"),
                                "path": item.get("requested_path"),
                                "viewport": item.get("viewport_name"),
                                "http_status": item.get("http_status"),
                                "navigation_error": None,
                                "screenshot_count": 1,
                                "truncated": False,
                                "diagnostics": item.get("diagnostics", []),
                            })
            finally:
                browser.close()

    expected_viewport_runs = len(SNAPSHOTS) * len(VIEWPORTS)
    if len(viewport_results) != expected_viewport_runs:
        raise RuntimeError(
            f"Se esperaban {expected_viewport_runs} recorridos sintéticos y se obtuvieron {len(viewport_results)}"
        )
    if not all(item.get("synthetic_login_completed") for item in viewport_results):
        raise RuntimeError("No se completó el acceso con cuenta sintética en cada viewport/snapshot.")
    if any(item.get("central_one_dispatch_attempts", 0) for item in viewport_results):
        raise RuntimeError("La auditoría intentó despachar a Central One.")
    if any(item.get("unexpected_write_attempts") for item in viewport_results):
        raise RuntimeError("La auditoría intentó una escritura real o no simulada.")
    if any(item.get("blocked_external_mutations") for item in viewport_results):
        raise RuntimeError("La auditoría detectó una mutación externa.")
    if any(item.get("external_navigation_attempts") for item in viewport_results):
        raise RuntimeError("La auditoría detectó navegación externa inesperada.")
    if any(len(item.get("payment_methods_previewed", [])) != 3 for item in viewport_results):
        raise RuntimeError("No se inspeccionaron los tres métodos directos en los cuatro recorridos.")
    expected_submethod_ids = {"transfermovil", "enzona", "mitransfer", "banca_remota"}
    if any(set(item.get("transfer_submethods_previewed", [])) != expected_submethod_ids for item in viewport_results):
        raise RuntimeError("No se verificaron los cuatro submétodos CUP en cada snapshot y viewport.")
    candidate_statuses = {
        "transfermovil": "Automático en pocos segundos",
        "enzona": "Aprobación manual · menos de 10 minutos",
        "mitransfer": "Aprobación manual · menos de 10 minutos",
        "banca_remota": "Aprobación manual · menos de 10 minutos",
    }
    for item in viewport_results:
        if "DESPUÉS" in str(item.get("snapshot", "")):
            if item.get("transfer_submethod_statuses") != candidate_statuses:
                raise RuntimeError(
                    "Los estados visibles del candidato no coinciden con los textos esperados: "
                    f"{item.get('transfer_submethod_statuses')}"
                )
    if any(item.get("synthetic_order_status") != "payment_review" for item in viewport_results):
        raise RuntimeError("El pedido sintético no terminó exclusivamente en payment_review.")
    if any(not item.get("synthetic_proof_uploaded") for item in viewport_results):
        raise RuntimeError("No se simuló el comprobante local en cada snapshot y viewport.")
    candidate_viewports = [
        item for item in viewport_results
        if "DESPUÉS" in str(item.get("snapshot", "")) or "candidato" in str(item.get("snapshot", "")).casefold()
    ]
    if len(candidate_viewports) != len(VIEWPORTS):
        raise RuntimeError("No se verificaron todos los viewports del candidato.")
    if any(not item.get("payment_brand_icons_loaded") for item in candidate_viewports):
        missing = [
            {
                "viewport": item.get("viewport"),
                "icons": item.get("payment_brand_icon_status", []),
            }
            for item in candidate_viewports if not item.get("payment_brand_icons_loaded")
        ]
        raise RuntimeError(f"Uno o más logotipos CUP no cargaron en el candidato: {missing}")
    if any(not item.get("coronas_icon_loaded") for item in candidate_viewports):
        missing = [
            {"viewport": item.get("viewport"), "icon": item.get("coronas_icon_status", {})}
            for item in candidate_viewports if not item.get("coronas_icon_loaded")
        ]
        raise RuntimeError(f"El icono oficial de Coronas no cargó en el candidato: {missing}")
    if any(not item.get("compact_recommendation_label_checked") for item in candidate_viewports):
        raise RuntimeError("La etiqueta recomendada de Transfermóvil no se verificó en todos los viewports.")

    interaction = {
        "executed": True,
        "scope": "customer_payment_selector_and_checkout_only",
        "baseline_source": "main",
        "candidate_source": "PR #186 candidate",
        "viewports": ["1365x900", "390x844", "360x800"],
        "snapshots": ["ANTES · main", "DESPUÉS · candidato"],
        "synthetic_authentication_completed": True,
        "real_supabase_contacted": False,
        "all_supabase_requests_intercepted": True,
        "synthetic_order_count": sum(int(item.get("synthetic_order_count", 0)) for item in viewport_results),
        "synthetic_order_status": "payment_review",
        "synthetic_proof_uploads": sum(1 for item in viewport_results if item.get("synthetic_proof_uploaded")),
        "payment_methods_previewed": ["Transferencia CUP", "USDT", "Saldo móvil"],
        "brand_asset_load_results": [
            {
                "snapshot": item.get("snapshot"),
                "viewport": item.get("viewport"),
                "coronas_icon_loaded": item.get("coronas_icon_loaded", False),
                "compact_recommendation_label_checked": item.get("compact_recommendation_label_checked", False),
                "compact_recommendation_geometry": item.get("compact_recommendation_geometry", {}),
                "payment_brand_icons_loaded": item.get("payment_brand_icons_loaded", False),
                "payment_brand_icons": item.get("payment_brand_icon_status", []),
            }
            for item in viewport_results
        ],
        "payment_brand_icons_loaded_in_all_snapshots": all(
            item.get("payment_brand_icons_loaded") for item in viewport_results
        ),
        "coronas_icon_loaded_in_all_snapshots": all(
            item.get("coronas_icon_loaded") for item in viewport_results
        ),
        "transfer_submethods_previewed": ["Transfermóvil", "EnZona", "Bolsa MiTransfer", "iPhone"],
        "transfer_submethod_statuses_by_snapshot_viewport": [
            {
                "snapshot": item.get("snapshot"),
                "viewport": item.get("viewport"),
                "statuses": item.get("transfer_submethod_statuses", {}),
            }
            for item in viewport_results
        ],
        "manual_submethod_status": "Aprobación manual · menos de 10 minutos",
        "automatic_transfer_status": "Automático en pocos segundos",
        "synthetic_player_validations": sum(int(item.get("player_id_validations", 0)) for item in viewport_results),
        "central_one_dispatch_attempts": 0,
        "unexpected_supabase_write_attempts": 0,
        "admin_pages_accessed": False,
        "admin_review_skipped_by_scope": True,
        "per_snapshot_viewport": viewport_results,
        "note": "Cuenta sintética, fixture local, comprobante demo y pedidos en memoria. Supabase interceptado; no se contacta proveedor, no se modifica saldo y no se despacha nada.",
    }
    reports = build_reports(captures, GROUPS, output, generated_at, page_results)
    write_summary(
        captures,
        output / "resumen-visual.json",
        generated_at,
        results=page_results,
        interaction_summary=interaction,
        public_comparison={
            "before_after_enabled": True,
            "snapshots": ["ANTES · main", "DESPUÉS · candidato"],
            "routes_per_snapshot": 1,
            "viewports": ["1365x900", "390x844", "360x800"],
            "public_page_view_count": 0,
            "scope_note": "Auditoría focalizada de selector de métodos y checkout; no incluye las 13 rutas públicas ni el panel admin.",
        },
    )
    check_artifact_size(output, 40 * 1024 * 1024)
    return reports


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--baseline", required=True, type=Path)
    parser.add_argument("--candidate", default=Path("."), type=Path)
    parser.add_argument("--output", default=Path("payment-review-output"), type=Path)
    args = parser.parse_args()
    reports = run_review(args.baseline, args.candidate, args.output)
    for report in reports:
        print(f"Generated {report} ({report.stat().st_size} bytes)")
    print(f"Captures: {sum(1 for _ in (args.output / 'captures').glob('*.jpg'))}")
    print(f"Summary: {args.output / 'resumen-visual.json'}")


if __name__ == "__main__":
    main()
