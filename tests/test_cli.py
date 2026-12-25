from encore.cli import main
from encore.skill import Skill, SkillStore, Step


def test_a_tampered_speech_model_is_rejected(tmp_path, monkeypatch):
    import io

    import pytest

    from skydive_agent.audio import asr

    monkeypatch.setattr(asr.urllib.request, "urlopen", lambda *a, **k: io.BytesIO(b"not the model"))
    with pytest.raises(RuntimeError, match="checksum"):
        asr.ensure_sensevoice_model(tmp_path)
    assert not (tmp_path / "model.int8.onnx").exists()


def test_speech_model_is_never_fetched_silently(tmp_path, monkeypatch):
    import pytest

    from skydive_agent.audio import asr
    from skydive_agent.config import ASRConfig

    monkeypatch.setattr(asr, "resolve_sensevoice_dir", lambda _="": tmp_path)
    monkeypatch.setattr(asr, "ensure_sensevoice_model", lambda d: pytest.fail("tried to download"))
    with pytest.raises(FileNotFoundError, match="not been downloaded"):
        asr.LocalSenseVoiceASR(ASRConfig())._ensure_loaded_sync()


def test_list_and_forget(tmp_path, capsys):
    skill = Skill("play {a} in TV", [Step("open_app", {"text": "TV"})])
    SkillStore(tmp_path / "skills").save(skill)
    assert main(["skills"]) == 0 and "play {a} in TV" in capsys.readouterr().out
    assert main(["forget", "../../etc"]) == 1
    assert main(["forget", skill.id]) == 0
    assert main(["skills"]) == 0 and "Nothing learned" in capsys.readouterr().out
