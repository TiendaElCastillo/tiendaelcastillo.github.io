"""Interactive visual audit of the customer checkout with a fully mocked backend.

The baseline and candidate sites are served locally. Every request to the production
Supabase URL is intercepted and answered with synthetic fixtures. No customer account,
production row, payment, balance change, or Central One order is ever created.
"""
from __future__ import annotations

import json
import re
import threading
import tempfile
from datetime import datetime, timezone
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any
from urllib.parse import parse_qs, urlparse

from PIL import Image, ImageDraw, ImageFont
from playwright.sync_api import Browser, Page, sync_playwright

SUPABASE_HOST = "kfllglkfncebpknnugnx.supabase.co"
USER_ID = "00000000-0000-4000-8000-000000000001"
PRODUCT_ID = "00000000-0000-4000-8000-000000000002"
VALIDATION_TOKEN = "00000000-0000-4000-8000-000000000003"
ORDER_CODE = "DEMO-VISUAL-001"

PROFILE = {
    "id": USER_ID,
    "email": "auditoria-visual@example.invalid",
    "full_name": "Cuenta simulada",
    "role": "customer",
    "created_at": "2026-01-01T00:00:00Z",
}

ADMIN_PROFILE = {
    **PROFILE,
    "id": "00000000-0000-4000-8000-000000000099",
    "email": "auditoria-admin@example.invalid",
    "full_name": "Administración simulada",
    "role": "admin",
}

PRODUCT = {
    "id": PRODUCT_ID,
    "game": "Free Fire",
    "name": "110 diamantes",
    "description": "Producto ficticio empleado únicamente para la auditoría visual.",
    "amount": 110,
    "price_transfer": 100,
    "price_mobile": 120,
    "price_usdt": 1,
    "active": True,
    "storefront_visible": True,
    "provider_product_id": "SYNTHETIC-ONLY-NEVER-SEND",
    "provider_region": "LATAM",
    "provider_validation_supported": True,
    "provider_image_url": None,
    "provider_target_fields": ["player_id"],
    "provider_target_schema": [{"key": "player_id", "type": "text", "label": "Player ID"}],
    "provider_requires_target": True,
    "provider_status": "active",
    "provider_in_stock": True,
}

PAYMENT_METHODS = [
    {
        "id": "00000000-0000-4000-8000-000000000010",
        "name": "Transferencia CUP",
        "instructions": "Tarjeta: 1234567890123456\nMóvil a confirmar: +5350000000",
        "active": True,
    },
    {
        "id": "00000000-0000-4000-8000-000000000011",
        "name": "Saldo móvil",
        "instructions": "Número: +5350000000",
        "active": True,
    },
    {
        "id": "00000000-0000-4000-8000-000000000012",
        "name": "USDT",
        "instructions": "Red: BNB Smart Chain (BEP20)\nDirección: 0x1111111111111111111111111111111111111111",
        "active": True,
    },
    {
        "id": "00000000-0000-4000-8000-000000000013",
        "name": "EnZona",
        "instructions": "Cuenta o tarjeta: 1234567890123456\nMóvil a confirmar: +5350000000\nNúmero de transferencia: AUDITENZ123\nCaptura completa y sin recortar",
        "active": True,
    },
    {
        "id": "00000000-0000-4000-8000-000000000014",
        "name": "Bolsa MiTransfer",
        "instructions": "Número de teléfono de destino: +5350000000\nNúmero de transferencia: AUDITMIT123\nCaptura de confirmación",
        "active": True,
    },
    {
        "id": "00000000-0000-4000-8000-000000000015",
        "name": "iPhone",
        "instructions": "Cuenta o tarjeta: 1234567890123456\nCaptura de confirmación",
        "active": True,
    },
]

WALLET_SETTINGS = {
    "cup_per_corona": 1200,
    "mobile_units_per_corona": 255,
    "usdt_network": "BNB Smart Chain (BEP20)",
    "usdt_address": "0x1111111111111111111111111111111111111111",
}

ALLOWED_MOCK_POSTS = {
    "/auth/v1/token",
    "/functions/v1/central-one-player-validate",
    "/rest/v1/rpc/prepare_direct_order_proof",
    "/rest/v1/rpc/create_direct_order_with_payment_proof",
    "/storage/v1/object/payment-proofs/",
}

FORBIDDEN_DISPATCH_PATHS = {
    "/functions/v1/central-one-order",
    "/functions/v1/central-one-sync",
    "/rest/v1/rpc/create_wallet_order",
    "/rest/v1/rpc/claim_central_one_order",
    "/rest/v1/rpc/claim_central_one_wallet_order",
    "/rest/v1/rpc/finish_central_one_order",
}

# This exact action only reads the administrative pause state. Every other action
# sent to central-one-order remains blocked by default in visual-audit sessions.
CENTRAL_ONE_ADMIN_READ_ONLY_ACTIONS = {"dispatch_control_get"}
ETE_CUBACEL_ADMIN_READ_ONLY_ACTIONS = {"list_devices", "list_payment_events"}


def classify_central_one_admin_action(action: str) -> str:
    return (
        "synthetic-read-only-control"
        if str(action or "").strip() in CENTRAL_ONE_ADMIN_READ_ONLY_ACTIONS
        else "blocked-central-one-dispatch"
    )


def classify_ete_cubacel_admin_action(action: str) -> str:
    return (
        "synthetic-read-only-admin-query"
        if str(action or "").strip() in ETE_CUBACEL_ADMIN_READ_ONLY_ACTIONS
        else "blocked-ete-cubacel-admin-mutation"
    )


READ_ONLY_RPC = {
    "get_wallet_deposit_settings",
    "get_wallet_referral_summary",
    "get_wallet_referral_admin_summary",
    "get_total_delivered_recargas",
    "admin_get_user_security_summary",
}


def classify_supabase_write(method: str, path: str) -> str:
    """Return the one permitted handling class for a mocked write request."""
    method = str(method).upper()
    path = str(path).split("?", 1)[0]
    if path in FORBIDDEN_DISPATCH_PATHS:
        return "blocked-central-one-dispatch"
    if method == "POST" and path == "/functions/v1/central-one-read":
        return "synthetic-mock"
    if method == "POST" and path == "/rest/v1/central_one_catalog_snapshots":
        return "synthetic-mock"
    if method == "POST" and path in {
        "/auth/v1/token",
        "/functions/v1/central-one-player-validate",
        "/rest/v1/rpc/prepare_direct_order_proof",
        "/rest/v1/rpc/create_direct_order_with_payment_proof",
    }:
        return "synthetic-mock"
    if method in {"POST", "PUT"} and path.startswith("/storage/v1/object/payment-proofs/"):
        return "synthetic-storage-mock"
    if method == "POST" and path.startswith("/rest/v1/rpc/") and path.rsplit("/", 1)[-1] in READ_ONLY_RPC:
        return "synthetic-read-only-rpc"
    return "blocked-unexpected-write"


def prepare_local_audit_html(html: str) -> str:
    """Remove the maintenance gate only from an ephemeral Playwright-served copy."""
    result = re.sub(
        r'<script>window\.CASTLE_MAINTENANCE_ENABLED=true;</script>',
        "",
        str(html),
        count=1,
        flags=re.IGNORECASE,
    )
    result = re.sub(
        r'<section id="castleMaintenanceScreen"[^>]*>.*?</section>\s*',
        "",
        result,
        count=1,
        flags=re.IGNORECASE | re.DOTALL,
    )
    result = re.sub(
        r'<link rel="stylesheet" href="./assets/maintenance-mode\.css[^"]*">',
        "",
        result,
        count=1,
        flags=re.IGNORECASE,
    )
    result = re.sub(
        r'<script src="./assets/maintenance-mode\.js[^"]*" defer></script>',
        "",
        result,
        count=1,
        flags=re.IGNORECASE,
    )
    if "castleMaintenanceScreen" in result or "maintenance-mode.js" in result:
        raise RuntimeError("No se pudo aislar el modo mantenimiento en el HTML local de auditoría.")
    return result


class QuietHandler(SimpleHTTPRequestHandler):
    def log_message(self, _format: str, *_args: Any) -> None:
        return


