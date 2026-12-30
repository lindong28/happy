# Deployment

<a id="required-services"></a>

## Choose a runtime

| Use case | Entry and database |
|---|---|
| Personal macOS relay | Follow the [LaunchAgent guide](../packages/happy-server-self-host/README.md#personal-macos-relay). Installation writes the service definition. Migrate with the same environment before starting it. Verify phone connectivity separately from process registration. |
| Single standalone container | The root [Dockerfile](../Dockerfile) runs [standalone.ts](../packages/happy-server/sources/standalone.ts) with `migrate` followed by `serve`. Its migration opens PGlite. Serving defaults to PGlite even when `DATABASE_URL` is present. Keep the data volume and follow the [standalone instructions](../packages/happy-server/README.md#self-hosting-with-docker). |
| External Postgres | [Dockerfile.server](../Dockerfile.server) runs the [server package](../packages/happy-server/package.json) start script, which loads [main.ts](../packages/happy-server/sources/main.ts). [Database selection](../packages/happy-server/sources/storage/db.ts) defaults to Postgres on this path. Set `DATABASE_URL`, keep `DB_PROVIDER` unset or set it to `postgres`, and deploy Prisma migrations against that same database before serving. |

Switching a database setting does not copy existing records. Check the intended database, backups and storage location before any migration. The remaining deployment instructions describe the Postgres service.

## Runtime overview

- The API uses Fastify and Socket.IO. Metrics can run on a separate port.
- When `REDIS_URL` is set, startup checks Redis and the [socket server](../packages/happy-server/sources/app/api/socket.ts) uses its streams adapter. See [multi-process deployment](multi-process.md) before adding replicas.
- Without `S3_HOST`, [file storage](../packages/happy-server/sources/storage/files.ts) uses `files/` under `DATA_DIR` (default `./data`). Keep it on persistent storage. For S3, provision a bucket and follow the [bucket configuration](../packages/happy-server/README.md#s3-bucket-configuration-when-self-hosting-with-s3). A [local MinIO example](../packages/happy-server/deploy/overlays/local/minio.yaml) is available for Kubernetes development.

## Environment variables

**Required for the Postgres service**
- `DATABASE_URL` for the target database.
- `HANDY_MASTER_SECRET` for auth tokens and server-side encryption.

**When enabled**
- `REDIS_URL` for the shared Redis instance.
- `S3_HOST`, `S3_ACCESS_KEY`, `S3_SECRET_KEY`, `S3_BUCKET` and `S3_PUBLIC_URL` for object storage.

**Common**
- `PORT`: API server port (default `3005`).
- `METRICS_ENABLED`: set to `false` to disable metrics server.
- `METRICS_PORT`: metrics server port (default `9090`).
- `S3_PORT`: optional S3 port.
- `S3_USE_SSL`: `true`/`false` (default `true`).

**Optional integrations**
- GitHub OAuth/App: `GITHUB_CLIENT_ID`, `GITHUB_CLIENT_SECRET`, `GITHUB_APP_ID`, `GITHUB_PRIVATE_KEY`, `GITHUB_WEBHOOK_SECRET`, plus redirect URL/URI.
  - `GITHUB_REDIRECT_URL` is used by the OAuth callback handler.
  - `GITHUB_REDIRECT_URI` is used by the GitHub App initializer.
- Voice: `ELEVENLABS_API_KEY` (required for `/v1/voice/conversations` in production).
- Subscriptions: none. The server no longer checks subscriptions (the phones track them with RevenueCat), so `REVENUECAT_API_KEY` is unused and can be removed from deployments.
- Debug logging: `DANGEROUSLY_LOG_TO_SERVER_FOR_AI_AUTO_DEBUGGING` (enables file logging + dev log endpoint).

## Docker image
A production Dockerfile is provided at `Dockerfile.server`.

Key notes:
- The server defaults to port `3005` (set `PORT` explicitly in container environments).
- The image includes FFmpeg and Python for media processing.

## Kubernetes manifests
The [server manifest](../packages/happy-server/deploy/handy.yaml) defines the Deployment, Service and ExternalSecrets. Provision the Redis and object storage endpoints referenced there separately.

The deployment config expects:
- Prometheus scraping annotations on port `9090`.
- A secret named `handy-secrets` populated by ExternalSecrets.
- A service mapping port `3000` to container port `3005`.

## Production deployment order

This section describes the upstream TeamCity workflow. For the personal relay, follow the [macOS service guide](../packages/happy-server-self-host/README.md#personal-macos-relay).

The `Lab_HappyServer` TeamCity build runs Build, Push, and its private Deploy
recipe in order. The recipe runs `prisma migrate deploy` in a one-off
Kubernetes Job using the new image and `handy-secrets`, then applies
`handy.yaml` and waits for the rollout. A failed migration exits before apply.

GitHub CI continues to apply migrations to its disposable Postgres database.
Production migrations run before the rolling update, so they must remain
compatible with the currently running release; destructive changes require an
expand/contract deployment.

## Local dev helpers
The server package includes scripts for local infrastructure:
- `pnpm --filter happy-server db` (Postgres in Docker)
- `pnpm --filter happy-server redis`
- `pnpm --filter happy-server s3` + `s3:init`

Use `.env`/`.env.dev` to load local settings when running `pnpm --filter happy-server dev`.

## Implementation references
- Entrypoint: `packages/happy-server/sources/main.ts`
- Dockerfile: `Dockerfile.server`
- Kubernetes manifests: `packages/happy-server/deploy`
- Env usage: `packages/happy-server/sources` (`rg -n "process.env"`)
