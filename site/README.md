# Encore's website

A few static pages at [encore.samikh.dev](https://encore.samikh.dev), built with [Astro](https://astro.build) and hosted on Cloudflare
with its `cf` command.

```bash
pnpm install
pnpm dev      # http://localhost:4321
pnpm check    # types
pnpm build    # what will be uploaded, in .cloudflare/output
```

To put it online, sign in once with `pnpm exec cf auth login`, then:

```bash
pnpm run deploy
```

It has to be `pnpm run deploy`, because `pnpm deploy` is a command of pnpm itself.

- `src/pages/index.astro`: the home page and its text
- `src/pages/memory.astro`, `safety.astro`, `accessibility.astro`, `privacy.astro`: how each part works. Their numbers come from
  the code (`config.toml`, `src/encore/`, `EyePick.swift`), so change them together
- `src/site.ts`: the description, the link to the code and the address of this site, which the Install page and `/install.sh` use
- `src/components/Example.astro`: the example. The bar is redrawn from the app's code, so change it when the app's bar changes
- `src/styles/global.css`: the design rules, colours and type. Red is only for when Encore is acting
- `cloudflare.config.ts`: the name on Cloudflare and the domain. Change the domain here and in `src/site.ts` together

**Why not classic Pages?** `cf` refuses it ("Legacy Pages is not supported in `cf`") and points to `cf deploy`, which
Cloudflare calls the new version of Pages, on Workers. The site is only files, so no code runs on a visit.
pnpm downloads the right Node version for the project by itself.