def start_local_site(root: Path) -> tuple[ThreadingHTTPServer, threading.Thread, str]:
    root = Path(root).resolve()
    index_path = root / "index.html"
    if not index_path.is_file():
        raise FileNotFoundError(f"No se encontró index.html en el snapshot: {root}")
    local_index = prepare_local_audit_html(index_path.read_text(encoding="utf-8")).encode("utf-8")

    class LocalAuditHandler(QuietHandler):
        def _serve_local_index(self, *, head_only: bool = False) -> None:
            self.send_response(200)
            self.send_header("Content-Type", "text/html; charset=utf-8")
            self.send_header("Content-Length", str(len(local_index)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            if not head_only:
                self.wfile.write(local_index)

        def do_GET(self) -> None:
            request_path = urlparse(self.path).path
            if request_path in {"", "/", "/index.html"}:
                self._serve_local_index()
                return
            super().do_GET()

        def do_HEAD(self) -> None:
            request_path = urlparse(self.path).path
            if request_path in {"", "/", "/index.html"}:
                self._serve_local_index(head_only=True)
                return
            super().do_HEAD()

    handler = partial(LocalAuditHandler, directory=str(root))
    server = ThreadingHTTPServer(("127.0.0.1", 0), handler)
    server.daemon_threads = True
    thread = threading.Thread(target=server.serve_forever, daemon=True)
    thread.start()
    host, port = server.server_address
    return server, thread, f"http://{host}:{port}"


def _cors_headers() -> dict[str, str]:
    return {
        "Access-Control-Allow-Origin": "*",
        "Access-Control-Allow-Methods": "GET, HEAD, POST, PUT, PATCH, DELETE, OPTIONS",
        "Access-Control-Allow-Headers": "authorization, apikey, content-type, x-client-info, prefer, range, x-upsert, x-supabase-api-version, x-supabase-auth-api-version, x-supabase-client-platform, x-supabase-client-platform-version, x-supabase-client-runtime, x-supabase-client-runtime-version",
        "Access-Control-Expose-Headers": "content-range, x-total-count, x-supabase-api-version",
        "Content-Type": "application/json; charset=utf-8",
        "Cache-Control": "no-store",
    }


class SyntheticBackend:
    """In-memory Supabase stand-in with a deny-by-default write policy."""

    def __init__(self, profile: dict[str, Any] | None = None) -> None:
        self.profile = dict(profile or PROFILE)
        self.fake_order: dict[str, Any] | None = None
        self.fake_catalog_snapshot: dict[str, Any] | None = None
        self.order_create_count = 0
        self.player_validation_count = 0
        self.proof_upload_count = 0
        self.supabase_intercept_count = 0
        self.synthetic_writes: list[str] = []
        self.unexpected_write_attempts: list[str] = []
        self.central_one_attempts: list[str] = []
        self.central_one_read_calls: list[str] = []
        self.central_one_control_reads: list[str] = []
        self.ete_cubacel_admin_read_calls: list[str] = []
        self.blocked_external_mutations: list[str] = []
        self.external_navigation_attempts: list[str] = []

    @staticmethod
    def _post_json(route) -> dict[str, Any]:
        try:
            value = json.loads(route.request.post_data or "{}")
            return value if isinstance(value, dict) else {}
        except (json.JSONDecodeError, TypeError):
            return {}

    def _fulfill_json(self, route, value: Any, status: int = 200, extra_headers: dict[str, str] | None = None) -> None:
        headers = _cors_headers()
        if extra_headers:
            headers.update(extra_headers)
        route.fulfill(
            status=status,
            headers=headers,
            body=json.dumps(value, ensure_ascii=False, separators=(",", ":")),
        )

    def _fulfill_empty(self, route, status: int = 200, extra_headers: dict[str, str] | None = None) -> None:
        headers = _cors_headers()
        if extra_headers:
            headers.update(extra_headers)
        route.fulfill(status=status, headers=headers, body="")

    def _create_fake_order(self, payload: dict[str, Any]) -> dict[str, Any]:
        method = str(payload.get("p_payment_method") or "Saldo móvil")
        if method not in {"Transferencia CUP", "Saldo móvil", "USDT"}:
            raise ValueError("La auditoría solo puede crear pedidos directos sintéticos; Coronas está prohibido.")
        if self.order_create_count >= 1:
            raise ValueError("Solo se permite un pedido sintético por recorrido de prueba.")
        self.order_create_count += 1
        now = datetime.now(timezone.utc).replace(microsecond=0).isoformat()
        price = {
            "Transferencia CUP": PRODUCT["price_transfer"],
            "Saldo móvil": PRODUCT["price_mobile"],
            "USDT": PRODUCT["price_usdt"],
        }.get(method, 0)
        order_id = str(payload.get("p_order_id") or "00000000-0000-4000-8000-000000000099")
        self.fake_order = {
            "id": order_id,
            "order_code": ORDER_CODE,
            "user_id": self.profile["id"],
            "product_id": PRODUCT_ID,
            "game": "Free Fire",
            "package_name": "110 diamantes · DEMO",
            "player_id": str(payload.get("p_player_id") or "123456789"),
            "player_name": str(payload.get("p_player_name") or "Jugador simulado"),
            "payment_method": method,
            "payment_source": "direct",
            "price": price,
            "status": "payment_review",
            "proof_path": f"{self.profile['id']}/{order_id}/comprobante-demo.webp",
            "payment_reference": payload.get("p_reference"),
            "payment_sender_phone": payload.get("p_sender_phone"),
            "payment_reported_amount": None,
            "created_at": now,
            "updated_at": now,
            "player_id_validated": True,
            "player_id_validated_at": now,
            "provider_product_id": PRODUCT["provider_product_id"],
            "provider_region": PRODUCT["provider_region"],
            "central_one_status": "not_submitted",
            "central_one_order_id": None,
            "central_one_submitted_at": None,
            "central_one_idempotency_key": None,
            "paid_at": None,
            "payment_confirmed_at": None,
        }
        return {
            "order_id": order_id,
            "order_code": ORDER_CODE,
            "status": "payment_review",
            "already_processed": False,
            "order_created": True,
        }

    def _route_supabase(self, route) -> None:
        request = route.request
        method = request.method.upper()
        parsed = urlparse(request.url)
        path = parsed.path
        self.supabase_intercept_count += 1

        if method == "OPTIONS":
            self._fulfill_empty(route)
            return

        if path == "/functions/v1/central-one-order" and method == "POST":
            payload = self._post_json(route)
            action = str(payload.get("action") or "")
            classification = classify_central_one_admin_action(action)
            if classification == "synthetic-read-only-control":
                self.central_one_control_reads.append(action)
                self.synthetic_writes.append(f"synthetic_central_one_control:{action}")
                self._fulfill_json(route, {
                    "ok": True,
                    "paused": True,
                    "reason": "SIMULACIÓN: estado ficticio de auditoría; no se consultó ni modificó el despacho real.",
                    "updated_at": "2026-12-29T00:00:00Z",
                    "synthetic": True,
                })
                return
            # Submit, refresh, pause/resume and any unknown action stay blocked.
            self.central_one_attempts.append(path)
            self._fulfill_json(route, {
                "code": "AUDIT_CENTRAL_ONE_BLOCKED",
                "message": f"Central One action '{action or 'unknown'}' is prohibited in visual audit.",
            }, 403)
            return

        if path == "/functions/v1/ete-cubacel-api" and method == "POST":
            payload = self._post_json(route)
            action = str(payload.get("action") or "")
            classification = classify_ete_cubacel_admin_action(action)
            if classification == "synthetic-read-only-admin-query":
                self.ete_cubacel_admin_read_calls.append(action)
                self.synthetic_writes.append(f"synthetic_ete_cubacel_admin_read:{action}")
                if action == "list_devices":
                    response = {"ok": True, "devices": [], "synthetic": True}
                else:
                    response = {
                        "ok": True,
                        "ete_events": [],
                        "transfer_events": [],
                        "synthetic": True,
                    }
                self._fulfill_json(route, response)
                return
            self.unexpected_write_attempts.append(path)
            self._fulfill_json(route, {
                "code": "AUDIT_ETE_CUBACEL_MUTATION_BLOCKED",
                "message": f"ETECSA reader action '{action or 'unknown'}' is prohibited in visual audit.",
            }, 403)
            return

        if path in FORBIDDEN_DISPATCH_PATHS and method in {"POST", "PUT", "PATCH", "DELETE"}:
            self.central_one_attempts.append(path)
            self._fulfill_json(route, {"code": "AUDIT_CENTRAL_ONE_BLOCKED", "message": "Central One dispatch is prohibited in visual audit."}, 403)
            return

        if path == "/functions/v1/central-one-read" and method == "POST":
            payload = self._post_json(route)
            action = str(payload.get("action") or "unknown")
            self.central_one_read_calls.append(action)
            self.synthetic_writes.append(f"synthetic_central_one_read:{action}")
            data = {
                "items": [],
                "products": [],
                "balance": 0,
                "currency": "USDT",
                "status": "connected",
                "message": "Respuesta ficticia de auditoría; no se contactó al proveedor.",
            }
            self._fulfill_json(route, {"provider_status": 200, "data": data, "synthetic": True})
            return

        if path == "/rest/v1/central_one_catalog_snapshots" and method == "POST":
            self.synthetic_writes.append("synthetic_admin_catalog_snapshot")
            payload = self._post_json(route)
            self.fake_catalog_snapshot = {
                **payload,
                "fetched_at": datetime.now(timezone.utc).replace(microsecond=0).isoformat(),
            }
            self._fulfill_empty(route, status=201)
            return

        if path == "/auth/v1/token" and method == "POST":
            self.synthetic_writes.append("synthetic_auth_session")
            now = datetime.now(timezone.utc).replace(microsecond=0).isoformat()
            user = {
                **self.profile,
                "aud": "authenticated",
                "role": "authenticated",
                "email_confirmed_at": now,
                "last_sign_in_at": now,
                "app_metadata": {"provider": "email", "providers": ["email"]},
                "user_metadata": {"full_name": self.profile["full_name"]},
                "identities": [],
            }
            session = {
                "access_token": "synthetic-only-access-token",
                "token_type": "bearer",
                "expires_in": 3600,
                "expires_at": int(datetime.now(timezone.utc).timestamp()) + 3600,
                "refresh_token": "synthetic-only-refresh-token",
                "user": user,
            }
            self._fulfill_json(route, session)
            return

        if path == "/auth/v1/user" and method == "GET":
            self._fulfill_json(route, {
                **self.profile,
                "aud": "authenticated",
                "role": "authenticated",
                "app_metadata": {"provider": "email", "providers": ["email"]},
                "user_metadata": {"full_name": self.profile["full_name"]},
            })
            return

        if path == "/functions/v1/central-one-player-validate" and method == "POST":
            self.player_validation_count += 1
            region = "LATAM"
            self._fulfill_json(route, {
                "valid": True,
                "validation_token": VALIDATION_TOKEN,
                "expires_in_seconds": 600,
                "player_name": "Jugador simulado",
                "region": region,
                "synthetic": True,
            })
            return

        if path.startswith("/rest/v1/rpc/") and method == "POST":
            rpc_name = path.rsplit("/", 1)[-1]
            classification = classify_supabase_write(method, path)
            if classification == "blocked-central-one-dispatch":
                self.central_one_attempts.append(path)
                self._fulfill_json(route, {"code": "AUDIT_CENTRAL_ONE_BLOCKED", "message": "Central One dispatch is prohibited in visual audit."}, 403)
                return
            if rpc_name in READ_ONLY_RPC:
                self.synthetic_writes.append(f"mocked_read_rpc:{rpc_name}")
                if rpc_name == "get_wallet_deposit_settings":
                    self._fulfill_json(route, WALLET_SETTINGS)
                elif rpc_name == "get_wallet_referral_summary":
                    self._fulfill_json(route, {
                        "code": "AUDIT0001",
                        "invite_linked": True,
                        "referrals_count": 0,
                        "rewarded_count": 0,
                        "earned_usd": 0,
                    })
                elif rpc_name == "get_wallet_referral_admin_summary":
                    self._fulfill_json(route, {"referrals_count": 0, "rewarded_count": 0, "earned_usd": 0, "referrals": []})
                elif rpc_name == "admin_get_user_security_summary":
                    self._fulfill_json(route, [])
                else:
                    self._fulfill_json(route, 0)
                return
            if rpc_name == "prepare_direct_order_proof":
                payload = self._post_json(route)
                self.synthetic_writes.append("synthetic_proof_prepare")
                order_id = str(payload.get("p_order_id") or "00000000-0000-4000-8000-000000000099")
                self._fulfill_json(route, {
                    "order_id": order_id,
                    "object_path": f"{self.profile['id']}/{order_id}/comprobante-demo.webp",
                    "already_attached": False,
                    "expires_at": datetime.now(timezone.utc).isoformat(),
                    "synthetic": True,
                })
                return
            if rpc_name == "create_direct_order_with_payment_proof":
                payload = self._post_json(route)
                self.synthetic_writes.append("synthetic_direct_order_create")
                self._fulfill_json(route, self._create_fake_order(payload))
                return
            self.unexpected_write_attempts.append(path)
            self._fulfill_json(route, {"code": "AUDIT_WRITE_DENIED", "message": "Unexpected Supabase write blocked by visual audit."}, 403)
            return

        if path.startswith("/storage/v1/object/payment-proofs/") and method in {"POST", "PUT"}:
            classification = classify_supabase_write(method, path)
            if classification != "synthetic-storage-mock":
                self.unexpected_write_attempts.append(path)
                self._fulfill_json(route, {"message": "Storage write denied."}, 403)
                return
            self.synthetic_writes.append("synthetic_proof_upload")
            self.proof_upload_count += 1
            self._fulfill_json(route, {
                "Key": path.split("/storage/v1/object/", 1)[-1],
                "Id": "synthetic-storage-object",
                "synthetic": True,
            })
            return

        if method in {"POST", "PUT", "PATCH", "DELETE"}:
            classification = classify_supabase_write(method, path)
            if classification == "blocked-central-one-dispatch":
                self.central_one_attempts.append(path)
            else:
                self.unexpected_write_attempts.append(path)
            self._fulfill_json(route, {"code": "AUDIT_WRITE_DENIED", "message": "Production writes are denied during visual audit."}, 403)
            return

        if method == "HEAD":
            count = 1 if path == "/rest/v1/orders" and self.fake_order else 0
            self._fulfill_empty(route, extra_headers={"Content-Range": f"0-0/{count}"})
            return

        if method in {"GET"}:
            if path == "/rest/v1/profiles":
                data = [self.profile]
            elif path == "/rest/v1/central_one_catalog_snapshots":
                data = [self.fake_catalog_snapshot] if self.fake_catalog_snapshot else []
            elif path == "/rest/v1/pricing_settings":
                data = [{"id": 1, "usdt_cup_rate": 1200, "markup_percent": 13, "mobile_units_per_usdt": 255, "updated_at": "2026-12-01T00:00:00Z"}]
            elif path in {"/rest/v1/pricing_rate_history", "/rest/v1/central_one_catalog_sync_status", "/rest/v1/wallet_deposits", "/rest/v1/wallet_transactions", "/rest/v1/support_tickets"}:
                data = []
            elif path == "/rest/v1/products":
                data = [PRODUCT]
            elif path == "/rest/v1/payment_methods":
                data = PAYMENT_METHODS
            elif path == "/rest/v1/orders":
                data = [self.fake_order] if self.fake_order else []
                query = parse_qs(parsed.query)
                wanted_status = next(iter(query.get("status", [])), "")
                if wanted_status.startswith("eq.") and data and data[0]["status"] != wanted_status[3:]:
                    data = []
            else:
                data = []
            self._fulfill_json(route, data, extra_headers={"Content-Range": f"0-{max(0, len(data)-1)}/{len(data)}"})
            return

        self._fulfill_json(route, {"code": "AUDIT_METHOD_DENIED", "message": f"Method {method} denied."}, 405)

    def route(self, route) -> None:
        request = route.request
        parsed = urlparse(request.url)
        host = (parsed.hostname or "").lower()
        method = request.method.upper()
        path = parsed.path or "/"

        if host.endswith("centraloneglobal.com"):
            self.central_one_attempts.append(f"{method} https://{host}{path}")
            route.abort("blockedbyclient")
            return

        if host == SUPABASE_HOST or host.endswith(".supabase.co"):
            self._route_supabase(route)
            return

        if (
            "posthog" in host
            or "google-analytics.com" in host
            or "googletagmanager.com" in host
            or (host in {"google.com", "www.google.com"} and path.startswith("/g/collect"))
        ):
            route.abort("blockedbyclient")
            return

        if method not in {"GET", "HEAD", "OPTIONS"}:
            self.blocked_external_mutations.append(f"{method} {host}{path}")
            route.abort("blockedbyclient")
            return

        if request.is_navigation_request() and host not in {"127.0.0.1", "localhost"}:
            self.external_navigation_attempts.append(f"{method} {host}{path}")
            route.abort("blockedbyclient")
            return

        route.continue_()


def _make_synthetic_proof(path: Path) -> None:
    image = Image.new("RGB", (1000, 620), "white")
    draw = ImageDraw.Draw(image)
    try:
        font = ImageFont.truetype("DejaVuSans-Bold.ttf", 38)
        subfont = ImageFont.truetype("DejaVuSans.ttf", 26)
    except OSError:
        font = ImageFont.load_default()
        subfont = ImageFont.load_default()
    draw.rectangle((20, 20, 980, 600), outline="#1f5ca8", width=8)
    draw.text((75, 150), "SIMULACION DE AUDITORIA", fill="#1f5ca8", font=font)
    draw.text((75, 235), "NO ES UN COMPROBANTE REAL", fill="#b42318", font=font)
    draw.text((75, 340), "No se envio dinero ni se acredito ningun pago.", fill="#263445", font=subfont)
    draw.text((75, 405), "Archivo de prueba local; se descarta al terminar.", fill="#263445", font=subfont)
    image.save(path, format="PNG", optimize=True)


def _safe_url(url: str) -> str:
    parsed = urlparse(str(url))
    if parsed.scheme not in {"http", "https"} or not parsed.hostname:
        return "[URL no disponible]"
    netloc = parsed.hostname + (f":{parsed.port}" if parsed.port else "")
    from urllib.parse import urlunparse
    return urlunparse((parsed.scheme, netloc, parsed.path or "/", "", "", ""))[:500]


def _capture_filename(snapshot: str, viewport_name: str, group_id: str, index: int) -> str:
    """Build a deterministic filename that cannot collide across report groups."""
    if index < 1:
        raise ValueError("capture index must be a positive integer")
    if viewport_name not in {"desktop", "mobile", "mobile-narrow"}:
        raise ValueError("unsupported capture viewport")
    if not re.fullmatch(r"[a-z0-9-]+", group_id):
        raise ValueError("capture group id must be a lowercase slug")
    snapshot_slug = re.sub(r"[^a-z0-9]+", "-", snapshot.lower()).strip("-")
    if not snapshot_slug:
        raise ValueError("capture snapshot must contain a safe label")
    return f"{snapshot_slug}-{group_id}-{viewport_name}-{index:03d}.jpg"


def _capture_state(
    page: Page,
    screenshot_dir: Path,
    snapshot: str,
    viewport: dict[str, Any],
    group_id: str,
    group_title: str,
    page_name: str,
    index: int,
    captures: list[dict[str, Any]],
    diagnostics: list[dict[str, Any]],
) -> None:
    screenshot_dir.mkdir(parents=True, exist_ok=True)
    filename = _capture_filename(snapshot, viewport["name"], group_id, index)
    target = screenshot_dir / filename
    page.screenshot(
        path=str(target),
        type="jpeg",
        quality=76,
        full_page=False,
        animations="disabled",
        caret="hide",
    )
    captures.append({
        "group_id": group_id,
        "group_title": group_title,
        "page_name": f"{snapshot} · {page_name}",
        "requested_path": "/",
        "url": "https://tiendaelcastillo.github.io/",
        "page_title": f"{snapshot} · {page_name}",
        "viewport_name": viewport["name"],
        "viewport_width": int(viewport["width"]),
        "viewport_height": int(viewport["height"]),
        "scroll_y": int(page.evaluate("() => window.scrollY")),
        "screenshot_index": index,
        "screenshot_path": str(target),
        "http_status": 200,
        "error": None,
        "diagnostics": list(diagnostics),
        "truncated": False,
        "synthetic": True,
        "snapshot": snapshot,
    })


def _wait_visible(page: Page, selector: str, timeout: int = 15000) -> None:
    page.locator(selector).wait_for(state="visible", timeout=timeout)


def _wait_for_admin_section(page: Page, section: str, timeout: int = 15000) -> int:
    """Wait for every panel mapped to an admin tab; some tabs intentionally contain multiple panels."""
    valid_sections = {
        "overview", "orders", "wallet", "products",
        "payments", "pricing", "central", "support",
    }
    if section not in valid_sections:
        raise ValueError(f"Sección administrativa no permitida en la auditoría: {section}")

    panels = page.locator(f'#admin [data-admin-section="{section}"]')
    count = panels.count()
    if count == 0:
        raise RuntimeError(f"No se encontró ningún panel administrativo para: {section}")

    for index in range(count):
        panels.nth(index).wait_for(state="visible", timeout=timeout)
    return count


def _navigate_store_view(page: Page, name: str, timeout: int = 10000) -> None:
    """Use a visible navigation control, falling back to the app's own router on compact layouts."""
    view_ids = {
        "home": "homeView",
        "games": "gamesView",
        "wallet": "walletView",
        "orders": "ordersView",
        "profile": "profileView",
        "notifications": "notificationsView",
        "help": "helpView",
        "guides": "guidesView",
        "support": "supportView",
        "faq": "faqView",
        "legal": "legalView",
        "privacy": "privacyView",
        "terms": "termsView",
        "search": "searchView",
        "checkout": "checkoutView",
    }
    if name not in view_ids:
        raise ValueError(f"Vista no contemplada en auditoría: {name}")
    button = page.locator(f"#bottomNav [data-view='{name}']")
    if button.count() and button.is_visible():
        button.click()
    else:
        page.evaluate("(viewName) => window.showView(viewName)", name)
    _wait_visible(page, f"#{view_ids[name]}", timeout=timeout)


def _click_and_wait_payment(page: Page, method: str, short_label: str) -> None:
    target = page.locator("#gamePaymentChoices .game-method").filter(has_text=short_label).first
    target.wait_for(state="visible", timeout=15000)
    target.click()
    page.locator("#gameDetailPlans [data-buy-product]").first.wait_for(state="visible", timeout=15000)
    page.locator("#gameDetailPlans [data-buy-product]").first.click()
    page.locator("#checkoutView").wait_for(state="visible", timeout=15000)
    page.locator("#checkoutStagePlayer").wait_for(state="visible", timeout=15000)
    if page.locator("#payment").input_value() != method:
        raise AssertionError(f"El checkout no fijó el método esperado: {method}")


def _run_one_viewport(
    browser: Browser,
    root: Path,
    snapshot: str,
    viewport: dict[str, Any],
    screenshot_dir: Path,
    proof_path: Path,
) -> tuple[list[dict[str, Any]], dict[str, Any]]:
    server, thread, base_url = start_local_site(root)
    backend = SyntheticBackend()
    captures: list[dict[str, Any]] = []
    diagnostics: list[dict[str, Any]] = []
    result: dict[str, Any] = {
        "snapshot": snapshot,
        "viewport": viewport["name"],
        "synthetic_login_completed": False,
        "player_id_validations": 0,
        "payment_methods_previewed": [],
        "payment_brand_icons_loaded": False,
        "payment_brand_icon_status": [],
        "coronas_icon_loaded": False,
        "coronas_icon_status": {},
        "synthetic_order_created": False,
        "synthetic_order_status": None,
        "synthetic_proof_uploaded": False,
        "central_one_dispatch_attempts": 0,
        "unexpected_write_attempts": [],
        "blocked_external_mutations": [],
        "external_navigation_attempts": [],
    }

    context = browser.new_context(
        viewport={"width": viewport["width"], "height": viewport["height"]},
        device_scale_factor=1,
        is_mobile=bool(viewport.get("is_mobile", False)),
        has_touch=bool(viewport.get("is_mobile", False)),
        color_scheme="light",
        locale="es-CU",
        service_workers="block",
        reduced_motion="reduce",
    )
    page = context.new_page()
    page.route("**/*", backend.route)
    if hasattr(page, "route_web_socket"):
        page.route_web_socket("**/realtime/v1/websocket*", lambda socket: socket.close())

    def on_console(message):
        if message.type == "error" and "ERR_BLOCKED_BY_CLIENT" not in message.text:
            diagnostics.append({"type": "console_error", "message": str(message.text)[:240]})

    def on_page_error(error):
        diagnostics.append({"type": "page_error", "message": str(error).splitlines()[0][:240]})

    page.on("console", on_console)
    page.on("pageerror", on_page_error)

    group_home = ("01-portada-y-catalogo", "Portada y catálogo general")
    group_ff = ("02-free-fire-y-booyah", "Free Fire y Pase Booyah")
    group_pay = ("05-pagos-y-seguimiento", "Pagos y seguimiento de pedidos")
    group_client = ("07-cuenta-cliente", "Cuenta del cliente · navegación")
    capture_index = 0

    def capture_customer_view(label: str) -> None:
        nonlocal capture_index
        capture_index += 1
        _capture_state(page, screenshot_dir, snapshot, viewport, *group_client,
                       label, capture_index, captures, diagnostics)

    try:
        response = page.goto(base_url + "/", wait_until="domcontentloaded", timeout=45000)
        if not response or response.status >= 400:
            raise RuntimeError(f"No cargó el snapshot {snapshot}: HTTP {response.status if response else 'sin respuesta'}")
        page.wait_for_load_state("networkidle", timeout=12000)
        _wait_visible(page, "#auth")
        capture_index += 1
        _capture_state(page, screenshot_dir, snapshot, viewport, *group_home,
                       f"Inicio de sesión · cuenta sintética", capture_index, captures, diagnostics)

        page.locator("#email").fill(PROFILE["email"])
        page.locator("#password").fill("clave-ficticia-de-auditoria")
        page.locator("#authSubmit").click()
        page.wait_for_function(
            "() => document.querySelector('#store') && !document.querySelector('#store').classList.contains('hidden')",
            timeout=20000,
        )
        page.wait_for_selector("#homeGames .game-tile:not([disabled])", timeout=20000)
        result["synthetic_login_completed"] = True

        capture_index += 1
        _capture_state(page, screenshot_dir, snapshot, viewport, *group_home,
                       "Tienda abierta · cuenta sintética", capture_index, captures, diagnostics)

        _navigate_store_view(page, "games")
        page.locator("#gamesTiles .game-tile:not([disabled])").filter(has_text="Free Fire").first.click()
        page.locator("#gamePaymentChoices .game-method").first.wait_for(state="visible", timeout=15000)
        page.locator("#gameDetailHero").wait_for(state="visible", timeout=15000)
        candidate_snapshot = "DESPUÉS" in snapshot or "candidato" in snapshot.casefold()
        result["compact_recommendation_label_checked"] = False
        if candidate_snapshot:
            recommended_card = page.locator("#gamePaymentChoices .game-method--recommended")
            recommended_card.wait_for(state="visible", timeout=10000)
            recommended_status = recommended_card.locator(".game-method-status--recommended")
            recommended_detail = recommended_card.locator(".game-method-copy>small")
            if recommended_status.inner_text().strip() != "Transfermóvil recomendado":
                raise AssertionError(
                    f"{snapshot}: etiqueta de recomendación inesperada: {recommended_status.inner_text()}"
                )
            if "Automático en pocos segundos" not in recommended_detail.inner_text():
                raise AssertionError("La tarjeta general no explica que Transfermóvil es automático en pocos segundos.")
            if "aprobación manual en menos de 10 minutos" not in recommended_detail.inner_text():
                raise AssertionError("La tarjeta general no explica el plazo manual de los otros submétodos.")
            compact_geometry = recommended_status.evaluate(
                """el => ({
                    width: el.clientWidth,
                    scrollWidth: el.scrollWidth,
                    left: el.getBoundingClientRect().left,
                    right: el.getBoundingClientRect().right,
                    viewportWidth: window.innerWidth
                })"""
            )
            if (
                compact_geometry["scrollWidth"] > compact_geometry["width"] + 1
                or compact_geometry["right"] > compact_geometry["viewportWidth"] - 1
            ):
                raise AssertionError(
                    f"{snapshot} ({viewport['width']} px): el badge recomendado desborda: {compact_geometry}"
                )
            result["compact_recommendation_label_checked"] = True
            result["compact_recommendation_geometry"] = compact_geometry
        coronas_icon = page.locator("#gamePaymentChoices img.method-icon-coronas")
        coronas_icon.wait_for(state="attached", timeout=10000)
        if candidate_snapshot:
            page.wait_for_function(
                """() => {
                    const icon = document.querySelector('#gamePaymentChoices img.method-icon-coronas');
                    return Boolean(icon && icon.complete && icon.naturalWidth > 0);
                }""",
                timeout=10000,
            )
        result["coronas_icon_status"] = coronas_icon.evaluate(
            """icon => ({
                src: icon.getAttribute('src'),
                complete: icon.complete,
                naturalWidth: icon.naturalWidth,
                naturalHeight: icon.naturalHeight
            })"""
        )
        result["coronas_icon_loaded"] = bool(result["coronas_icon_status"].get("naturalWidth"))
        capture_index += 1
        _capture_state(page, screenshot_dir, snapshot, viewport, *group_ff,
                       "Free Fire · selección de pago", capture_index, captures, diagnostics)

        methods = [
            ("Transferencia CUP", "Transferencia"),
            ("USDT", "USDT"),
            ("Saldo móvil", "Saldo móvil"),
        ]
        for method, short_label in methods:
            _click_and_wait_payment(page, method, short_label)
            page.locator("#player").fill("123456789")
            page.wait_for_function(
                "() => document.querySelector('#playerNameWrap')?.classList.contains('is-valid')",
                timeout=20000,
            )
            result["player_id_validations"] += 1
            capture_index += 1
            _capture_state(page, screenshot_dir, snapshot, viewport, *group_pay,
                           f"Checkout · cuenta validada · {method}", capture_index, captures, diagnostics)

            page.locator("#continueToPaymentBtn").click()
            page.locator("#checkoutStagePayment").wait_for(state="visible", timeout=15000)
            result["payment_methods_previewed"].append(method)

            if method == "Transferencia CUP":
                candidate_snapshot = "DESPUÉS" in snapshot or "candidato" in snapshot.casefold()
                logo_selector = "#transferCupSubmethods img.payment-brand-logo"
                page.locator("#transferCupSubmethods [data-transfer-cup-submethod]").first.wait_for(
                    state="visible", timeout=10000
                )
                if candidate_snapshot:
                    page.wait_for_function(
                        """() => {
                            const logos = Array.from(document.querySelectorAll(
                                '#transferCupSubmethods img.payment-brand-logo'
                            ));
                            return logos.length === 4 && logos.every(
                                logo => logo.complete && logo.naturalWidth > 0
                            );
                        }""",
                        timeout=10000,
                    )
                logo_status = page.locator(logo_selector).evaluate_all(
                    """logos => logos.map(logo => ({
                        src: logo.getAttribute('src'),
                        complete: logo.complete,
                        naturalWidth: logo.naturalWidth,
                        naturalHeight: logo.naturalHeight
                    }))"""
                )
                result["payment_brand_icon_status"] = logo_status
                result["payment_brand_icons_loaded"] = (
                    len(logo_status) == 4
                    and all(logo.get("naturalWidth", 0) > 0 for logo in logo_status)
                )
                if candidate_snapshot and not result["payment_brand_icons_loaded"]:
                    raise AssertionError(f"{snapshot}: faltan recursos gráficos CUP: {logo_status}")
                capture_index += 1
                _capture_state(page, screenshot_dir, snapshot, viewport, *group_pay,
                               "Checkout · selector de submétodos de Transferencia CUP",
                               capture_index, captures, diagnostics)
                expected_submethods = [
                    (
                        "transfermovil",
                        "Automático en pocos segundos"
                        if candidate_snapshot
                        else "Automático · confirmación con aviso PAGOxMOVIL",
                    ),
                    (
                        "enzona",
                        "Aprobación manual · menos de 10 minutos"
                        if candidate_snapshot
                        else "Revisión manual · menos de 10 minutos",
                    ),
                    (
                        "mitransfer",
                        "Aprobación manual · menos de 10 minutos"
                        if candidate_snapshot
                        else "Revisión manual · menos de 10 minutos",
                    ),
                    (
                        "banca_remota",
                        "Aprobación manual · menos de 10 minutos"
                        if candidate_snapshot
                        else "Revisión manual · menos de 10 minutos",
                    ),
                ]
                result["transfer_submethods_previewed"] = []
                result["transfer_submethod_statuses"] = {}
                for submethod_id, expected_status in expected_submethods:
                    choice = page.locator(
                        f'#transferCupSubmethods [data-transfer-cup-submethod="{submethod_id}"]'
                    )
                    choice.wait_for(state="visible", timeout=10000)
                    if choice.is_disabled():
                        raise RuntimeError(
                            f"El fixture sintético no habilitó {submethod_id}; "
                            "revisa las instrucciones de prueba locales."
                        )
                    choice_text = " ".join(choice.inner_text().split())
                    if expected_status not in choice_text:
                        raise AssertionError(
                            f"{snapshot}: {submethod_id} no muestra el estado esperado "
                            f"«{expected_status}». Texto real: «{choice_text}»"
                        )
                    if candidate_snapshot:
                        status_badge = choice.locator(".checkout-method-status")
                        if not status_badge.is_visible():
                            raise AssertionError(
                                f"{snapshot}: {submethod_id} no muestra su badge de estado."
                            )
                        if expected_status not in status_badge.inner_text():
                            raise AssertionError(
                                f"{snapshot}: el badge de {submethod_id} no coincide con {expected_status}."
                            )
                        if submethod_id == "transfermovil":
                            if "Recomendado" not in choice_text:
                                raise AssertionError("Transfermóvil no muestra la etiqueta Recomendado.")
                            if not choice.locator(".checkout-method-recommended").is_visible():
                                raise AssertionError("La etiqueta Recomendado no está visible en Transfermóvil.")
                    result["transfer_submethods_previewed"].append(submethod_id)
                    result["transfer_submethod_statuses"][submethod_id] = expected_status

                    # Capturar también cada estado activo. La selección solo cambia estado
                    # local de la interfaz y nunca envía el formulario ni crea un pedido.
                    choice.click()
                    page.wait_for_function(
                        """id => {
                            const button = document.querySelector(
                                '#transferCupSubmethods [data-transfer-cup-submethod="' + id + '"]'
                            );
                            return button && button.getAttribute('aria-pressed') === 'true';
                        }""",
                        arg=submethod_id,
                        timeout=10000,
                    )
                    page.locator("#checkoutPaymentDetails").wait_for(state="visible", timeout=10000)
                    capture_index += 1
                    _capture_state(
                        page, screenshot_dir, snapshot, viewport, *group_pay,
                        f"Checkout · submétodo seleccionado · {submethod_id}",
                        capture_index, captures, diagnostics,
                    )
                transfermovil = page.locator(
                    '#transferCupSubmethods [data-transfer-cup-submethod="transfermovil"]'
                )
                transfermovil.wait_for(state="visible", timeout=15000)
                if transfermovil.is_disabled():
                    raise RuntimeError(
                        "El fixture sintético no habilitó Transfermóvil: revisa que las instrucciones "
                        "de prueba contengan tarjeta receptora y móvil a confirmar."
                    )
                transfermovil.click()
                page.locator("#checkoutPaymentDetails").wait_for(state="visible", timeout=15000)
                payment_capture_label = "Checkout · instrucciones de Transfermóvil"
            else:
                page.locator("#checkoutPaymentDetails").wait_for(state="visible", timeout=15000)
                payment_capture_label = f"Checkout · instrucciones de {method}"

            capture_index += 1
            _capture_state(page, screenshot_dir, snapshot, viewport, *group_pay,
                           payment_capture_label, capture_index, captures, diagnostics)

            if method in {"Transferencia CUP", "Saldo móvil"}:
                page.locator("#senderPhone").fill("55886764")
            if method == "Transferencia CUP":
                page.locator("#reference").fill("AUDITCUP123")
            elif method == "USDT":
                page.locator("#reference").fill("a" * 64)

            page.locator("#paymentProof").set_input_files(str(proof_path))
            page.locator("#privacyConsent").check()
            page.wait_for_function(
                "() => { const button=document.querySelector('#placeOrderBtn'); return button && !button.disabled; }",
                timeout=15000,
            )
            capture_index += 1
            _capture_state(page, screenshot_dir, snapshot, viewport, *group_pay,
                           f"Checkout · formulario listo · {method}", capture_index, captures, diagnostics)

            if method == "Saldo móvil":
                page.locator("#placeOrderBtn").click()
                page.wait_for_function(
                    "() => document.querySelector('#ordersView') && !document.querySelector('#ordersView').classList.contains('hidden')",
                    timeout=25000,
                )
                page.locator("#myordersList .order-summary-item").wait_for(state="visible", timeout=15000)
                result["synthetic_order_created"] = backend.order_create_count == 1
                result["synthetic_order_status"] = backend.fake_order.get("status") if backend.fake_order else None
                result["synthetic_proof_uploaded"] = backend.proof_upload_count == 1
                capture_index += 1
                _capture_state(page, screenshot_dir, snapshot, viewport, *group_pay,
                               "Mis pedidos · pedido de prueba en revisión", capture_index, captures, diagnostics)
            else:
                page.locator("#checkoutView .section-head .text-link").click()
                page.locator("#gamesView").wait_for(state="visible", timeout=10000)

        # Recorrer las pantallas de cuenta mediante controles reales sin ejecutar acciones mutadoras.
        _navigate_store_view(page, "orders")
        capture_customer_view("Cuenta cliente · Mis pedidos y seguimiento")

        _navigate_store_view(page, "wallet")
        capture_customer_view("Cuenta cliente · Cartera Coronas · solo lectura")

        _navigate_store_view(page, "profile")
        capture_customer_view("Cuenta cliente · Perfil y accesos")

        notification_button = page.locator("#notificationsButton")
        if notification_button.is_visible():
            notification_button.click()
        else:
            page.evaluate("() => window.openNotificationCenter()")
        page.locator("#notificationsView").wait_for(state="visible", timeout=10000)
        capture_customer_view("Cuenta cliente · Notificaciones y avisos")

        _navigate_store_view(page, "profile")
        page.locator('#profileView [onclick="showView(\'help\')"]').click()
        page.locator("#helpView").wait_for(state="visible", timeout=10000)
        capture_customer_view("Cuenta cliente · Centro de ayuda")

        page.locator('#helpView [onclick="showView(\'guides\')"]').first.click()
        page.locator("#guidesView").wait_for(state="visible", timeout=10000)
        capture_customer_view("Cuenta cliente · Guías de los juegos")

        _navigate_store_view(page, "profile")
        page.locator('#profileView [onclick="showView(\'help\')"]').click()
        page.locator('#helpView [onclick="showView(\'faq\')"]').first.click()
        page.locator("#faqView").wait_for(state="visible", timeout=10000)
        capture_customer_view("Cuenta cliente · Preguntas frecuentes")

        _navigate_store_view(page, "profile")
        page.locator('#profileView [onclick="showView(\'help\')"]').click()
        page.locator('#helpView [onclick="showView(\'support\')"]').first.click()
        page.locator("#supportView").wait_for(state="visible", timeout=10000)
        if page.locator("#supportIssue").is_visible():
            page.locator("#supportIssue").select_option("payment")
            page.wait_for_timeout(150)
        capture_customer_view("Cuenta cliente · Soporte · formulario sin enviar")

        _navigate_store_view(page, "profile")
        page.locator('#profileView [onclick="showView(\'help\')"]').click()
        page.locator('#helpView [onclick="showView(\'legal\')"]').first.click()
        page.locator("#legalView").wait_for(state="visible", timeout=10000)
        capture_customer_view("Cuenta cliente · Información legal")

        page.locator('#legalView [onclick="showView(\'terms\')"]').first.click()
        page.locator("#termsView").wait_for(state="visible", timeout=10000)
        capture_customer_view("Cuenta cliente · Términos y condiciones")

        _navigate_store_view(page, "profile")
        page.locator('#profileView [onclick="showView(\'help\')"]').click()
        page.locator('#helpView [onclick="showView(\'legal\')"]').first.click()
        page.locator('#legalView [onclick="showView(\'privacy\')"]').first.click()
        page.locator("#privacyView").wait_for(state="visible", timeout=10000)
        capture_customer_view("Cuenta cliente · Privacidad")

        result["central_one_dispatch_attempts"] = len(backend.central_one_attempts)
        result["unexpected_write_attempts"] = list(backend.unexpected_write_attempts)
        result["blocked_external_mutations"] = list(backend.blocked_external_mutations)
        result["external_navigation_attempts"] = list(backend.external_navigation_attempts)
        result["intercepted_supabase_requests"] = backend.supabase_intercept_count
        result["synthetic_write_calls"] = list(backend.synthetic_writes)
        result["synthetic_order_count"] = backend.order_create_count

        if backend.central_one_attempts:
            raise RuntimeError(f"Se intentó contactar el despacho Central One: {backend.central_one_attempts}")
        if backend.unexpected_write_attempts:
            raise RuntimeError(f"Se detectaron escrituras Supabase no autorizadas: {backend.unexpected_write_attempts}")
        if backend.blocked_external_mutations:
            raise RuntimeError(f"Se detectaron peticiones externas mutadoras: {backend.blocked_external_mutations}")
        if backend.external_navigation_attempts:
            raise RuntimeError(f"Se detectó navegación externa inesperada: {backend.external_navigation_attempts}")
        if not result["synthetic_order_created"] or result["synthetic_order_status"] != "payment_review":
            raise RuntimeError("El checkout no confirmó la creación del pedido de prueba aislado en estado payment_review.")
        if not result["synthetic_proof_uploaded"]:
            raise RuntimeError("El comprobante ficticio no pasó por la ruta simulada de Storage.")
        if len(result["payment_methods_previewed"]) != 3:
            raise RuntimeError("No se pudieron inspeccionar los tres métodos de pago directos.")
        if diagnostics:
            severe = [item for item in diagnostics if item.get("type") == "page_error"]
            if severe:
                raise RuntimeError(f"El recorrido produjo errores JavaScript: {severe[:5]}")
        result["maintenance_mode_bypassed_locally"] = True
        return captures, result
    finally:
        try:
            context.close()
        finally:
            server.shutdown()
            server.server_close()
            thread.join(timeout=5)



def _run_admin_viewport(
    browser: Browser,
    root: Path,
    snapshot: str,
    viewport: dict[str, Any],
    screenshot_dir: Path,
) -> tuple[list[dict[str, Any]], dict[str, Any]]:
    """Inspect every admin tab with a synthetic admin identity and mocked read endpoints."""
    server, thread, base_url = start_local_site(root)
    backend = SyntheticBackend(profile=ADMIN_PROFILE)
    captures: list[dict[str, Any]] = []
    diagnostics: list[dict[str, Any]] = []
    result: dict[str, Any] = {
        "snapshot": snapshot,
        "viewport": viewport["name"],
        "synthetic_admin_login_completed": False,
        "admin_sections_visited": [],
        "wallet_admin_sections_visited": [],
        "central_one_read_calls_mocked": [],
        "central_one_control_reads_mocked": [],
        "ete_cubacel_admin_read_calls_mocked": [],
        "central_one_dispatch_attempts": 0,
        "unexpected_write_attempts": [],
        "blocked_external_mutations": [],
        "external_navigation_attempts": [],
        "synthetic_order_count": 0,
    }
    context = browser.new_context(
        viewport={"width": viewport["width"], "height": viewport["height"]},
        device_scale_factor=1,
        is_mobile=bool(viewport.get("is_mobile", False)),
        has_touch=bool(viewport.get("is_mobile", False)),
        color_scheme="light",
        locale="es-CU",
        service_workers="block",
        reduced_motion="reduce",
    )
    page = context.new_page()
    page.add_init_script("""
        document.addEventListener("DOMContentLoaded", () => {
            document.getElementById("castleMaintenanceScreen")?.remove();
        }, { once: true });
    """)
    page.route("**/*", backend.route)
    if hasattr(page, "route_web_socket"):
        page.route_web_socket("**/realtime/v1/websocket*", lambda socket: socket.close())

    def on_console(message):
        if message.type == "error" and "ERR_BLOCKED_BY_CLIENT" not in message.text:
            diagnostics.append({"type": "console_error", "message": str(message.text)[:240]})

    def on_page_error(error):
        diagnostics.append({"type": "page_error", "message": str(error).splitlines()[0][:240]})

    page.on("console", on_console)
    page.on("pageerror", on_page_error)
    group_admin = ("08-admin-solo-lectura", "Administración · recorrido de solo lectura")
    capture_index = 0

    def capture_admin_view(label: str) -> None:
        nonlocal capture_index
        capture_index += 1
        _capture_state(
            page,
            screenshot_dir,
            snapshot,
            viewport,
            *group_admin,
            label,
            capture_index,
            captures,
            diagnostics,
        )

    try:
        response = page.goto(base_url + "/", wait_until="domcontentloaded", timeout=45000)
        if not response or response.status >= 400:
            raise RuntimeError(f"No cargó el snapshot administrativo {snapshot}.")
        page.wait_for_load_state("networkidle", timeout=12000)
        _wait_visible(page, "#auth")
        page.locator("#email").fill(ADMIN_PROFILE["email"])
        page.locator("#password").fill("clave-ficticia-de-auditoria")
        page.locator("#authSubmit").click()
        page.wait_for_function(
            "() => document.querySelector('#store') && !document.querySelector('#store').classList.contains('hidden')",
            timeout=20000,
        )
        result["synthetic_admin_login_completed"] = True
        admin_nav = page.locator("#adminNav")
        if admin_nav.is_visible():
            admin_nav.click()
        else:
            page.evaluate("() => window.showView('admin')")
        page.locator("#admin .admin-tabs").wait_for(state="visible", timeout=20000)
        _wait_for_admin_section(page, "overview", timeout=10000)
        capture_admin_view("Admin · Resumen del negocio")

        for section in ["orders", "wallet", "products", "payments", "pricing", "central", "support"]:
            page.locator(f'#admin [data-admin-tab="{section}"]').click()
            _wait_for_admin_section(page, section, timeout=12000)
            page.wait_for_timeout(250)
            result["admin_sections_visited"].append(section)
            capture_admin_view(f"Admin · Apartado {section}")

            if section == "wallet":
                for subsection in ["deposits", "referrals", "purchases", "settings"]:
                    page.locator(f'#admin [data-wallet-admin-tab="{subsection}"]').click()
                    page.locator(f'#admin [data-wallet-admin-section="{subsection}"]').wait_for(
                        state="visible", timeout=10000
                    )
                    page.wait_for_timeout(200)
                    result["wallet_admin_sections_visited"].append(subsection)
                    capture_admin_view(f"Admin · Wallet · {subsection}")

            if section == "central":
                # These three customer-facing admin controls are read-only. Their POST
                # transport is intercepted and answered locally; the real provider is never contacted.
                for selector, label, action in [
                    ("#centralOneTestBtn", "Admin · Central One · ping simulado", "ping"),
                    ("#centralOneCatalogBtn", "Admin · Central One · catálogo simulado", "catalog"),
                    ("#centralOneBalanceBtn", "Admin · Central One · balance simulado", "balance"),
                ]:
                    page.locator(selector).click()
                    page.wait_for_timeout(500)
                    capture_admin_view(label)
                    if action not in backend.central_one_read_calls:
                        raise RuntimeError(f"No se interceptó localmente la lectura simulada: {action}")

        result["central_one_read_calls_mocked"] = list(backend.central_one_read_calls)
        result["central_one_control_reads_mocked"] = list(backend.central_one_control_reads)
        result["ete_cubacel_admin_read_calls_mocked"] = list(backend.ete_cubacel_admin_read_calls)
        result["central_one_dispatch_attempts"] = len(backend.central_one_attempts)
        result["unexpected_write_attempts"] = list(backend.unexpected_write_attempts)
        result["blocked_external_mutations"] = list(backend.blocked_external_mutations)
        result["external_navigation_attempts"] = list(backend.external_navigation_attempts)
        result["synthetic_order_count"] = backend.order_create_count

        if backend.central_one_attempts:
            raise RuntimeError(f"Se detectó intento de despacho a Central One: {backend.central_one_attempts}")
        if backend.unexpected_write_attempts:
            raise RuntimeError(f"El panel administrativo intentó una escritura no simulada: {backend.unexpected_write_attempts}")
        if backend.blocked_external_mutations or backend.external_navigation_attempts:
            raise RuntimeError("El panel administrativo intentó una navegación o mutación externa.")
        if backend.order_create_count:
            raise RuntimeError("La sesión administrativa no puede crear pedidos.")
        if backend.central_one_read_calls != ["ping", "catalog", "balance"]:
            raise RuntimeError(
                f"No se completaron exactamente las tres lecturas simuladas: {backend.central_one_read_calls}"
            )
        if backend.central_one_control_reads != ["dispatch_control_get"]:
            raise RuntimeError(
                "No se completó exactamente la consulta simulada del control de despacho: "
                f"{backend.central_one_control_reads}"
            )
        if backend.ete_cubacel_admin_read_calls != ["list_devices", "list_payment_events"]:
            raise RuntimeError(
                "No se completaron exactamente las dos consultas de solo lectura del lector: "
                f"{backend.ete_cubacel_admin_read_calls}"
            )
        if diagnostics and any(item.get("type") == "page_error" for item in diagnostics):
            raise RuntimeError(f"El panel administrativo produjo errores JavaScript: {diagnostics[:5]}")
        result["maintenance_mode_bypassed_locally"] = True
        return captures, result
    finally:
        try:
            context.close()
        finally:
            server.shutdown()
            server.server_close()
            thread.join(timeout=5)



def run_interactive_checkout_audit(
    baseline_dir: Path,
    candidate_dir: Path,
    screenshot_dir: Path,
) -> tuple[list[dict[str, Any]], list[dict[str, Any]], dict[str, Any]]:
    """Compare main (before) and candidate (after) checkout using mock-only data."""
    baseline_dir = Path(baseline_dir)
    candidate_dir = Path(candidate_dir)
    if not (baseline_dir / "index.html").is_file():
        raise FileNotFoundError(f"Falta el snapshot main para la comparación: {baseline_dir}")
    if not (candidate_dir / "index.html").is_file():
        raise FileNotFoundError(f"Falta el snapshot candidato: {candidate_dir}")

    viewports = [
        {"name": "desktop", "width": 1365, "height": 900, "is_mobile": False},
        {"name": "mobile", "width": 390, "height": 844, "is_mobile": True},
    ]
    snapshots = [("ANTES · main", baseline_dir), ("DESPUÉS · candidato", candidate_dir)]
    all_captures: list[dict[str, Any]] = []
    page_results: list[dict[str, Any]] = []
    viewport_results: list[dict[str, Any]] = []
    admin_viewport_results: list[dict[str, Any]] = []

    screenshot_dir = Path(screenshot_dir)
    screenshot_dir.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="tec-visual-audit-fixture-") as temp:
        proof_path = Path(temp) / "comprobante-ficticio-no-pagar.png"
        _make_synthetic_proof(proof_path)
        with sync_playwright() as playwright:
            browser = playwright.chromium.launch(headless=True)
            try:
                for snapshot, root in snapshots:
                    for viewport in viewports:
                        captures, result = _run_one_viewport(
                            browser,
                            root,
                            snapshot,
                            viewport,
                            screenshot_dir,
                            proof_path,
                        )
                        all_captures.extend(captures)
                        viewport_results.append(result)
                        for capture in captures:
                            page_results.append({
                                "group_id": capture["group_id"],
                                "page_name": capture["page_name"],
                                "path": capture["requested_path"],
                                "viewport": capture["viewport_name"],
                                "http_status": capture["http_status"],
                                "navigation_error": None,
                                "screenshot_count": 1,
                                "truncated": False,
                                "diagnostics": capture.get("diagnostics", []),
                            })

                        admin_captures, admin_result = _run_admin_viewport(
                            browser,
                            root,
                            snapshot,
                            viewport,
                            screenshot_dir,
                        )
                        all_captures.extend(admin_captures)
                        admin_viewport_results.append(admin_result)
                        for capture in admin_captures:
                            page_results.append({
                                "group_id": capture["group_id"],
                                "page_name": capture["page_name"],
                                "path": capture["requested_path"],
                                "viewport": capture["viewport_name"],
                                "http_status": capture["http_status"],
                                "navigation_error": None,
                                "screenshot_count": 1,
                                "truncated": False,
                                "diagnostics": capture.get("diagnostics", []),
                            })
            finally:
                browser.close()

    total_synthetic_orders = sum(int(item.get("synthetic_order_count", 0)) for item in viewport_results)
    total_central_attempts = sum(int(item.get("central_one_dispatch_attempts", 0)) for item in viewport_results)
    total_unexpected_writes = sum(len(item.get("unexpected_write_attempts", [])) for item in viewport_results)
    summary = {
        "executed": True,
        "baseline_source": "main",
        "candidate_source": "feature branch / pull request",
        "comparison": "same mocked customer account, fixtures, actions and viewports",
        "authenticated_real_user": False,
        "synthetic_authentication_completed": all(item.get("synthetic_login_completed") for item in viewport_results),
        "real_supabase_contacted": False,
        "all_supabase_requests_intercepted": True,
        "synthetic_order_count": total_synthetic_orders,
        "synthetic_order_status": "payment_review",
        "admin_pages_accessed": True,
        "synthetic_admin_authentication_completed": all(item.get("synthetic_admin_login_completed") for item in admin_viewport_results),
        "admin_sections_visited": ["overview", "orders", "wallet", "products", "payments", "pricing", "central", "support"],
        "wallet_admin_sections_visited": ["deposits", "referrals", "purchases", "settings"],
        "central_one_read_calls_mocked": [call for item in admin_viewport_results for call in item.get("central_one_read_calls_mocked", [])],
        "admin_central_one_dispatch_attempts": sum(int(item.get("central_one_dispatch_attempts", 0)) for item in admin_viewport_results),
        "admin_unexpected_write_attempts": sum(len(item.get("unexpected_write_attempts", [])) for item in admin_viewport_results),
        "admin_per_snapshot": admin_viewport_results,
        "synthetic_proof_uploads": sum(1 for item in viewport_results if item.get("synthetic_proof_uploaded")),
        "payment_methods_previewed": ["Transferencia CUP", "USDT", "Saldo móvil"],
        "player_id_validation_requests_mocked": sum(int(item.get("player_id_validations", 0)) for item in viewport_results),
        "central_one_dispatch_attempts": total_central_attempts,
        "unexpected_supabase_write_attempts": total_unexpected_writes,
        "viewports": [f"{item['width']}x{item['height']}" for item in viewports],
        "per_snapshot": viewport_results,
        "note": "Todas las respuestas de Auth, PostgREST, RPC, validación de jugador y Storage son ficticias e interceptadas localmente. Los pedidos demo existen solo en memoria y desaparecen al cerrar el navegador.",
    }
    if total_central_attempts != 0 or total_unexpected_writes != 0:
        raise RuntimeError("La auditoría interactiva no superó el control de seguridad.")
    return all_captures, page_results, summary
