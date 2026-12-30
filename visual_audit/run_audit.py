"""Capture public Tienda El Castillo pages and generate one consolidated visual PDF report."""
from __future__ import annotations

import argparse
import json
import re
import shutil
import tempfile
from datetime import datetime, timezone
from pathlib import Path
from urllib.parse import unquote, urljoin, urlparse, urlunparse

from playwright.sync_api import TimeoutError as PlaywrightTimeoutError
from playwright.sync_api import sync_playwright

from visual_audit.build_reports import build_reports, check_artifact_size, write_summary

ROOT = Path(__file__).resolve().parents[1]
CONFIG_PATH = Path(__file__).with_name("targets.json")
DEFAULT_OUTPUT = ROOT / "visual-audit-output"
ALLOWED_HOST = "tiendaelcastillo.github.io"


def load_config(path: Path = CONFIG_PATH) -> dict:
    config = json.loads(path.read_text(encoding="utf-8"))
    if len(config.get("groups", [])) != 6:
        raise ValueError("visual audit config must define exactly six document groups")
    return config


def validate_target(base_url: str, path: str) -> str:
    base = urlparse(base_url)
    official_origin = (
        base.scheme == "https"
        and base.hostname == ALLOWED_HOST
        and not base.username
        and not base.password
    )
    local_origin = (
        base.scheme == "http"
        and base.hostname in {"127.0.0.1", "localhost"}
        and base.port is not None
        and not base.username
        and not base.password
    )
    if not official_origin and not local_origin:
        raise ValueError("base URL must be the official HTTPS host or an ephemeral loopback server")
    if base.path not in {"", "/"} or base.query or base.fragment:
        raise ValueError("base URL must point to the approved origin root")
    if not isinstance(path, str) or not path.startswith("/") or path.startswith("//"):
        raise ValueError("target must be an absolute path on the approved origin")
    if "?" in path or "#" in path or "\\\\" in path or "\\x00" in path:
        raise ValueError("target paths cannot contain query, fragment or backslash")
    decoded_path = unquote(path)
    if any(segment == ".." for segment in decoded_path.split("/")):
        raise ValueError("target path traversal is not allowed")
    resolved = urljoin(base_url.rstrip("/") + "/", path.lstrip("/"))
    parsed = urlparse(resolved)
    if official_origin:
        valid_resolved = parsed.scheme == "https" and parsed.hostname == ALLOWED_HOST
    else:
        valid_resolved = (
            parsed.scheme == "http"
            and parsed.hostname == base.hostname
            and parsed.port == base.port
        )
    if not valid_resolved:
        raise ValueError("resolved target is outside the approved origin")
    return resolved


def _origin(url: str) -> str:
    parsed = urlparse(str(url))
    if not parsed.scheme or not parsed.hostname:
        return ""
    host = parsed.hostname
    port = f":{parsed.port}" if parsed.port else ""
    return f"{parsed.scheme}://{host}{port}"


def is_allowed_navigation(url: str, allowed_local_origin: str | None = None) -> bool:
    """Allow only the public HTTPS origin, or the exact local origin selected for this capture."""
    parsed = urlparse(str(url))
    if allowed_local_origin:
        return (
            parsed.scheme == "http"
            and parsed.hostname in {"127.0.0.1", "localhost"}
            and not parsed.username
            and not parsed.password
            and _origin(url) == allowed_local_origin
        )
    return (
        parsed.scheme == "https"
        and parsed.hostname == ALLOWED_HOST
        and not parsed.username
        and not parsed.password
    )


def is_read_only_request(method: str) -> bool:
    """Only permit HTTP methods that cannot mutate server-side state."""
    return str(method).upper() in {"GET", "HEAD", "OPTIONS"}


