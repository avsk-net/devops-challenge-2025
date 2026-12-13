import sys
from pathlib import Path

import pytest

# Make `import main` and `import support` work when pytest runs from app/.
APP_DIR = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(APP_DIR))
sys.path.insert(0, str(APP_DIR / "tests"))

from support import FAKE_KEY, make_upstream  # noqa: E402

import main  # noqa: E402


@pytest.fixture(autouse=True)
def reset_state(monkeypatch):
    """Each test starts with a known key, a fresh health cache and no network."""
    monkeypatch.setattr(main, "WEATHER_API_KEY", FAKE_KEY)
    monkeypatch.setattr(main, "_health_cache", {"at": 0.0, "result": None})
    yield


@pytest.fixture
def upstream(monkeypatch):
    """Install a mock upstream. Usage: upstream(lambda request: httpx.Response(200, json=...))."""

    def install(handler):
        monkeypatch.setattr(main, "upstream_client", make_upstream(handler))

    return install
