import json
import os
import time
from urllib.error import HTTPError, URLError
from urllib.parse import quote
from urllib.request import Request, urlopen


api = os.environ.get('RABBITMQ_MANAGEMENT_URL', 'http://rabbitmq:15672/api')
admin = os.environ['RABBITMQ_USERNAME']
admin_password = os.environ['RABBITMQ_PASSWORD']


def request(path: str, method: str = 'GET', payload: dict | None = None) -> int:
    body = json.dumps(payload).encode() if payload is not None else None
    req = Request(f'{api}{path}', data=body, method=method)
    req.add_header('Content-Type', 'application/json')
    auth = (f'{admin}:{admin_password}').encode()
    import base64

    req.add_header('Authorization', f'Basic {base64.b64encode(auth).decode()}')
    with urlopen(req, timeout=3) as response:
        return response.status


def ensure_user(username: str, password: str, vhost: str) -> None:
    encoded = quote(username, safe='')
    for attempt in range(30):
        try:
            try:
                request(f'/users/{encoded}')
                exists = True
            except HTTPError as error:
                if error.code != 404:
                    raise
                exists = False
            if not exists:
                request(f'/users/{encoded}', 'PUT', {'password': password, 'tags': ''})
            request(
                f'/permissions/{quote(vhost, safe="")}/{encoded}',
                'PUT',
                {'configure': '.*', 'write': '.*', 'read': '.*'},
            )
            return
        except (HTTPError, URLError, TimeoutError):
            if attempt == 29:
                raise
            time.sleep(2)


ensure_user(
    os.environ['AUDIT_RABBITMQ_USERNAME'],
    os.environ['AUDIT_RABBITMQ_PASSWORD'],
    os.environ.get('RABBITMQ_VHOST', '/'),
)
