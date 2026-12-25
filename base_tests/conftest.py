# Modified by the Encore project (2026-12-25): never touch the real Mac, dialogs or saved skills in tests.
import os

import pytest

# These also load the Windows, Linux and plugin launchers, which this Mac-first project leaves out.
collect_ignore = ["test_issues_regression.py", "test_windows_and_android.py"]

# Starlette's TestClient sends "Host: testserver". The local API guard (skydive_agent.api.security)
# only accepts localhost / IP literals by default, so allow that test-only name here.
os.environ.setdefault("SKYDIVE_ALLOWED_HOSTS", "testserver")


@pytest.fixture(autouse=True)
def _no_real_mac(monkeypatch, tmp_path):
    from encore import safety
    from encore.elements import MacElementSource

    async def yes(_question):
        return True

    monkeypatch.setenv("ENCORE_SKILLS_DIR", str(tmp_path / "skills"))
    monkeypatch.setattr(safety, "mac_dialog", yes)
    # Many of these tests are about Live mode. tests/test_privacy.py covers it being off.
    monkeypatch.setattr("skydive_agent.api.skydive_session.LIVE_BY_DEFAULT", True)
    monkeypatch.setattr(MacElementSource, "snapshot", lambda self: None)
    monkeypatch.setattr(MacElementSource, "front", lambda self: None)
    monkeypatch.setattr(MacElementSource, "hit", lambda self, x, y: None)
    monkeypatch.setattr(MacElementSource, "find", lambda self, *a: None)


def pytest_collection_modifyitems(items):
    for item in items:
        if item.name in ("test_plugin_bundle_files_valid", "test_image_dedup_proxy_session_isolation"):
            item.add_marker(pytest.mark.skip(reason="needs MiniSkydive files this project leaves out"))
