# Starter

An empty Protobase app to build your own from: sign-in and accounts, the migration scripts, an empty
`config/` and an empty `db/migrations/`. Add a table in a migration and its config, and Protobase gives you its API and
its admin screens. New to Protobase? The [getting started](https://docs.protobase.net/getting-started/) guide and
[From a table to an admin](https://docs.protobase.net/guides/table-to-admin/) walk through it.

## Run it locally

You need [Bun](https://bun.sh) 1.4 and Docker. The `protobase` command and TypeScript are installed once, globally, and
run every app; the app itself installs only `@protobase/types`, which gives your editor and `tsc` their types.

```sh
bun add --global @protobase/cli@^0.172.0 typescript@^7.0.2
bun install
bun run db:up                     # Postgres 18 in Docker on port 55432; creates .env from .env.example
bun run db:migrate
bun run protobase skill install   # gives Claude Code, Codex and other agents the Protobase docs of this version
bun run protobase users create you@example.com --role admin --generate-password
bun run dev                       # open the address it prints
```

Set your own `PROTOBASE_SECRET` in `.env` (`openssl rand -base64 32`). `bun run db:down` stops the database.

The Protobase dev image has the same command and TypeScript, so you can run the app in it instead of installing them.
After `bun install` and `bun run db:up`, on Linux or with Docker's host networking turned on:

```sh
docker run --rm -it --network host -v "$PWD:/workspace/app" -w /workspace/app \
  ghcr.io/prototeamhq/protobase-dev:0.172.0 bash
```

Then run the other commands in that shell. Keep the app under `/workspace`, where the image has its packages.

## Use it as a template

Press **Use this template** at the top of this page, then **Create a new repository**, to get your own copy with a
clean history. Clone it and run it as above:

```sh
git clone https://github.com/<you>/<your-repository>.git
cd <your-repository>
```

You can also fork it to contribute back, or start from it with `git clone https://github.com/protobase-community/starter.git`.

## Customise it

Your first table, a list of customers for example:

1. Write the migration `db/migrations/010_customers.sql`, numbered after the auth migrations, and run `bun run db:migrate`.
2. Run `bun run protobase scaffold <connection string> public.customers --ui` to generate and export
   `config/customers/data.ts` and `config/customers/ui.ts` for that table. If you write them yourself, export
   both from `config/index.ts`.
3. `bun run dev` shows the new list and record page.

- **Tables and screens.** Each table's data config is in `config/<name>/data.ts` (fields, validation, who may read
  and change what) and its screens in `config/<name>/ui.ts` (lists, filters, record pages), all exported from
  `config/index.ts`. See the [data config](https://docs.protobase.net/reference/data-config/) and [UI config](https://docs.protobase.net/reference/ui-config/)
  references.
- **Database changes.** Add a migration in `db/migrations/`, numbered after the last one, and run
  `bun run db:migrate`. Never edit a migration that has run. For a new table, `bun run protobase scaffold
  <connection string> <schema.table> --ui` reads the table and writes its `data.ts` and `ui.ts`, which you then adjust.
- **Sign-in and accounts** are the `auth` of `protobase.config.ts`, on Better Auth ([Login](https://docs.protobase.net/reference/auth/)).
- **Device sign-in and MCP** are enabled so clients can read records at `/api/mcp` and ask you to approve each
  change. To turn both off, remove `auth.signInDevices`, `auth.mcp` and `mcpEndpoint` from `protobase.config.ts`,
  then run `bun run protobase migration --off keep` and `bun run db:migrate`.
- **Coding agents.** [AGENTS.md](AGENTS.md) holds the rules an assistant follows when it changes the app.
- **Data from anywhere.** Use plain `f.text()` fields for names, addresses, postal codes and phone numbers. Patterns
  that require Latin letters or five digits exclude many valid names and postal codes.
- Check every change with `bun run typecheck`, `bun run build` and, after `bun run db:migrate`,
  `bun run doctor`, as CI does. Doctor checks the config against the database, such as the index each filterable or
  sortable field needs; Protobase Cloud runs it before it deploys.
- When you add your own functions, put `*.test.ts` files beside them and add `"test": "bun test"` to `scripts` in `package.json`.
  `@protobase/types` has no code, so run tests that import the config or a `@protobase/*` package in the dev image.

## Deploy it on Protobase Cloud

Push your copy to GitHub, then in the [console](https://console.protobase.net) press **New app** and pick **An existing
GitHub repository**. Protobase keeps the app in sync with the repository and deploys every push that passes
`db:migrate`, `typecheck` and doctor. New to the cloud? [Start here](https://console.protobase.net/start).

## Built with Protobase

[Protobase](https://github.com/PrototeamHQ/protobase) builds the app from a Postgres database and a typed config: each table's data config sits in
`config/<name>/data.ts` and its screens in `config/<name>/ui.ts`, all exported from `config/index.ts`, and
`protobase dev` and `protobase serve` serve the API and the app from them.

- Tested with Protobase **0.172.0**, and CI runs in the dev image of that release. The framework's code comes from the
  `protobase` command that runs the app, so a newer one within the range of `@protobase/types` in `package.json`
  updates the app with no change to its files. `tsconfig.json` extends the one in `@protobase/types`, and
  `protobase types` adds the app's own resource names.
  To move a copy of your own outside the range, install the new `@protobase/cli`, set the new range on
  `@protobase/types` and the new image in `.github/workflows/ci.yml`, run `bun install`, then run
  `bun run protobase migration` and commit the snapshot and any migrations it writes. `bun run db:migrate`
  applies the SQL files and the framework steps recorded in the snapshot. Run the same checks as CI before
  deploying. The [release notes](https://github.com/PrototeamHQ/protobase/releases) say what changed.
  [Versioning](https://docs.protobase.net/reference/versioning/) says how bundled and locked apps differ.
- Docs: [docs.protobase.net](https://docs.protobase.net). Source and issues: [PrototeamHQ/protobase](https://github.com/PrototeamHQ/protobase).
- This app started as an example in Protobase's repository; its history came with it.
- The same app is the `scratch` preset that new Protobase apps can start from ([`@protobase/presets`](https://github.com/PrototeamHQ/protobase/tree/main/packages/presets)).

## Notes

It has no resources, so `protobase doctor` refuses it until the first change adds one; `bun run doctor` passes with
nothing to check until then.

## Contributing

Contributions are welcome, from a typo to a new screen: see [CONTRIBUTING.md](CONTRIBUTING.md). A problem in Protobase
itself goes to [Protobase's issues](https://github.com/PrototeamHQ/protobase/issues).

## Licence

[Apache License 2.0](LICENSE).
