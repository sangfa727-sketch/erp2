# ERP2 Self-Hosting and Hosting-Portability Contract

## Goal

Run the same ERP2 Next.js standalone application on Vercel, a Docker-compatible VPS, or an organization-owned Linux server without changing application behavior or the Supabase production database. Hosting portability does not imply database migration.

## Runtime architecture

- Next.js standalone Node.js server runs in the `app` container on the private Compose network.
- Caddy is the only public container and terminates HTTPS on ports 80/443.
- Caddy forwards the original host/protocol and overwrites `X-Real-IP`; the app must never be published directly to the public network.
- Supabase remains the Auth/Postgres/Storage backend. No database, migration, or data copy is performed by this deployment package.
- The application container runs as UID/GID 10001, not root.

## Requirements

- A supported Linux host with Docker Engine and the Docker Compose plugin.
- A DNS name controlled by the operator, with A/AAAA records pointing to the server.
- Inbound TCP 80/443 (and optionally UDP 443) allowed for Caddy certificate issuance and HTTPS/HTTP3.
- A valid Supabase project URL and publishable/anon key, plus server-only credentials required by the enabled routes.
- Persistent storage for the Caddy data/config volumes and a secure backup process for those volumes.

## First deployment

1. Check out the approved ERP2 release/tag on the server; do not deploy an arbitrary feature branch.
2. Copy `.env.example` to `.env` and fill in the real values using a secret manager or a root-readable file. Do not commit `.env`.
3. Set `ERP2_DOMAIN` to the DNS name. Caddy obtains and renews HTTPS certificates automatically; ensure public DNS and inbound ports 80/443 are correctly configured.
4. Build and start with `docker compose up -d --build`.
5. Verify `docker compose ps`, `docker compose logs --tail=100 app proxy`, and `https://YOUR_DOMAIN/api/health`.
6. Run authenticated smoke tests for owner/staff login, logout, session refresh, tenant switching, permissions, and the critical POS/purchase/GRN/finance flows before routing users.

## Environment contract

- `NEXT_PUBLIC_SUPABASE_URL` and `NEXT_PUBLIC_SUPABASE_ANON_KEY` are public browser configuration and are embedded into client assets at image build time. Changing either requires rebuilding the image. They are not secrets.
- `SUPABASE_SERVICE_ROLE_KEY`, `GEMINI_API_KEY`, and any other server credentials are runtime-only secrets. Never pass them as Docker build arguments or expose them to browser code.
- `ERP2_TRUSTED_PROXY_HEADERS=true` is safe only behind the included trusted proxy (or another proxy configured to strip client-supplied forwarding headers and overwrite `X-Real-IP`). Never expose the app container directly when this is enabled.
- Preserve the production hostname during migration wherever possible. Configure that exact hostname in Supabase Auth Site URL and allowed redirect URLs before cutover. Validate cookie domain, Secure/SameSite behavior, email links, OAuth callbacks (if enabled), and password reset links.

## Migration with minimal user-visible impact

1. Keep the current production host serving users while the new host is provisioned and tested on a separate temporary hostname.
2. Use the same canonical custom domain on the new host only during the controlled cutover. Do not change the canonical URL or Supabase project as part of a hosting-only move.
3. Lower DNS TTL in advance; verify TLS, health, Auth callbacks, sessions, tenant boundaries, and critical workflows on the candidate host.
4. Switch DNS/reverse-proxy traffic only after explicit release approval. Keep the old host available for rollback until the new host is verified.
5. Existing browser sessions may require re-authentication if cookie scope, signing context, or Auth settings differ. Seamless session continuity must be proven, not assumed.

## Rollback

- Keep the previous image/tag and the previous host configuration.
- Roll back by restoring DNS/proxy traffic to the previous host; do not roll back or modify Supabase schema/data as part of an application-host rollback.
- Check whether any in-flight writes occurred during the cutover window before reopening traffic on the old host. Never run both hosts with incompatible application versions against a changed schema.

## Operations and security

- Back up Caddy's `/data` and `/config` volumes; protect them as operational secrets.
- Use an external monitoring/alerting service for availability, certificate expiry, disk capacity, and container restarts. The health endpoint is liveness-only and intentionally does not test or expose database state.
- Centralize logs with retention and access controls; redact credentials, tokens, session cookies, and personal data.
- Apply OS and Docker security updates, restrict SSH, firewall all ports except required administration and 80/443, and use least-privilege operators.
- Do not mount the Docker socket into the application container. Do not run the application as root.
- Production backups and restore drills for Supabase remain a separate responsibility; Caddy volume backups are not database backups.

## Release gates

A successful image build is not production readiness. Require Docker image smoke tests, authenticated browser/API E2E, tenant-isolation and authorization tests, accounting/stock reconciliation, backup-restore evidence, load/failure testing, and a reviewed rollback plan. No production cutover or database migration is authorized by this document.
