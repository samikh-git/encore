import pytest


@pytest.fixture(autouse=True)
def _no_real_mac(monkeypatch, tmp_path):
    from encore import safety
    from encore.elements import MacElementSource

    async def no(_question):
        return False

    monkeypatch.setenv("ENCORE_SKILLS_DIR", str(tmp_path / "skills"))
    monkeypatch.setattr(safety, "mac_dialog", no)
    monkeypatch.setattr(MacElementSource, "snapshot", lambda self: None)
    monkeypatch.setattr(MacElementSource, "front", lambda self: None)
    monkeypatch.setattr(MacElementSource, "hit", lambda self, x, y: None)
    monkeypatch.setattr(MacElementSource, "find", lambda self, *a: None)