def is_tracking_request(url: str) -> bool:
    """Identify analytics event APIs without blocking their static loader scripts."""
    parsed = urlparse(str(url))
    host = (parsed.hostname or "").lower()
    request_path = parsed.path or "/"
    if host == "google-analytics.com" or host.endswith(".google-analytics.com"):
        return True
    if host in {"google.com", "www.google.com"} and request_path.startswith("/g/collect"):
        return True
    if host.endswith(".i.posthog.com") and "-assets." not in host:
        return True
    return False


def should_record_request_failure(
    method: str,
    url: str,
    intentionally_blocked: set[tuple[str, str]],
) -> bool:
    """Ignore browser failures caused by requests this audit deliberately blocked."""
    return (str(method).upper(), str(url)) not in intentionally_blocked


def sanitize_url(url: str) -> str:
    """Remove query, fragment, credentials and any non-store host details."""
    try:
        parsed = urlparse(str(url))
    except Exception:
        return "[invalid-url]"
    host = parsed.hostname or ""
    if parsed.scheme not in {"http", "https"} or not host:
        return "[non-http-url]"
    port = f":{parsed.port}" if parsed.port else ""
    netloc = host + port
    clean = urlunparse((parsed.scheme, netloc, parsed.path or "/", "", "", ""))
    return clean[:500]


def sanitize_message(message: str, limit: int = 240) -> str:
    value = str(message).splitlines()[0] if message else ""
    value = re.sub(r"https?://[^\s)]+", lambda m: sanitize_url(m.group(0)), value)
    value = re.sub(r"(?i)(bearer\s+)[A-Za-z0-9._~+/=-]+", r"\1[redacted]", value)
    value = re.sub(r"(?i)(token|apikey|api_key|authorization|password|secret)(\s*[:=]\s*)[^\s,;]+", r"\1\2[redacted]", value)
    value = re.sub(r"[\r\n\t]+", " ", value)
    return value[:limit]


def iter_scroll_positions(
    content_height: int,
    viewport_height: int,
    max_captures: int,
    overlap_ratio: float = 0.22,
) -> tuple[list[int], bool]:
    """Return bounded vertical screenshot positions with configurable overlap."""
    if viewport_height <= 0 or max_captures <= 0:
        raise ValueError("viewport height and max captures must be positive")
    max_scroll = max(0, int(content_height) - int(viewport_height))
    step = max(1, int(viewport_height * (1 - overlap_ratio)))
    positions: list[int] = []
    current = 0
    while True:
        position = min(current, max_scroll)
        if not positions or positions[-1] != position:
            positions.append(position)
        if position >= max_scroll:
            return positions, False
        if len(positions) >= max_captures:
            return positions, True
        current += step


def _slug(value: str) -> str:
    value = re.sub(r"[^a-zA-Z0-9]+", "-", value.strip().lower()).strip("-")
    return value[:64] or "pagina"


def _attach_diagnostics(page, intentionally_blocked: set[tuple[str, str]]) -> list[dict]:
    diagnostics: list[dict] = []

    def add(kind: str, message: str, url: str | None = None, status: int | None = None):
        if len(diagnostics) >= 100:
            return
        item = {"type": kind, "message": sanitize_message(message)}
        if url:
            item["url"] = sanitize_url(url)
        if status is not None:
            item["status"] = int(status)
        diagnostics.append(item)

    def on_console(message):
        if message.type == "error" and "ERR_BLOCKED_BY_CLIENT" not in message.text:
            add("console_error", message.text)

    def on_request_failed(request):
        if should_record_request_failure(request.method, request.url, intentionally_blocked):
            add(
                "request_failed",
                getattr(request, "failure", None) or "request failed",
                request.url,
            )

    page.on("console", on_console)
    page.on("pageerror", lambda error: add("page_error", str(error)))
    page.on("requestfailed", on_request_failed)
    page.on(
        "response",
        lambda response: add("http_error", f"HTTP {response.status}", response.url, response.status)
        if response.status >= 400 else None,
    )
    return diagnostics


