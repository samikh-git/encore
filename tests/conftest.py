import pytest


@pytest.fixture(autouse=True)
def _no_real_mac(monkeypatch, tmp_path):
    from encore import privacy, safety
    from encore.elements import MacElementSource

    async def no(_question):
        return False

    monkeypatch.setenv("ENCORE_SKILLS_DIR", str(tmp_path / "skills"))
    monkeypatch.setattr(safety, "mac_dialog", no)
    monkeypatch.setattr(privacy, "apps", lambda: ())
    monkeypatch.setattr(privacy, "sites", lambda: ())
    monkeypatch.setattr(privacy, "_windows", lambda: [])
    monkeypatch.setattr(MacElementSource, "snapshot", lambda self: None)
    monkeypatch.setattr(MacElementSource, "front", lambda self: None)
    monkeypatch.setattr(MacElementSource, "hit", lambda self, x, y: None)
    monkeypatch.setattr(MacElementSource, "find", lambda self, *a: None)

    # A session makes its own executor, whatever the test's runtime uses, and would really open apps and click.
    try:
        from skydive_agent.api import skydive_session
    except ImportError:
        return

    def blocked(_self):
        raise AssertionError("a test tried to control the real Mac")
    monkeypatch.setattr(skydive_session._SkydiveWireExecutor, "_local_executor", blocked)
