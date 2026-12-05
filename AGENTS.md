# Working on this app

A Protobase app: each resource's data config in `config/<name>/data.ts` and its screens in `config/<name>/ui.ts`, all
exported from `config/index.ts`, over a Postgres database. Reference: https://docs.protobase.net. It starts empty: the
first change adds its first tables and resources.

## Database changes

- Every schema change is a new migration file in `db/migrations/`, numbered after the last one (`007_customers.sql`
  after the auth migrations). Never edit or remove a migration that exists: it has already run on the live database.
- Expand only, where possible: add tables, columns and indexes, and keep what the running app still reads. Rename or
  drop only when asked to, once nothing uses it.
- A migration Protobase writes on an update, with `protobase migration` or `protobase auth migration`, is committed as
  written, the `auth` schema's changes and the drops of Protobase's own records included: Protobase owns those objects
  and orders their changes, and marks with `protobase:breaks-older-code` one the version before cannot restart on.

## Never touch

- `auth/` and the `auth` schema, by hand: sign-in and accounts. Only the migrations Protobase writes change it.
- `.github/workflows/`.

## Scripts

The platform runs `db:migrate` (the auth schema's migrations included), `typecheck`, `test` and `protobase doctor`,
with their settings in the environment: keep them working. Before you finish, run `bun run typecheck`, `bun run test`
and, after `bun run db:migrate`, `bun run doctor`: it checks the config against the database as the platform does
before it deploys, such as the index each filterable or sortable field needs.

`bun run protobase skill install` gives Claude Code, Codex and other agents the Protobase skill of this version.