def capture_page(
    page,
    target: dict,
    viewport: dict,
    output_dir: Path,
    config: dict,
    *,
    base_url: str | None = None,
    snapshot: str = "PRODUCCIÓN",
) -> dict:
    """Capture one public or isolated local snapshot URL in scroll-sized segments."""
    target_base_url = base_url or config["base_url"]
    requested_url = validate_target(target_base_url, target["path"])
    local_origin = _origin(target_base_url) if urlparse(target_base_url).scheme == "http" else None
    display_url = urljoin(config["base_url"].rstrip("/") + "/", target["path"].lstrip("/"))
    intentionally_blocked: set[tuple[str, str]] = set()
    diagnostics = _attach_diagnostics(page, intentionally_blocked)
    status = None
    navigation_error = None
    title = target["name"]
    final_url = display_url

    def navigation_guard(route):
        request = route.request
        if is_tracking_request(request.url):
            intentionally_blocked.add((request.method.upper(), request.url))
            diagnostics.append({
                "type": "blocked_analytics_request",
                "message": "Blocked analytics endpoint to avoid recording synthetic visits",
                "url": sanitize_url(request.url),
            })
            route.abort("blockedbyclient")
            return
        if not is_read_only_request(request.method):
            intentionally_blocked.add((request.method.upper(), request.url))
            diagnostics.append({
                "type": "blocked_mutating_request",
                "message": f"Blocked {request.method.upper()} request in read-only audit mode",
                "url": sanitize_url(request.url),
            })
            route.abort("blockedbyclient")
            return
        if request.is_navigation_request() and not is_allowed_navigation(
            request.url, allowed_local_origin=local_origin
        ):
            intentionally_blocked.add((request.method.upper(), request.url))
            diagnostics.append({
                "type": "blocked_external_navigation",
                "message": "Blocked navigation outside the official store host",
                "url": sanitize_url(request.url),
            })
            route.abort("blockedbyclient")
            return
        route.continue_()

    page.route("**/*", navigation_guard)
    try:
        response = page.goto(
            requested_url,
            wait_until="domcontentloaded",
            timeout=config.get("page_load_timeout_ms", 45000),
        )
        status = response.status if response else None
        try:
            page.wait_for_load_state("networkidle", timeout=config.get("settle_timeout_ms", 8000))
        except PlaywrightTimeoutError:
            pass
        try:
            page.evaluate("() => document.fonts && document.fonts.ready")
        except Exception:
            pass
        page.wait_for_timeout(450)
        if not is_allowed_navigation(page.url, allowed_local_origin=local_origin):
            raise ValueError("navigation did not finish on the approved origin")
        final_url = sanitize_url(display_url)
        title = page.title() or target["name"]
    except Exception as exc:
        navigation_error = sanitize_message(exc)
        diagnostics.append({"type": "navigation_error", "message": navigation_error})

    viewport_height = int(viewport["height"])
    output_dir.mkdir(parents=True, exist_ok=True)
    screenshots = []
    prefix = "-".join((_slug(snapshot), _slug(target["path"]), viewport["name"]))
    max_captures = int(config["max_screenshots_per_target_viewport"])
    step = max(1, int(viewport_height * (1 - float(config.get("scroll_overlap_ratio", 0.22)))))
    current_y = 0
    previous_y = -1
    truncated = False
    safe_page = is_allowed_navigation(page.url, allowed_local_origin=local_origin)
    index = 0
    while safe_page and index < max_captures:
        try:
            content_height = int(page.evaluate("() => Math.max(document.body.scrollHeight, document.documentElement.scrollHeight)"))
            max_scroll = max(0, content_height - viewport_height)
            scroll_y = min(current_y, max_scroll)
            page.evaluate("(y) => window.scrollTo(0, y)", scroll_y)
            page.wait_for_timeout(250)
            actual_y = int(page.evaluate("() => window.scrollY"))
            if actual_y <= previous_y and index > 0:
                break
            image_path = output_dir / f"{prefix}-{index + 1:02d}.jpg"
            page.screenshot(
                path=str(image_path),
                type="jpeg",
                quality=int(config.get("screenshot_quality", 72)),
                full_page=False,
                animations="disabled",
                caret="hide",
            )
            screenshots.append({
                "group_id": target["group_id"],
                "group_title": target["group_title"],
                "page_name": f"{snapshot} · {target['name']}",
                "snapshot": snapshot,
                "synthetic": False,
                "requested_path": target["path"],
                "url": final_url,
                "page_title": sanitize_message(title, 160),
                "viewport_name": viewport["name"],
                "viewport_width": int(viewport["width"]),
                "viewport_height": int(viewport["height"]),
                "scroll_y": actual_y,
                "screenshot_index": index + 1,
                "screenshot_path": str(image_path),
                "http_status": status,
                "error": navigation_error,
                "diagnostics": diagnostics if index == 0 else [],
                "truncated": False,
            })
            index += 1
            previous_y = actual_y
            content_height = int(page.evaluate("() => Math.max(document.body.scrollHeight, document.documentElement.scrollHeight)"))
            max_scroll = max(0, content_height - viewport_height)
            if actual_y >= max_scroll:
                break
            current_y = actual_y + step
            if index >= max_captures:
                truncated = current_y < max_scroll
        except Exception as exc:
            diagnostics.append({"type": "screenshot_error", "message": sanitize_message(exc)})
            break

    for capture in screenshots:
        capture["truncated"] = truncated

    return {
        "captures": screenshots,
        "snapshot": snapshot,
        "requested_url": sanitize_url(display_url),
        "final_url": sanitize_url(final_url),
        "http_status": status,
        "navigation_error": navigation_error,
        "diagnostics": diagnostics,
        "truncated": truncated,
        "screenshot_count": len(screenshots),
    }


