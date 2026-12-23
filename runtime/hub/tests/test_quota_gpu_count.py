# Copyright (C) 2025 Advanced Micro Devices, Inc. All rights reserved.
# SPDX-License-Identifier: MIT

import sys
import types
from datetime import datetime, timedelta
from pathlib import Path
from unittest.mock import Mock, patch

import pytest
from sqlalchemy import create_engine, inspect, text
from sqlalchemy.orm import sessionmaker

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
if "core" not in sys.modules:
    core = types.ModuleType("core")
    core.__path__ = [str(Path(__file__).resolve().parents[1] / "core")]
    sys.modules["core"] = core

from core import database, metrics

with (
    patch.object(metrics, "quota_deducted_total", Mock(), create=True),
    patch.object(metrics, "quota_denied_total", Mock(), create=True),
):
    from core.quota.manager import QuotaManager
from core.quota.orm import UsageSession


@pytest.fixture
def quota_db(monkeypatch):
    engine = create_engine("sqlite:///:memory:")
    database.Base.metadata.create_all(engine)
    monkeypatch.setattr(database, "_engine", engine)
    monkeypatch.setattr(database, "_SessionFactory", sessionmaker(bind=engine))
    monkeypatch.setattr(QuotaManager, "_instance", None)
    yield engine
    engine.dispose()


def test_gpu_count_scales_admission_cost(quota_db):
    manager = QuotaManager()
    manager.ensure_user_quota("student", 300)
    allowed, _, cost = manager.can_start_container("student", "r9700", 20, {"r9700": 4}, gpu_count=1)
    assert allowed and cost == 80
    allowed, _, cost = manager.can_start_container("student", "r9700", 20, {"r9700": 4}, gpu_count=4)
    assert not allowed and cost == 320


def test_gpu_count_survives_manager_restart_and_is_charged_once(quota_db, monkeypatch):
    manager = QuotaManager()
    manager.ensure_user_quota("student", 1000)
    session_id = manager.start_usage_session("student", "code-gpu", "r9700", gpu_count=4)
    with database.session_scope() as session:
        usage = session.get(UsageSession, session_id)
        assert usage.gpu_count == 4
        usage.start_time = datetime.now() - timedelta(minutes=3)
    monkeypatch.setattr(QuotaManager, "_instance", None)
    recovered = QuotaManager()
    active = recovered.get_active_session("student")
    assert active["session_id"] == session_id
    assert recovered.end_usage_session(session_id, {"r9700": 4}) == (3, 48)
    assert recovered.get_balance("student") == 952
    assert recovered.end_usage_session(session_id, {"r9700": 4}) == (0, 0)


def test_existing_usage_sessions_migrate_to_one_gpu(quota_db):
    with quota_db.begin() as conn:
        conn.execute(text("ALTER TABLE quota_usage_sessions DROP COLUMN gpu_count"))
        conn.execute(
            text(
                "INSERT INTO quota_usage_sessions (username, resource_type, accelerator_type, start_time, status) "
                "VALUES ('student', 'code-gpu', 'r9700', CURRENT_TIMESTAMP, 'active')"
            )
        )
    QuotaManager()
    assert "gpu_count" in {col["name"] for col in inspect(quota_db).get_columns("quota_usage_sessions")}
    with database.session_scope() as session:
        assert session.query(UsageSession).one().gpu_count == 1
