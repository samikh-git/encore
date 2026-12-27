# Contributing

```bash
./dev setup    # Python and website packages
./dev check    # tests for what you changed since main
./dev build    # does the Mac app still build? The app in use stays as it is.
./dev hooks    # optional: stop commits with keys, private files or stale generated files
```

`./dev check all` runs everything, and `./dev doctor` lists the tools each part needs. The Swift tests open real
windows for a few seconds; `--no-windows` skips those, if you didn't touch the windows. To run the app, see the
[README](README.md).

## A change

- A fix comes with a test that fails without it.
- A new safety check also needs a test that everyday tasks still finish without a question (`tests/test_decisions.py`).
- Say what hasn't been tried by a person or on a real device.
- Commit titles are short sentences about what changes for the person using Encore, with "iPhone:" in front for iPhone work.

[AGENTS.md](AGENTS.md) has the folders, builds, files that change together and the decisions already made.