def run_audit(
    config_path: Path = CONFIG_PATH,
    output_dir: Path = DEFAULT_OUTPUT,
    baseline_dir: Path | None = None,
    include_admin: bool = True,
) -> list[Path]:
    config = load_config(config_path)
    if output_dir.exists():
        shutil.rmtree(output_dir)
    output_dir.mkdir(parents=True, exist_ok=True)
    generated_at = datetime.now(timezone.utc).replace(microsecond=0).isoformat()
    all_captures: list[dict] = []
    results: list[dict] = []
    interaction_summary: dict | None = None

    public_snapshots: list[tuple[str, Path | None]] = (
        [
            ("ANTES · main", Path(baseline_dir)),
            ("DESPUÉS · candidato", ROOT),
        ]
        if baseline_dir is not None
        else [("PRODUCCIÓN", None)]
    )
    public_comparison = {
        "before_after_enabled": baseline_dir is not None,
        "snapshots": [label for label, _root in public_snapshots],
        "routes_per_snapshot": sum(len(group["pages"]) for group in config["groups"]),
        "viewports": [f"{item['width']}x{item['height']}" for item in config["viewports"]],
        "public_page_view_count": 0,
    }

    with tempfile.TemporaryDirectory(prefix="tienda-visual-audit-") as temporary:
        temp_dir = Path(temporary)
        with sync_playwright() as playwright:
            browser = playwright.chromium.launch(headless=True)
            try:
                from visual_audit.interactive_checkout import start_local_site

                for snapshot, snapshot_root in public_snapshots:
                    local_server = None
                    local_thread = None
                    if snapshot_root is not None:
                        local_server, local_thread, capture_base_url = start_local_site(snapshot_root)
                    else:
                        capture_base_url = config["base_url"]
                    try:
                        for viewport in config["viewports"]:
                            context = browser.new_context(
                                viewport={"width": viewport["width"], "height": viewport["height"]},
                                device_scale_factor=viewport.get("device_scale_factor", 1),
                                is_mobile=viewport.get("is_mobile", False),
                                has_touch=viewport.get("is_mobile", False),
                                color_scheme="light",
                                locale="es-ES",
                                service_workers="block",
                                reduced_motion="reduce",
                            )
                            try:
                                for group in config["groups"]:
                                    for target in group["pages"]:
                                        scoped_target = {
                                            **target,
                                            "name": target["name"],
                                            "group_id": group["id"],
                                            "group_title": group["title"],
                                        }
                                        page = context.new_page()
                                        try:
                                            result = capture_page(
                                                page,
                                                scoped_target,
                                                viewport,
                                                temp_dir,
                                                config,
                                                base_url=capture_base_url,
                                                snapshot=snapshot,
                                            )
                                        finally:
                                            page.close()
                                        all_captures.extend(result["captures"])
                                        results.append({
                                            "group_id": group["id"],
                                            "page_name": f"{snapshot} · {target['name']}",
                                            "snapshot": snapshot,
                                            "path": target["path"],
                                            "viewport": viewport["name"],
                                            "http_status": result["http_status"],
                                            "navigation_error": result["navigation_error"],
                                            "screenshot_count": result["screenshot_count"],
                                            "truncated": result["truncated"],
                                            "diagnostics": result["diagnostics"],
                                        })
                                        public_comparison["public_page_view_count"] += 1
                            finally:
                                context.close()
                    finally:
                        if local_server is not None:
                            local_server.shutdown()
                            local_server.server_close()
                        if local_thread is not None:
                            local_thread.join(timeout=5)
            finally:
                browser.close()

        if baseline_dir is not None:
            from visual_audit.interactive_checkout import run_interactive_checkout_audit

            interactive_captures, interactive_results, interaction_summary = run_interactive_checkout_audit(
                baseline_dir=Path(baseline_dir),
                candidate_dir=ROOT,
                screenshot_dir=temp_dir,
                include_admin=include_admin,
            )
            all_captures.extend(interactive_captures)
            results.extend(interactive_results)

        report_groups = []
        for group in config["groups"]:
            report_group = dict(group)
            if baseline_dir is not None:
                before_pages = [
                    {**page, "name": f"ANTES · main · {page['name']}"}
                    for page in group["pages"]
                ]
                after_pages = [
                    {**page, "name": f"DESPUÉS · candidato · {page['name']}"}
                    for page in group["pages"]
                ]
                report_group["pages"] = before_pages + after_pages
            report_groups.append(report_group)
        if interaction_summary:
            report_groups.append({
                "id": "07-cuenta-cliente",
                "title": "Cuenta del cliente · navegación interactiva",
                "pages": [],
            })
            if include_admin:
                report_groups.append({
                    "id": "08-admin-solo-lectura",
                    "title": "Administración · navegación de solo lectura",
                    "pages": [],
                })
        reports = build_reports(all_captures, report_groups, output_dir, generated_at, results)
        write_summary(
            all_captures,
            output_dir / "resumen-visual.json",
            generated_at,
            results,
            interaction_summary=interaction_summary,
            public_comparison=public_comparison,
        )

    if len(reports) != 1:
        raise RuntimeError(f"expected one consolidated PDF report, generated {len(reports)}")
    check_artifact_size(output_dir, int(config.get("max_artifact_bytes", 40 * 1024 * 1024)))
    return reports


def main() -> None:
    parser = argparse.ArgumentParser(description="Capture public store pages into one consolidated visual PDF report")
    parser.add_argument("--config", type=Path, default=CONFIG_PATH)
    parser.add_argument("--output", type=Path, default=DEFAULT_OUTPUT)
    parser.add_argument("--baseline", type=Path, default=None, help="Snapshot local del branch main para comparar el checkout antes/después")
    parser.add_argument("--skip-admin", action="store_true", help="Omitir el recorrido administrativo en una auditoría focalizada de cliente")
    args = parser.parse_args()
    reports = run_audit(args.config, args.output, args.baseline, include_admin=not args.skip_admin)
    print(f"Generated {len(reports)} consolidated PDF report in {args.output}")
    for report in reports:
        print(f"- {report.name} ({report.stat().st_size} bytes)")


if __name__ == "__main__":
    main()
