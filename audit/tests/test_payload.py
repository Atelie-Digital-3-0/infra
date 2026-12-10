from datetime import UTC, datetime
from uuid import UUID

import pytest
from pydantic import ValidationError

from src.infra.messaging.events.payload import AuditLogPayload


def test_parses_event_contract() -> None:
    payload = AuditLogPayload.model_validate(
        {
            'log_id': 'event-1',
            'timestamp': '2026-01-01T12:00:00Z',
            'microservice': 'atelie-core',
            'actor': {'user_id': 'user-1'},
            'action': 'UPDATE',
            'resource': 'products',
            'resource_id': 'f7a90ae3-bbea-45c8-99c5-4b1bd4eb87bc',
            'changes': {'name': {'oldValue': 'a', 'newValue': 'b'}},
            'reason': 'product updated',
        }
    )

    assert payload.timestamp == datetime(2026, 1, 1, 12, tzinfo=UTC)
    assert payload.resource_id == UUID('f7a90ae3-bbea-45c8-99c5-4b1bd4eb87bc')
    assert payload.actor.user_id == 'user-1'


def test_rejects_invalid_resource_id() -> None:
    with pytest.raises(ValidationError):
        AuditLogPayload.model_validate(
            {
                'log_id': 'event-1',
                'timestamp': '2026-01-01T12:00:00Z',
                'microservice': 'atelie-core',
                'actor': {'user_id': 'user-1'},
                'action': 'UPDATE',
                'resource': 'products',
                'resource_id': 'invalid',
                'changes': {},
                'reason': 'product updated',
            }
        )
