# Supabase production Edge Function source snapshot

Snapshot date: 2026-12-27
Project ref: kfllglkfncebpknnugnx
Database project: Tienda-El-Castillo
Source branch base: main at time branch creation
Dedicated backup branch: backup/supabase-edge-functions-20261227

## Deployed Edge Functions verified against repository main

| Function | Deployed version | Deployed source SHA-256 | Repository source equals deployed |
|---|---:|---|---|
| central-one-sync | 10 | 6d8411d115011fa54e9f6e5ae8688451c111dc7a6396aea4cf34698abb99652f | Yes |
| central-one-player-validate | 8 | 3f2ae19cbee0ccfe6a337a27d57cc95a013b5f06ae4d0c874fd1051983bbcdd9 | No — exact deployed source saved in this branch at `supabase/production-backup-2026-12-27/edge-functions/central-one-player-validate/index.ts` |
| central-one-order | 30 | 63b93e794e82e46fceb79bc9887bc4786ca288fde6972862e09db335a5909b37 | Yes |
| central-one-read | 6 | 1bdc58a75d641f95899ed2528857ea27afa11be7c3aab244783d9ba5bfb544d3 | Yes |

The three matching sources remain available at `supabase/functions/<function>/index.ts` from the base commit. This snapshot preserves the one deployed source that differed from the current repository source.

## Scope limitation

This branch preserves Edge Function source code only. It is **not** a database dump and does not contain Auth user records, database table data, Storage object bytes, Vault secrets, project API/auth settings, or database credentials. A separate export and configuration backup is still required before migration.
