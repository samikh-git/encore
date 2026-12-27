# Development

This page covers the folder layout, tests and builds. [AGENTS.md](../AGENTS.md) holds the project's working rules and decisions.

## Folders

| Folder or file | Contents |
|---|---|
| `app/` | Mac app (Swift package) |
| `src/skydive_agent/`, `src/encore/` | Python agent, see [architecture](architecture.md) |
| `eyes/` | Eye reader, its own uv project |
| `ios/` | iPhone app |
| `site/` | Website |
| `tests/` | Tests for Encore's code |
| `base_tests/` | MiniSkydive's tests |
| `config.toml` | Settings |
| `install.sh`, `ios/install.sh`, `start_app.sh` | Install on a Mac, install on an iPhone, and run |

## Python packages

`uv.lock` pins every version. After changing `pyproject.toml`, run `uv lock`.

## Tests

```bash
uv run pytest -q -n 3
uv run python tests/benchmark.py
(cd app && DEVELOPER_DIR=/Library/Developer/CommandLineTools swift test --disable-xctest --enable-swift-testing -Xswiftc -F -Xswiftc /Library/Developer/CommandLineTools/Library/Developer/Frameworks)
ios/Tests/run.sh
(cd site && pnpm check && pnpm build)
```

- The benchmark uses assumed model delays. It shows how much waiting is removed, not real speed.
- Trust the Swift tests only if you see "Test run with N tests". A plain `swift test` may run nothing.
- `DEVELOPER_DIR` makes Swift use the Command Line Tools, because the build fails when Xcode is selected.
- The Swift tests open real floating windows for a few seconds, and drag and click them. They need a screen but don't take over your mouse.
- `ios/Tests/run.sh` needs Xcode 27 and no phone.

## Build without replacing the app in use

```bash
SKYDIVE_BUNDLE_OUT="$(mktemp -d)" SKYDIVE_SKIP_BRAIN_JSON=1 app/scripts/bundle.sh
```

`SKYDIVE_SKIP_BRAIN_JSON=1` stops the build from changing which copy of the Python code the installed app uses.

## Install a new build

Quit Encore, keep a zipped copy of the old app, then build. Don't leave a second unzipped `Encore.app` around. Keep the bundle identifier and the `Skydive-Agent Dev` certificate, so that macOS keeps the permissions. The app runs the Python code from `src/`, so Python changes apply at the next start.

`app/scripts/package_dmg.sh` builds a disk image with the Python runtime inside.

`install.sh` can also run straight from the website. It then keeps the code in `~/.encore/code` and puts the app in Applications. `repo` and `address` in `site/src/site.ts` say where the code and the site are.

## Website

```bash
cd site
pnpm install
pnpm dev     # http://localhost:4321
```

See [site/README.md](../site/README.md).

## Files that change together

| Change | Also change |
|---|---|
| `src/encore/words.py` | `ios/Brain/Words.swift`, with `python3 ios/Tools/words.py` |
| `src/encore/safety.py` | `ios/Brain/Safety.swift` |
| `pyproject.toml` | `uv.lock`, with `uv lock` |
| Behaviour | `README.md`, these pages, `ios/README.md`, the website |

Files taken from MiniSkydive or Mobile Dive say in their first lines that Encore changed them. [AGENTS.md](../AGENTS.md) lists the rest.
