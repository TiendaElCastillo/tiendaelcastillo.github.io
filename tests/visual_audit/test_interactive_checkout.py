from pathlib import Path
import re

from visual_audit.interactive_checkout import (
    ADMIN_PROFILE,
    FORBIDDEN_DISPATCH_PATHS,
    PRODUCT,
    PAYMENT_METHODS,
    SyntheticBackend,
    _wait_for_admin_section,
    _capture_filename,
    classify_supabase_write,
)


def test_central_one_dispatch_function_is_explicitly_forbidden():
    assert "/functions/v1/central-one-order" in FORBIDDEN_DISPATCH_PATHS
    assert classify_supabase_write("POST", "/functions/v1/central-one-order") == "blocked-central-one-dispatch"


def test_wallet_auto_order_rpc_is_explicitly_forbidden():
    assert classify_supabase_write("POST", "/rest/v1/rpc/create_wallet_order") == "blocked-central-one-dispatch"
    assert classify_supabase_write("POST", "/rest/v1/rpc/claim_central_one_wallet_order") == "blocked-central-one-dispatch"


def test_direct_manual_order_rpc_is_mocked_not_sent():
    assert classify_supabase_write("POST", "/rest/v1/rpc/create_direct_order_with_payment_proof") == "synthetic-mock"


def test_unknown_supabase_mutation_is_denied_by_default():
    assert classify_supabase_write("POST", "/rest/v1/orders") == "blocked-unexpected-write"
    assert classify_supabase_write("PATCH", "/rest/v1/products?id=eq.fake") == "blocked-unexpected-write"
    assert classify_supabase_write("DELETE", "/rest/v1/orders?id=eq.fake") == "blocked-unexpected-write"


def test_synthetic_order_exists_only_in_memory_and_never_has_provider_order_id():
    backend = SyntheticBackend()
    result = backend._create_fake_order({
        "p_order_id": "00000000-0000-4000-8000-000000000099",
        "p_payment_method": "Saldo móvil",
        "p_player_id": "123456789",
        "p_player_name": "Jugador simulado",
    })

    assert result["status"] == "payment_review"
    assert result["order_created"] is True
    assert backend.order_create_count == 1
    assert backend.fake_order["central_one_status"] == "not_submitted"
    assert backend.fake_order["central_one_order_id"] is None
    assert backend.fake_order["central_one_submitted_at"] is None
    assert backend.fake_order["central_one_idempotency_key"] is None
    assert backend.central_one_attempts == []
    assert backend.fake_order["provider_product_id"] == PRODUCT["provider_product_id"]
    assert "DEMO" in backend.fake_order["package_name"]


def test_only_mock_fixture_routes_are_treated_as_synthetic_storage_writes():
    assert classify_supabase_write("POST", "/storage/v1/object/payment-proofs/fake.webp") == "synthetic-storage-mock"
    assert classify_supabase_write("POST", "/storage/v1/object/avatars/fake.png") == "blocked-unexpected-write"



def test_synthetic_backend_supports_an_isolated_admin_identity():
    backend = SyntheticBackend(profile=ADMIN_PROFILE)

    assert backend.profile["role"] == "admin"
    assert backend.profile["id"] != PRODUCT["id"]
    assert backend.profile["email"].endswith(".invalid")


def test_central_one_sync_edge_function_is_explicitly_forbidden():
    path = "/functions/v1/central-one-sync"

    assert path in FORBIDDEN_DISPATCH_PATHS
    assert classify_supabase_write("POST", path) == "blocked-central-one-dispatch"


def test_central_one_read_is_mocked_instead_of_contacting_the_provider():
    assert classify_supabase_write("POST", "/functions/v1/central-one-read") == "synthetic-mock"



def test_admin_section_waits_for_every_matching_panel():
    events = []

    class WaitablePanel:
        def __init__(self, index):
            self.index = index

        def wait_for(self, *, state, timeout):
            events.append((self.index, state, timeout))

    class AdminSectionLocator:
        def count(self):
            return 2

        def nth(self, index):
            return WaitablePanel(index)

    class FakePage:
        def locator(self, selector):
            assert selector == '#admin [data-admin-section="central"]'
            return AdminSectionLocator()

    assert _wait_for_admin_section(FakePage(), "central", timeout=1234) == 2
    assert events == [(0, "visible", 1234), (1, "visible", 1234)]



