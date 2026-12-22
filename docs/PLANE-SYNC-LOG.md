# Plane → Saturn Rust Sync Log

Log of upstream `makeplane/plane` (`preview`) commits audited and ported to Saturn (Rust/Axum + PostgreSQL + React Router Bun workspace).

- **Latest synced upstream commit**: `8e60acef02` (`[WEB-8401] fix: limit Space bulk bind to own comment images (#10785)`)
- **Active branch**: `STN-060/fix-plane-security-parity-sync` (base `develop` / `a4bddec`)
- **Verification mode**: Local Bun frontend checks (`check:types`, `oxlint`, `oxfmt --check`) + GitHub Actions `CI/backend` and `CI/frontend` (no local Rust builds on Mac).

## Prior Sync History

| Saturn Release | Upstream Range / Commit | Summary |
| --- | --- | --- |
| `v1.6.0`–`v1.8.0` | `..327244d024` | Full Plane 1.5.1 parity: cycles/modules, pages/Yjs, `/live/*`, exports, Argon2id, API v1. |
| `v1.9.0` | `327244d024..f190e43008` | Security and contract parity wave (PR `#118`). |
| `v1.10.0` | `f190e43008..9ce8ad23ba` | Caddy asset rate limit, live WS pre-handshake frame/lifetime bounds, DE/FR i18n fixes (PRs `#121`–`#123`). |

## Sync Wave: `9f026aa1fb..8e60acef02` (47 non-merge commits)

### Migration

- [`migrations/0004_plane_10543_10514.sql`](../migrations/0004_plane_10543_10514.sql) (registered in [`src/main.rs`](../src/main.rs)):
  - Drops `pages.parent_id` (`#10543` / `WEB-10561`).
  - Clears `workspace_member_invites.message` where `message LIKE '%token=%'` (`#10514`).

### Ported — Rust Backend

