# Visual Audit PDF Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Generate six themed PDF documents with current mobile and desktop screenshots of all public Tienda El Castillo pages, then deliver them as a short-lived GitHub Actions artifact that ChatGPT can download and inspect.

**Architecture:** A Python Playwright runner visits only public URLs, captures scroll-sized viewport segments at desktop and mobile sizes, and records sanitized browser/network diagnostics. ReportLab builds six themed PDFs and a compact JSON summary; GitHub Actions uploads them as an authenticated, short-retention artifact.

**Tech Stack:** Python 3.13, Playwright 1.66.1, Chromium, ReportLab 5.2.0, Pillow 13.0.0, GitHub Actions, actions/upload-artifact@v4.

**Spec:** `docs/superpowers/specs/2026-12-25-visual-audit-pdf-design.md`

## Global Constraints

- Work only on `feature/visual-audit-pdf`; do not merge, deploy, or modify `main`.
- Keep all testing read-only: permit GET/HEAD/OPTIONS only; block POST/PUT/PATCH/DELETE, login, registration, orders, payment, wallet, admin and Supabase writes.
- Block PostHog and Google Analytics event endpoints so synthetic visits do not pollute production analytics.
- Capture only public logged-out pages.
- Use standard GitHub-hosted runners in the public repo; do not use larger runners or third-party paid browser services.
- Keep artifact retention at 3 days and fail if total output exceeds 40 MB.
- Do not store raw screenshot files separately in the artifact; embed compressed images in PDFs and remove temporary captures.
- Sanitize diagnostics: no query parameters, headers, cookies, request bodies, tokens, account IDs, or personal data.
- Generate exactly six themed PDFs plus `resumen-visual.json`.
- Use no dependency upgrades or unpinned dependencies.

## Review Focus

1. A target URL unexpectedly redirects to a login page or external host. Test URL allowlisting and final-origin validation.
2. A very long or lazy-loaded page changes its height while scrolling. Test bounded scroll capture and flag truncation.
3. A failed page or browser request occurs. Test that the remaining URLs still generate documents and the failure is recorded.
4. A page contains sensitive query parameters or console output. Test sanitization before JSON serialization.
5. Images/PDF pages are missing, unreadable, blank, or too large. Test PDF page count/signature, non-empty page images, and the 40 MB output guard.

---

### Task 1: Public page inventory and document grouping

**Files:**
- Create: `visual-audit/targets.json`
- Create: `tests/visual_audit/test_targets.py`

**Interfaces:**
- Produces six stable groups: `01-portada-y-catalogo`, `02-free-fire-y-booyah`, `03-mobile-legends`, `04-otros-juegos`, `05-pagos-y-seguimiento`, `06-marca-y-canales`.
- Each target has `name`, `path`, and `group`; the base host is configured separately.

- [ ] Write tests `test_exactly_six_pdf_groups`, `test_every_documented_public_page_is_included_once`, `test_all_targets_are_relative_paths`, and `test_targets_have_no_query_or_external_host`.
- [ ] Run `python -m pytest tests/visual_audit/test_targets.py -q`; confirm expected failures before adding the config.
- [ ] Add the 12 public routes from the production map to `targets.json`.
- [ ] Re-run the tests and verify they pass.
- [ ] Commit only these files.

### Task 2: Browser capture and safe diagnostics

**Files:**
- Create: `visual-audit/run_audit.py`
- Create: `tests/visual_audit/test_capture_helpers.py`

**Interfaces:**
- `validate_target(base_url: str, path: str) -> str` returns an allowlisted HTTPS URL on `tiendaelcastillo.github.io`.
- `sanitize_url(url: str) -> str` removes query, fragment, and credentials.
- `capture_page(page, target, viewport, output_dir, max_screenshots) -> dict` captures bounded viewport segments and returns metadata/diagnostics.
- Desktop viewport: 1365 × 900. Mobile viewport: 390 × 844.
- Maximum screenshots per target and viewport: 12; record `truncated=true` when more content remains.

