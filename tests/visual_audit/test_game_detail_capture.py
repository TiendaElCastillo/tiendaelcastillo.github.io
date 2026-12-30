from visual_audit.interactive_checkout import (
    AUDIT_GAME_CATEGORY_CASES,
    AUDIT_GAME_FIXTURE_PRODUCTS,
    PRODUCT,
)


EXPECTED_CATEGORIES = {
    "Free Fire": {"diamonds", "evo", "levels", "passes", "booyah"},
    "Mobile Legends: Bang Bang": {"diamonds", "passes", "memberships"},
    "Blood Strike": {"bc", "deals", "passes", "specials"},
    "PUBG Mobile": {"uc", "wow", "passes", "specials"},
    "Arena Breakout": {"bonds", "passes", "bundles", "cases"},
}


def test_all_five_game_catalogs_have_explicit_visual_capture_cases():
    actual = {
        case["game"]: set(case["categories"])
        for case in AUDIT_GAME_CATEGORY_CASES
    }

    assert actual == EXPECTED_CATEGORIES
    assert len(AUDIT_GAME_CATEGORY_CASES) == 5


def test_visual_audit_game_fixtures_are_synthetic_and_never_replace_checkout_fixture():
    assert AUDIT_GAME_FIXTURE_PRODUCTS[0] == PRODUCT
    assert len(AUDIT_GAME_FIXTURE_PRODUCTS) >= 18

    for product in AUDIT_GAME_FIXTURE_PRODUCTS[1:]:
        assert str(product["id"]).startswith("AUDIT-GAME-FIXTURE-")
        assert "SYNTHETIC-ONLY" in str(product["provider_product_id"])
        assert product["active"] is True
        assert product["storefront_visible"] is True
        assert product["price_transfer"] == 100
        assert product["price_mobile"] == 120
        assert product["price_usdt"] == 1


def test_blood_strike_fixture_products_meet_catalog_visibility_requirements():
    blood_strike = [
        product for product in AUDIT_GAME_FIXTURE_PRODUCTS
        if product["game"] == "Blood Strike"
    ]

    assert len(blood_strike) == 4
    for product in blood_strike:
        assert product["provider_region"] == "GLOBAL"
        assert product["provider_status"] == "active"
        assert product["provider_in_stock"] is True
        assert product["provider_requires_target"] is True
        assert product["provider_validation_supported"] is True
        assert product["provider_product_id"]
        assert product["provider_target_fields"] == ["player_id"]


def test_mobile_legends_fixture_products_require_both_player_and_zone_ids():
    mobile_legends = [
        product for product in AUDIT_GAME_FIXTURE_PRODUCTS
        if product["game"] == "Mobile Legends: Bang Bang"
    ]

    assert len(mobile_legends) == 3
    for product in mobile_legends:
        assert product["provider_region"] == "GLOBAL"
        assert product["provider_target_fields"] == ["game_user_id", "game_zone_id"]
        assert {field["key"] for field in product["provider_target_schema"]} == {
            "game_user_id", "game_zone_id"
        }
