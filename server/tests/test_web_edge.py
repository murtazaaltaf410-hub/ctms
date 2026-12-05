"""Browser-origin and CORS edge hardening."""

from __future__ import annotations

import httpx

from app.live.ws import live_ws, origin_allowed
from app.main import create_app
from tests.conftest import make_config
from tests.tracking_support import FakeWS


async def test_cors_exact_origin_and_header_allow_lists():
    allowed_origins = ["https://ctms.example", "https://admin.ctms.example"]
    app = create_app(make_config(cors_origins=allowed_origins))
    async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://test") as client:
        for origin in allowed_origins:
            response = await client.options(
                "/api/v1/config",
                headers={
                    "Origin": origin,
                    "Access-Control-Request-Method": "GET",
                    "Access-Control-Request-Headers": "Authorization, Content-Type, X-Client-Version",
                },
            )
            assert response.status_code == 200
            assert response.headers["access-control-allow-origin"] == origin
            assert "access-control-allow-credentials" not in response.headers

        rejected_origin = await client.options(
            "/api/v1/config",
            headers={"Origin": "https://untrusted.example", "Access-Control-Request-Method": "GET"},
        )
        assert rejected_origin.status_code == 400
        assert "access-control-allow-origin" not in rejected_origin.headers

        rejected_header = await client.options(
            "/api/v1/config",
            headers={
                "Origin": allowed_origins[0],
                "Access-Control-Request-Method": "GET",
                "Access-Control-Request-Headers": "X-Untrusted-Header",
            },
        )
        assert rejected_header.status_code == 400


async def test_websocket_rejects_disallowed_browser_origin_before_accept():
    app = create_app(make_config(cors_origins=["https://ctms.example"]))
    ws = FakeWS(app, origin="https://untrusted.example")

    assert not origin_allowed(ws)
    await live_ws(ws)

    assert not ws.accepted
    assert ws.closed == (1008, "ORIGIN_NOT_ALLOWED")


async def test_websocket_accepts_originless_native_client():
    app = create_app(make_config(cors_origins=["https://ctms.example"]))
    ws = FakeWS(app)

    assert origin_allowed(ws)
