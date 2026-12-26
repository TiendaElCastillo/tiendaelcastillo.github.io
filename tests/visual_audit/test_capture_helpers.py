import pytest

from visual_audit.run_audit import (
    is_allowed_navigation,
    iter_scroll_positions,
    sanitize_message,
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
        content_height=50_000, viewport_height=844, max_captures=12
    )
    assert len(positions) == 12
    assert positions[0] == 0
    assert all(a < b for a, b in zip(positions, positions[1:]))
    assert truncated is True


def test_short_page_is_captured_once_without_truncation():
    positions, truncated = iter_scroll_positions(
        content_height=700, viewport_height=844, max_captures=12
    )
    assert positions == [0]
    assert truncated is False


def test_main_frame_navigation_is_limited_to_official_host():
    assert is_allowed_navigation("https://tiendaelcastillo.github.io/recargar-free-fire-cuba.html")
    assert not is_allowed_navigation("https://example.com/redirect")
    assert not is_allowed_navigation("javascript:alert(1)")


def test_diagnostic_message_redacts_query_and_secrets():
    message = "Request failed https://tiendaelcastillo.github.io/api?token=secret Bearer abc123"
    cleaned = sanitize_message(message)
    assert "token=secret" not in cleaned
    assert "abc123" not in cleaned