| Commit | Plane Ref | Area | Saturn Files |
| --- | --- | --- | --- |
| `af01bf0626` | `#10489` | Apply work-item filters to `subscribed_issues` / counts / dist / cycles in `user_stats` | [`src/workspaces.rs`](../src/workspaces.rs), [`tools/smoke.d/98-api-v1-items.sh`](../tools/smoke.d/98-api-v1-items.sh) |
| `488355438d` | `GIT-449` `#10681` | Allow signed-in uploader to GET own unbound Space `COMMENT_DESCRIPTION` asset | [`src/public.rs`](../src/public.rs), [`tools/smoke.d/95-public.sh`](../tools/smoke.d/95-public.sh) |
| `47e3b2185a` | `WEB-10561` `#10543` | Remove `pages.parent_id` field, FK cascade entry, and parent validation | [`migrations/0004_plane_10543_10514.sql`](../migrations/0004_plane_10543_10514.sql), [`src/pages.rs`](../src/pages.rs), [`src/jobs_fk.rs`](../src/jobs_fk.rs), [`tools/smoke.d/70-pages.sh`](../tools/smoke.d/70-pages.sh), [`tools/smoke.d/99c-parity-live.sh`](../tools/smoke.d/99c-parity-live.sh) |
| `47e5417563` | `SECU-325` `#10560` | Cap cycle/module date ranges (`MAX_DATE_RANGE_DAYS = 3660`, TZ slack 1d) and clamp analytics end date | [`src/common.rs`](../src/common.rs), [`src/analytics.rs`](../src/analytics.rs), [`src/cycles.rs`](../src/cycles.rs), [`src/modules.rs`](../src/modules.rs), [`src/api_v1.rs`](../src/api_v1.rs), [`tools/smoke.d/40-cycles.sh`](../tools/smoke.d/40-cycles.sh), [`tools/smoke.d/50-modules.sh`](../tools/smoke.d/50-modules.sh) |
| `27360e3622` | `SECU-282` `#10572` | Per-user (`60/60s`) and per-`(user, asset)` duplicate (`5/60s`) throttles via `DashMap` | [`src/assets.rs`](../src/assets.rs), [`tools/smoke.d/90-assets.sh`](../tools/smoke.d/90-assets.sh) |
| `56fab0ee20` | `SECU-317` `#10567` | Close live WS sockets sending client `BroadcastStateless` (message type `6`) | [`src/pages.rs`](../src/pages.rs) |
| `51ba798ccf` | `SECU-301` `#10582` | Drop `image/svg+xml`, `text/css`, `text/javascript`, `text/xml`, `application/xml` from attachment allow-list | [`src/api_v1_assets.rs`](../src/api_v1_assets.rs), [`src/assets.rs`](../src/assets.rs), [`tools/smoke.d/90-assets.sh`](../tools/smoke.d/90-assets.sh) |
| `cd2c2b3374` | `SECU-266` `#10583` | Enforce restricted-guest rule when binding issue/comment assets | [`src/assets.rs`](../src/assets.rs) |
| `6eea5b201e` | `SECU-292` `#10584` | Scope Space asset patch/delete/restore to caller's own `COMMENT_DESCRIPTION` images | [`src/public.rs`](../src/public.rs), [`tools/smoke.d/95-public.sh`](../tools/smoke.d/95-public.sh) |
| `6bdea1b015` | `SECU-295` `#10587` | Exclude triage/archived work items from generic v1 PATCH (`{ACTIVE}`) | [`src/api_v1_items.rs`](../src/api_v1_items.rs) |
| `10edb1351c` | `SECU-313` `#10591` | Honour `skip_activity` only for description-only updates (intake does not accept `skip_activity`) | [`src/issues.rs`](../src/issues.rs), [`tools/smoke.d/31-issue-extras.sh`](../tools/smoke.d/31-issue-extras.sh) |
| `c3f8a03b9d` | `SECU-314` `#10592` | Cap bulk `issue-dates` at `500` items and deduplicate by `id` (last wins) | [`src/issues.rs`](../src/issues.rs), [`tools/smoke.d/31-issue-extras.sh`](../tools/smoke.d/31-issue-extras.sh) |
| `3413602efd` | `SECU-321` `#10593` | Strip `subscriber`, `mentions`, `intake_status`, `inbox_status` filters on public board issues list | [`src/public.rs`](../src/public.rs), [`tools/smoke.d/95-public.sh`](../tools/smoke.d/95-public.sh) |
| `08f0b70d48` | `SECU-279` `#10581` | Bound magic-code issue/auth (per-IP + total), password reset mail (`5/h` per recipient), 8-digit email code + 20-guess/24h limit | [`src/auth.rs`](../src/auth.rs), [`src/users.rs`](../src/users.rs) |
| `a60e807099` | `SECU-258` `#10579` | Check password before revealing `ADMIN_USER_DEACTIVATED`; dummy-hash missing/bot users on admin sign-in | [`src/auth.rs`](../src/auth.rs) |
| `be25643452` | `SECU-7` `#10731` | Revert `#10402`: allow anonymous anchor lookup for published boards (`404` for unpublished) | [`src/public.rs`](../src/public.rs), [`tools/smoke.d/95-public.sh`](../tools/smoke.d/95-public.sh) |
| `78d0274d37` | `#10514` | Omit `message` from `INVITE_JSON` and public invite view; clear stored token-bearing messages | [`migrations/0004_plane_10543_10514.sql`](../migrations/0004_plane_10543_10514.sql), [`src/workspaces.rs`](../src/workspaces.rs), [`tools/smoke.d/20-workspaces.sh`](../tools/smoke.d/20-workspaces.sh) |
| `08190e956a` | `SECU-747` `#10734` | Scope analytics chart cycle/module lookups to `i.project_id` | [`src/analytics.rs`](../src/analytics.rs) |
| `f5f7a8490a` | `SECU-734` `#10720` | Reset `workspace_members.role` only when re-activating a removed member on project invite accept | [`src/projects.rs`](../src/projects.rs) |
| `2c288ec419` | `SECU-745` `#10721` | Scope cycle/module counts, assignees, and blank `progress_snapshot` for restricted guests (app + v1) | [`src/cycles.rs`](../src/cycles.rs), [`src/modules.rs`](../src/modules.rs), [`src/api_v1.rs`](../src/api_v1.rs), [`tools/smoke.d/40-cycles.sh`](../tools/smoke.d/40-cycles.sh), [`tools/smoke.d/50-modules.sh`](../tools/smoke.d/50-modules.sh) |
| `e6f374e0d0` | `SECU-807` `#10775` | Enforce page access on page-file write/edit/delete/restore and duplicate copy task | [`src/assets.rs`](../src/assets.rs), [`src/side_effects.rs`](../src/side_effects.rs), [`tools/smoke.d/90-assets.sh`](../tools/smoke.d/90-assets.sh) |
| `eb698ca360` | `SECU-804` `#10772` | Ignore `avatar` text writes in `PATCH /api/users/me/`; clear `avatar` when `avatar_asset_id` is soft-deleted | [`src/users.rs`](../src/users.rs), [`src/assets.rs`](../src/assets.rs), [`tools/smoke.d/22-preferences.sh`](../tools/smoke.d/22-preferences.sh) |
| `d1224c3f3b` | `SECU-807` `#10770` | Enforce private page owner-only + restricted-guest own-page access on asset routes and legacy `project_id IS NULL` images | [`src/assets.rs`](../src/assets.rs), [`src/side_effects.rs`](../src/side_effects.rs), [`tools/smoke.d/90-assets.sh`](../tools/smoke.d/90-assets.sh) |
| `240eac3c2a` | `SECU-805` `#10771` | Match v1 work-item PATCH lookup to read (`{ACTIVE}`); Saturn has no v1 PUT upsert route | [`src/api_v1_items.rs`](../src/api_v1_items.rs), [`tools/smoke.d/98-api-v1-items.sh`](../tools/smoke.d/98-api-v1-items.sh) |
| `8e60acef02` | `WEB-8401` `#10785` | Reuse `OWN_SPACE_COMMENT_ASSET` check in Space bulk bind | [`src/public.rs`](../src/public.rs), [`tools/smoke.d/95-public.sh`](../tools/smoke.d/95-public.sh) |

