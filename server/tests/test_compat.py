"""1.3.1: which app versions the server serves."""
import pytest
from fastapi import HTTPException
from starlette.requests import Request

from verlium import compat

RULES = [
    {"from": "1.4.2", "to": "1.4.2", "level": "read_only"},  # one bad build
    {"from": "1.3.5", "to": "1.3.9", "level": "read_only"},
    {"from": "1.4.0", "to": None, "level": "full"},
]


def _req(method):
    return Request({"type": "http", "method": method, "headers": [], "query_string": b""})


def test_parse():
    assert compat.parse("1.3.1") == (1, 3, 1)
    assert compat.parse("1.3.1.build4") == (1, 3, 1)
    assert compat.parse("dev") is None
    assert compat.parse("") is None


def test_ranges_first_match_wins():
    assert compat.app_status("1.3.4", RULES) == "incompatible"
    assert compat.app_status("1.3.5", RULES) == "read_only"
    assert compat.app_status("1.3.9.build3", RULES) == "read_only"  # "to" is inclusive
    assert compat.app_status("1.4.0", RULES) == "ok"
    assert compat.app_status("1.4.2", RULES) == "read_only"
    assert compat.app_status("2.0.0", RULES) == "ok"
    assert compat.app_status("dev", RULES) == "ok"
    assert compat.app_status("", RULES) == "incompatible"  # no version = 1.3.0


def test_describe():
    assert compat.describe(RULES, "full") == "1.4.0 or newer"
    assert compat.describe(RULES) == "1.4.2, 1.3.5 to 1.3.9, 1.4.0 or newer"


def test_legacy_apps_still_work_on_1_3_1():
    assert compat.app_status("") == "ok"  # 1.3.0 apps send no version
    assert compat.app_status("1.3.1") == "ok"
    assert compat.app_status("1.2.0") == "incompatible"


def test_guard(monkeypatch):
    monkeypatch.setattr(compat, "APPS", RULES)
    with pytest.raises(HTTPException) as e:
        compat.require_compatible_app(_req("GET"), "", "")
    assert e.value.status_code == 426 and e.value.detail["code"] == "app_incompatible"
    compat.require_compatible_app(_req("GET"), "1.3.5", "")  # reads are fine
    with pytest.raises(HTTPException) as e:
        compat.require_compatible_app(_req("POST"), "1.3.5", "")
    assert e.value.detail["code"] == "app_read_only"
    compat.require_compatible_app(_req("POST"), "", "1.4.0")  # ?app= for media URLs