def test_customer_and_admin_capture_filenames_cannot_collide():
    customer = _capture_filename("ANTES · main", "desktop", "07-cuenta-cliente", 1)
    admin = _capture_filename("ANTES · main", "desktop", "08-admin-solo-lectura", 1)

    assert customer != admin
    assert "07-cuenta-cliente" in customer
    assert "08-admin-solo-lectura" in admin


def test_capture_filename_is_safe_deterministic_and_unique_by_viewport_and_index():
    first = _capture_filename("DESPUÉS · candidato", "mobile", "07-cuenta-cliente", 2)
    other_viewport = _capture_filename("DESPUÉS · candidato", "desktop", "07-cuenta-cliente", 2)
    other_index = _capture_filename("DESPUÉS · candidato", "mobile", "07-cuenta-cliente", 3)

    assert first == _capture_filename("DESPUÉS · candidato", "mobile", "07-cuenta-cliente", 2)
    assert first != other_viewport
    assert first != other_index
    assert first.endswith(".jpg")
    assert all(char.islower() or char.isdigit() or char in "-." for char in first)



def test_cup_payment_fixtures_cover_four_submethods_with_only_two_enabled():
    by_name = {item["name"]: item for item in PAYMENT_METHODS}

    assert by_name["Transferencia CUP"]["active"] is True
    assert by_name["EnZona"]["active"] is True
    assert by_name["Bolsa MiTransfer"]["active"] is False
    assert by_name["iPhone"]["active"] is False
    assert "Banca Remota" in by_name["iPhone"]["instructions"]


def test_synthetic_cup_order_requires_and_persists_canonical_submethod():
    backend = SyntheticBackend()
    result = backend._create_fake_order({
        "p_order_id": "00000000-0000-4000-8000-000000000091",
        "p_payment_method": "Transferencia CUP",
        "p_payment_submethod": "transfermovil",
        "p_player_id": "123456789",
        "p_player_name": "Jugador simulado",
        "p_reference": "AUDITCUP123",
    })

    assert result["status"] == "payment_review"
    assert backend.fake_order["payment_method"] == "Transferencia CUP"
    assert backend.fake_order["payment_submethod"] == "transfermovil"
    assert backend.fake_order["central_one_status"] == "not_submitted"
    assert backend.central_one_attempts == []


def test_synthetic_cup_order_rejects_missing_or_disabled_submethod():
    for submethod in (None, "mitransfer", "banca_remota"):
        backend = SyntheticBackend()
        try:
            backend._create_fake_order({
                "p_payment_method": "Transferencia CUP",
                "p_payment_submethod": submethod,
                "p_player_id": "123456789",
            })
        except ValueError:
            pass
        else:
            raise AssertionError(f"El auditor permitió crear un pedido CUP con el ID bloqueado {submethod!r}.")
        assert backend.order_create_count == 0
        assert backend.fake_order is None


def test_synthetic_enzona_order_stays_in_manual_payment_review():
    backend = SyntheticBackend()
    result = backend._create_fake_order({
        "p_payment_method": "Transferencia CUP",
        "p_payment_submethod": "enzona",
        "p_player_id": "123456789",
    })

    assert result["status"] == "payment_review"
    assert backend.fake_order["payment_submethod"] == "enzona"
    assert backend.fake_order["paid_at"] is None
    assert backend.fake_order["payment_confirmed_at"] is None
    assert backend.fake_order["central_one_status"] == "not_submitted"
    assert backend.central_one_attempts == []


def test_candidate_checkout_parent_payment_choice_uses_full_grid_width():
    root = Path(__file__).resolve().parents[2]
    html = (root / "index.html").read_text(encoding="utf-8")
    service_worker = (root / "sw.js").read_text(encoding="utf-8")

    assert '#checkoutView .checkout-method-choice.checkout-method-locked{grid-column:1 / -1}' in html
    assert re.search(r'const CACHE_NAME = CACHE_PREFIX \+ "shell-v\d+"', service_worker)
