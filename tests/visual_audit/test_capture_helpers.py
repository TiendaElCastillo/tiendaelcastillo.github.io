import pytest

from visual_audit.run_audit import (
    is_read_only_request,
    is_tracking_request,
    iter_scroll_positions,
    sanitize_url,
    validate_target,
)

BASE = "https://tiendaelcastillo.github.io"


def test_rejects_external_host():
    with pytest.raises(ValueError):
        validate_target(BASE, "https://example.com/evil")


def test_sanitizes_query_and_fragment():
    assert sanitize_url("https://tiendaelcastillo.github.io/pagina?a=secret#section") == (
        "https://tiendaelcastillo.github.io/pagina"
    )


def test_rejects_non_https_base():
    with pytest.raises(ValueError):
        validate_target("http://tiendaelcastillo.github.io", "/")


def test_rejects_paths_with_query_or_traversal():
    with pytest.raises(ValueError):
        validate_target(BASE, "/pagina?token=secret")
    with pytest.raises(ValueError):
        validate_target(BASE, "/../private")


def test_scroll_capture_is_bounded_and_overlaps_viewports():
    positions, truncated = iter_scroll_positions(
        content_height=50_000, viewport_height=844, max_captures=16
    )
    assert len(positions) == 16
    assert positions[0] == 0
    assert all(a < b for a, b in zip(positions, positions[1:]))
    assert truncated is True


def test_short_page_is_captured_once_without_truncation():
    positions, truncated = iter_scroll_positions(
        content_height=700, viewport_height=844, max_captures=16
    )
    assert positions == [0]
    assert truncated is False


def test_main_frame_navigation_is_limited_to_official_host():
    from visual_audit.run_audit import is_allowed_navigation

    assert is_allowed_navigation("https://tiendaelcastillo.github.io/recargar-free-fire-cuba.html")
    assert not is_allowed_navigation("https://example.com/redirect")
    assert not is_allowed_navigation("javascript:alert(1)")


def test_diagnostic_message_redacts_query_and_secrets():
    from visual_audit.run_audit import sanitize_message

    message = "Request failed https://tiendaelcastillo.github.io/api?token=secret Bearer abc123"
    cleaned = sanitize_message(message)
    assert "token=secret" not in cleaned
    assert "abc123" not in cleaned


def test_mutating_http_methods_are_blocked():
    assert is_read_only_request("GET")
    assert is_read_only_request("HEAD")
    assert is_read_only_request("OPTIONS")
    assert not is_read_only_request("POST")
    assert not is_read_only_request("PUT")
    assert not is_read_only_request("PATCH")
    assert not is_read_only_request("DELETE")


def test_analytics_event_endpoints_are_blocked_but_static_sdk_can_load():
    assert is_tracking_request("https://us.i.posthog.com/capture/")
    assert is_tracking_request("https://www.google-analytics.com/g/collect")
    assert is_tracking_request("https://region1.google-analytics.com/g/collect")
    assert not is_tracking_request("https://us-assets.i.posthog.com/static/array.js")
    assert not is_tracking_request("https://www.googletagmanager.com/gtag/js?id=G-EXAMPLE")



def test_allows_ephemeral_loopback_origin_for_local_snapshot_capture():
    assert validate_target("http://127.0.0.1:38123", "/recargar-free-fire-cuba.html") == (
        "http://127.0.0.1:38123/recargar-free-fire-cuba.html"
    )


def test_local_navigation_is_restricted_to_the_exact_snapshot_server_origin():
    from visual_audit.run_audit import is_allowed_navigation

    assert is_allowed_navigation(
        "http://127.0.0.1:38123/recargar-free-fire-cuba.html",
        allowed_local_origin="http://127.0.0.1:38123",
    )
    assert not is_allowed_navigation(
        "http://127.0.0.1:38124/other-service",
        allowed_local_origin="http://127.0.0.1:38123",
    )
    assert not is_allowed_navigation(
        "http://example.com/redirect",
        allowed_local_origin="http://127.0.0.1:38123",
    )


def test_production_navigation_still_requires_official_https_origin():
    from visual_audit.run_audit import is_allowed_navigation

    assert is_allowed_navigation("https://tiendaelcastillo.github.io/recargar-free-fire-cuba.html")
    assert not is_allowed_navigation("http://tiendaelcastillo.github.io/recargar-free-fire-cuba.html")
