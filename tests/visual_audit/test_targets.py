import json
from pathlib import Path

CONFIG = Path(__file__).parents[2] / "visual_audit" / "targets.json"
EXPECTED_GROUPS = {
    "01-portada-y-catalogo",
    "02-free-fire-y-booyah",
    "03-mobile-legends",
    "04-otros-juegos",
    "05-pagos-y-seguimiento",
    "06-marca-y-canales",
}
EXPECTED_PATHS = {
    "/",
    "/recargas-juegos-cuba.html",
    "/recargar-free-fire-cuba.html",
    "/pase-booyah-free-fire-cuba.html",
    "/recargar-mobile-legends-cuba.html",
    "/pases-mobile-legends-cuba.html",
    "/recargar-blood-strike-cuba.html",
    "/recargar-pubg-mobile-cuba.html",
    "/recargar-arena-breakout-cuba.html",
    "/como-pagar-recargas-juegos-cuba.html",
    "/consultar-estado-recarga-cuba.html",
    "/sobre-tienda-el-castillo.html",
    "/canal-whatsapp-tienda-el-castillo.html",
}


def load_config():
    return json.loads(CONFIG.read_text(encoding="utf-8"))


def test_exactly_six_pdf_groups():
    config = load_config()
    assert {group["id"] for group in config["groups"]} == EXPECTED_GROUPS
    assert len(config["groups"]) == 6


def test_every_documented_public_page_is_included_once():
    config = load_config()
    paths = [page["path"] for group in config["groups"] for page in group["pages"]]
    assert set(paths) == EXPECTED_PATHS
    assert len(paths) == len(set(paths)) == len(EXPECTED_PATHS)


def test_all_targets_are_relative_paths_without_query_or_fragment():
    config = load_config()
    for group in config["groups"]:
        for page in group["pages"]:
            assert page["path"].startswith("/")
            assert "?" not in page["path"]
            assert "#" not in page["path"]
            assert not page["path"].startswith("//")


def test_capture_viewports_and_limits_are_explicit():
    config = load_config()
    viewports = {item["name"]: (item["width"], item["height"]) for item in config["viewports"]}
    assert viewports == {"desktop": (1365, 900), "mobile": (390, 844)}
    assert config["max_screenshots_per_target_viewport"] == 12
    assert config["max_artifact_bytes"] == 40 * 1024 * 1024
}