### Ported — Frontend & Dependencies

| Commit | Plane Ref | Summary | Saturn Files |
| --- | --- | --- | --- |
| `0de58de5cd` | `#10666` | Localize cycle update and date conflict toast notifications | [`web/apps/web/components/cycles/modal.tsx`](../web/apps/web/components/cycles/modal.tsx) |
| `80500c6561` | `GIT-411` `#10524` | Keep Intake tabs visible when filter/sort labels are long | [`web/apps/web/components/inbox/inbox-filter/root.tsx`](../web/apps/web/components/inbox/inbox-filter/root.tsx), [`web/apps/web/components/inbox/inbox-filter/sorting/order-by.tsx`](../web/apps/web/components/inbox/inbox-filter/sorting/order-by.tsx), [`web/apps/web/components/inbox/sidebar/root.tsx`](../web/apps/web/components/inbox/sidebar/root.tsx) |
| `09cf9ed286` | `SECU-770` `#10773` | Validate route params in legacy redirect loaders | [`web/apps/web/app/routes/redirects/core/analytics.tsx`](../web/apps/web/app/routes/redirects/core/analytics.tsx), [`web/apps/web/app/routes/redirects/core/inbox.tsx`](../web/apps/web/app/routes/redirects/core/inbox.tsx), [`web/apps/web/app/routes/redirects/core/project-settings.tsx`](../web/apps/web/app/routes/redirects/core/project-settings.tsx) |
| `c0320bc27e` | `#10730` | Bump `i18next` `25.10.9` → `26.3.6`, `vite` `8.2.4` → `8.2.6`, overrides `css-what@8.1.0`, `terser@>=5.51.3 <6` | [`web/package.json`](../web/package.json), [`web/bun.lock`](../web/bun.lock) |

### Already Compliant in Saturn

| Commit | Plane Ref | Reason |
| --- | --- | --- |
| `64bcbdff3e` | `SECU-265` `#10565` | Rust PDF export already avoids unbounded Node image fetching. |
| `e843d2bbcc` | `#10513` | Test-only commit; `src/issues.rs::relations` already uses `workitems::visible_issue_sql`. |
| `642302fb1d` | `SECU-311` `#10564` | Rust PDF renderer does not fetch external image URLs. |
| `ab17ced708` | `SECU-293` `#10588` | Public intake activity records only validated fields. |
| `508848ee86` | `SECU-310` `#10575` | `comment_update`/`comment_delete` already call `visible_issue` (enforces restricted guest). |
| `06662c4150` | `SECU-305` `#10578` | `draft_delete` already filters `created_by_id = $3`. |
| `c062791f35` | `SECU-748` `#10736` | `pages.rs::duplicate` already links the copy only to the URL project. |
| `ef7e45f82c` | `SECU-747` `#10735` | `projects.rs::delete_point` already verifies `estimate_id = $3` and `id <> $5`. |
| `190755823b` | `SECU-809` `#10774` | v1 `link_create`/`link_update` already call `visible_item` (`{ACTIVE}`). |

### Already Present in `v1.10.0` (`origin/develop`)

| Commit | Plane Ref | Notes |
| --- | --- | --- |
| `3c4206f3a4` | `GIT-443` `#10520` | Work item modal click propagation fix already in `web/apps/web/components/issues/issue-modal/base.tsx`. |
| `0f8569ac4e` | `GIT-444` `#10523` | Plain-text file MIME inference Map already in `web/packages/services/src/file/helper.ts`. |
| `413b875781` | `#10665` | Caddyfile asset rate limit already synced in `79e5475` (`deployments/cli/community/*` N/A). |

### Not Applicable (Python / Node / Infra / Templates)

| Commit | Plane Ref | Reason |
| --- | --- | --- |
| `560ac034d5` | `INFRA-1707` `#10664` | Django 5.2.20 bump (Saturn has no Python/Django). |
| `941da71ac2` | `chore: update releases` | Upstream Plane package version bump. |
| `b161884c33` | `INFRA-1717` `#10691` | Caddy Go builder dep bumps; Saturn deploys Rust + Nginx. |
| `f4b54d0dc7` | `#10718` | Upstream PR template / `.claude` skill update. |
| `6298679c26` | `SECU-287` `#10570` | `deployments/{cli,swarm}/community` install scripts. |
| `e0dc97dde5` | `INFRA-1240` `#10136` | `apps/proxy/Caddyfile.aio.ce` (Saturn uses Nginx). |