- [ ] Write tests `test_rejects_external_host`, `test_sanitizes_query_and_fragment`, `test_rejects_non_https_base`, `test_scroll_capture_is_bounded`, and `test_diagnostics_omit_query_strings`.
- [ ] Run `python -m pytest tests/visual_audit/test_capture_helpers.py -q`; confirm expected failures.
- [ ] Implement the allowlist, Playwright navigation, load stabilization, scroll segmentation, error collection, and failure isolation.
- [ ] Run the focused tests and a mocked/synthetic browser test; confirm they pass.
- [ ] Commit only the runner and its tests.

### Task 3: Six readable PDF documents

**Files:**
- Create: `visual-audit/build_reports.py`
- Create: `tests/visual_audit/test_pdf_reports.py`

**Interfaces:**
- `build_reports(captures: list[dict], output_dir: Path, generated_at: str) -> list[Path]` creates exactly six PDFs, including a summary page and labeled capture pages.
- `write_summary(captures: list[dict], output_path: Path) -> None` writes sanitized JSON diagnostics.
- `check_artifact_size(output_dir: Path, max_bytes: int) -> int` returns total size or raises a descriptive error when the 40 MB ceiling is exceeded.

- [ ] Write tests `test_builds_six_pdfs`, `test_pdf_contains_page_objects_and_nonempty_bytes`, `test_page_metadata_is_included`, `test_summary_has_no_sensitive_query_strings`, and `test_size_guard_rejects_oversized_output`.
- [ ] Run `python -m pytest tests/visual_audit/test_pdf_reports.py -q`; confirm expected failures.
- [ ] Implement PDF building with image fit, clear labels, group summaries, and one screenshot per PDF page.
- [ ] Remove temporary screenshots only after all six PDFs and summary have been created successfully.
- [ ] Run all PDF tests and render a sample PDF for visual inspection.

### Task 4: GitHub Actions workflow and artifact delivery

**Files:**
- Create: `.github/workflows/visual-audit-pdf.yml`
- Create: `visual-audit/requirements.txt`
- Modify: `visual-audit/README.md`

**Interfaces:**
- Workflow name: `Auditoría visual - informes PDF`.
- First test trigger: push to `feature/visual-audit-pdf`; later `workflow_dispatch` and weekly schedule when available from the default branch.
- Artifact: `visual-audit-pdf-${{ github.run_number }}`, retention 3 days.
- Output path: `visual-audit-output/`; maximum 40 MB.

- [ ] Pin Playwright 1.66.1, ReportLab 5.2.0 and Pillow 13.0.0 in `requirements.txt`.
- [ ] Write the workflow with `contents: read`, standard `ubuntu-latest`, concurrency cancellation, 30-minute timeout and no secrets.
- [ ] Upload the PDF set with `actions/upload-artifact@v4`, 3-day retention and compression; preserve partial diagnostics on failure.
- [ ] Validate YAML/workflow structure and run existing store tests unchanged.
- [ ] Commit only workflow, requirements, and README changes.

### Task 5: End-to-end run and PDF acceptance

**Files:**
- No production files may be modified.
- Update: `visual-audit/README.md` with the actual run and artifact retrieval steps.

**Interfaces:**
- Outputs six PDFs and one JSON summary within one downloadable GitHub artifact.
- ChatGPT retrieves it with GitHub's workflow-artifact functions, materializes the ZIP through Files, and reads the PDFs with image rendering.

- [ ] Trigger the workflow by pushing a scoped commit to the feature branch.
- [ ] Inspect workflow run, job output, artifact list, and artifact size.
- [ ] Download the artifact using the GitHub connector and materialize the ZIP through Files.
- [ ] Extract the PDFs and inspect their pages; confirm six readable documents, mobile/desktop evidence and no blank/corrupt pages.
- [ ] Check that only public pages were visited and no authentication, transaction, payment, or Supabase mutation occurred.
- [ ] Report limitations honestly; keep authenticated/admin flows out of scope until a safe staging account is authorized.

---

## Self-review

- All 13 public URLs in the production map are assigned once across six groups.
- The runner, PDF generator, workflow, artifact download and visual inspection each have explicit deliverables and verification.
- The size guard and retention policy bound storage usage.
- Authentication and all financial/admin actions are excluded from the first release.
