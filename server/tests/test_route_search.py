"""Admin route search: Places API (New) text search, Routes API alternatives, and routes that keep
the chosen road (`guide_polyline`, migration 0014) through later stop edits. Google HTTP is mocked."""

# Fixtures imported from tests.admin_helpers are re-bound as test parameters (pytest idiom).
# ruff: noqa: F811

from __future__ import annotations

import json

import httpx
import pytest

from app.integrations.places_api import FIELD_MASK as PLACES_MASK
from app.integrations.places_api import FakePlacesProvider, GooglePlacesClient, Place, PlacesApiError
from app.integrations.routes_api import SUGGEST_FIELD_MASK, GoogleRoutesClient, RoutesApiError
from app.modules.routes.geo import decode_polyline, encode_polyline, haversine_m
from tests.admin_helpers import admin, err, fake_routes  # noqa: F401
from tests.conftest import bearer

PLACES_URL = "https://places.googleapis.com/v1/places:searchText"
ROUTES_URL = "https://routes.googleapis.com/directions/v2:computeRoutes"

# An L-shaped road: east along 34.1260, then north along 74.8400. The straight line A->B cuts the corner.
A, CORNER, B = (34.1260, 74.8350), (34.1260, 74.8400), (34.1310, 74.8400)
GUIDE = encode_polyline([A, CORNER, B])
ON_EAST_LEG = (34.12602, 74.8375)
ON_NORTH_LEG = (34.1285, 74.84002)


def mocked(handler) -> tuple[httpx.MockTransport, list[httpx.Request]]:
    seen: list[httpx.Request] = []

    def record(request: httpx.Request) -> httpx.Response:
        seen.append(request)
        return handler(request)

    return httpx.MockTransport(record), seen


@pytest.fixture
def fake_places(app) -> FakePlacesProvider:
    provider = FakePlacesProvider([Place("p1", "Hazratbal Shrine", "Hazratbal, Srinagar", 34.1279, 74.8417)])
    app.state.places_provider = provider
    return provider


def stop(name: str, point: tuple[float, float]) -> dict:
    return {"name": name, "lat": point[0], "lng": point[1]}


# --- Google clients ----------------------------------------------------------------------------------

async def test_places_client_request_and_parsing():
    reply = {"places": [
        {"id": "ChIJ1", "displayName": {"text": "University of Kashmir", "languageCode": "en"},
         "formattedAddress": "Hazratbal, Srinagar", "location": {"latitude": 34.1287, "longitude": 74.8375}},
        {"id": "ChIJ2", "formattedAddress": "No location"},  # dropped: no coordinates
    ]}
    transport, seen = mocked(lambda r: httpx.Response(200, json=reply))
    client = GooglePlacesClient("places-key", url=PLACES_URL, timeout_s=5, page_size=8, transport=transport)
    places = await client.search("university", bias=(34.1, 74.8, 30000))
    assert places == [Place("ChIJ1", "University of Kashmir", "Hazratbal, Srinagar", 34.1287, 74.8375)]
    (req,) = seen
    assert req.method == "POST" and str(req.url) == PLACES_URL
    assert req.headers["X-Goog-Api-Key"] == "places-key"
    assert req.headers["X-Goog-FieldMask"] == PLACES_MASK
    assert PLACES_MASK == "places.id,places.displayName,places.formattedAddress,places.location"
    assert json.loads(req.content) == {
        "textQuery": "university", "pageSize": 8,
        "locationBias": {"circle": {"center": {"latitude": 34.1, "longitude": 74.8}, "radius": 30000}},
    }


async def test_places_client_empty_and_failures():
    transport, _ = mocked(lambda r: httpx.Response(200, json={}))
    client = GooglePlacesClient("k", url=PLACES_URL, timeout_s=5, page_size=8, transport=transport)
    assert await client.search("nowhere", bias=None) == []

    denied = httpx.Response(403, json={"error": {"message": "Places API (New) has not been used in project"}})
    transport, _ = mocked(lambda r: denied)
    client = GooglePlacesClient("k", url=PLACES_URL, timeout_s=5, page_size=8, transport=transport)
    with pytest.raises(PlacesApiError) as info:
        await client.search("x", bias=None)
    assert info.value.reason == "http_403" and "has not been used" in info.value.message

    transport, seen = mocked(lambda r: httpx.Response(200, json={}))
    client = GooglePlacesClient(None, url=PLACES_URL, timeout_s=5, page_size=8, transport=transport)
    with pytest.raises(PlacesApiError) as info:
        await client.search("x", bias=None)
    assert info.value.reason == "not_configured" and seen == []


async def test_routes_client_suggest_alternatives():
    reply = {"routes": [
        {"distanceMeters": 1200, "duration": "165s", "description": "Hazratbal Rd",
         "routeLabels": ["DEFAULT_ROUTE"], "polyline": {"encodedPolyline": GUIDE}},
        {"distanceMeters": 1500, "duration": "210.4s", "routeLabels": ["DEFAULT_ROUTE_ALTERNATE"],
         "polyline": {"encodedPolyline": encode_polyline([A, B])}},
    ]}
    transport, seen = mocked(lambda r: httpx.Response(200, json=reply))
    client = GoogleRoutesClient("k", url=ROUTES_URL, timeout_s=5, transport=transport)
    routes = await client.suggest_routes([A, B])
    assert [(r.distance_m, r.duration_s, r.description) for r in routes] == [
        (1200, 165, "Hazratbal Rd"), (1500, 210, None)]
    assert routes[0].encoded_polyline == GUIDE
    (req,) = seen
    assert req.headers["X-Goog-FieldMask"] == SUGGEST_FIELD_MASK
    body = json.loads(req.content)
    assert body["computeAlternativeRoutes"] is True and "intermediates" not in body
    assert body["travelMode"] == "DRIVE"


async def test_routes_client_suggest_failures():
    transport, _ = mocked(lambda r: httpx.Response(200, json={"routes": []}))
    client = GoogleRoutesClient("k", url=ROUTES_URL, timeout_s=5, transport=transport)
    with pytest.raises(RoutesApiError) as info:
        await client.suggest_routes([A, B])
    assert info.value.reason == "no_route"
    transport, _ = mocked(lambda r: httpx.Response(200, json={"routes": [{"distanceMeters": 3}]}))
    client = GoogleRoutesClient("k", url=ROUTES_URL, timeout_s=5, transport=transport)
    with pytest.raises(RoutesApiError) as info:
        await client.suggest_routes([A, B])
    assert info.value.reason == "bad_response"


# --- GET /admin/places/search ------------------------------------------------------------------------

async def test_place_search_biased_to_config_then_campus(client, admin, fake_places):
    _, headers = await admin()
    resp = await client.get("/api/v1/admin/places/search", params={"q": " hazratbal "}, headers=headers)
    assert resp.status_code == 200, resp.text
    assert resp.json() == {"items": [{"name": "Hazratbal Shrine", "address": "Hazratbal, Srinagar",
                                      "lat": 34.1279, "lng": 74.8417, "place_id": "p1"}]}
    assert fake_places.calls == [("hazratbal", (34.1287, 74.8375, 30000))]

    put = await client.put("/api/v1/admin/settings", json={"campus_lat": 34.2, "campus_lng": 74.9}, headers=headers)
    assert put.status_code == 200, put.text
    await client.get("/api/v1/admin/places/search", params={"q": "gate"}, headers=headers)
    assert fake_places.calls[-1] == ("gate", (34.2, 74.9, 30000))


async def test_place_search_validation_role_and_upstream_error(client, admin, fake_places, google_login):
    _, headers = await admin()
    resp = await client.get("/api/v1/admin/places/search", params={"q": "x"}, headers=headers)
    assert resp.status_code == 400 and err(resp) == "VALIDATION_ERROR"

    student = await google_login("student-sub-1", "student1@uok.edu.in", "Student")
    resp = await client.get("/api/v1/admin/places/search", params={"q": "gate"},
                            headers=bearer(student["access_token"]))
    assert resp.status_code == 403 and err(resp) == "FORBIDDEN_ROLE"

    fake_places.fail = PlacesApiError("http_403", "Places API error (HTTP 403): API key not valid")
    resp = await client.get("/api/v1/admin/places/search", params={"q": "gate"}, headers=headers)
    assert resp.status_code == 422
    assert resp.json()["error"] == {"code": "POLYLINE_FAILED",
                                    "message": "Places API error (HTTP 403): API key not valid"}


@pytest.mark.parametrize("config_overrides", [{"rate_admin_maps_per_user": 2}])
async def test_place_search_and_suggest_share_a_rate_limit(client, admin, fake_places, fake_routes):
    _, headers = await admin()
    for _ in range(2):
        assert (await client.get("/api/v1/admin/places/search", params={"q": "gate"},
                                 headers=headers)).status_code == 200
    resp = await client.post("/api/v1/admin/routes/suggest", headers=headers,
                             json={"origin": {"lat": A[0], "lng": A[1]}, "destination": {"lat": B[0], "lng": B[1]}})
    assert resp.status_code == 429 and err(resp) == "RATE_LIMITED" and int(resp.headers["Retry-After"]) >= 1


# --- POST /admin/routes/suggest ----------------------------------------------------------------------

async def test_suggest_returns_alternatives(client, admin, fake_routes):
    _, headers = await admin()
    body = {"origin": {"lat": A[0], "lng": A[1]}, "destination": {"lat": B[0], "lng": B[1]}}
    resp = await client.post("/api/v1/admin/routes/suggest", json=body, headers=headers)
    assert resp.status_code == 200, resp.text
    items = resp.json()["items"]
    assert [i["description"] for i in items] == ["Direct", "Detour"]
    assert set(items[0]) == {"polyline", "distance_m", "duration_s", "description"}
    assert fake_routes.suggest_calls == [[A, B]] and fake_routes.calls == []

    body["intermediates"] = [{"lat": CORNER[0], "lng": CORNER[1]}]
    resp = await client.post("/api/v1/admin/routes/suggest", json=body, headers=headers)
    assert len(resp.json()["items"]) == 1 and fake_routes.suggest_calls[-1] == [A, CORNER, B]


async def test_suggest_validation_and_failure(client, admin, fake_routes):
    _, headers = await admin()
    body = {"origin": {"lat": 95, "lng": A[1]}, "destination": {"lat": B[0], "lng": B[1]}}
    resp = await client.post("/api/v1/admin/routes/suggest", json=body, headers=headers)
    assert resp.status_code == 400 and err(resp) == "VALIDATION_ERROR"

    body = {"origin": {"lat": A[0], "lng": A[1]}, "destination": {"lat": B[0], "lng": B[1]},
            "intermediates": [{"lat": A[0], "lng": A[1]}] * 26}
    resp = await client.post("/api/v1/admin/routes/suggest", json=body, headers=headers)
    assert resp.status_code == 400 and "intermediates" in resp.json()["error"]["message"]

    fake_routes.fail = RoutesApiError("no_route", "No drivable route found between the stops")
    body.pop("intermediates")
    resp = await client.post("/api/v1/admin/routes/suggest", json=body, headers=headers)
    assert resp.status_code == 422 and err(resp) == "POLYLINE_FAILED"


# --- Creating a route from a suggestion --------------------------------------------------------------

def assert_on_guide(encoded: str) -> None:
    """The stored polyline turns the corner instead of cutting straight across."""
    points = decode_polyline(encoded)
    assert min(haversine_m(p, CORNER) for p in points) < 1


async def test_guided_route_keeps_the_chosen_road_through_stop_edits(client, admin, fake_routes, con):
    _, headers = await admin()
    resp = await client.post("/api/v1/admin/routes", headers=headers, json={
        "name": "Guided", "stops": [stop("Start", A), stop("Mid", ON_EAST_LEG), stop("End", B)],
        "guide_polyline": GUIDE})
    assert resp.status_code == 201, resp.text
    route = resp.json()
    assert route["status"] == "active" and fake_routes.calls == []  # Google not called: the guide is used
    assert_on_guide(route["polyline"])
    assert route["length_m"] == pytest.approx(haversine_m(A, CORNER) + haversine_m(CORNER, B), rel=0.01)
    along = [s["dist_along_m"] for s in route["stops"]]
    assert along[0] == 0 and along == sorted(along) and along[-1] == route["length_m"]

    # Adding a stop on the road keeps the road (still no Google call).
    resp = await client.post(f"/api/v1/admin/routes/{route['id']}/stops", headers=headers,
                             json=stop("North", ON_NORTH_LEG) | {"sequence": 3})
    assert resp.status_code == 201, resp.text
    assert fake_routes.calls == [] and [s["name"] for s in resp.json()["stops"]] == ["Start", "Mid", "North", "End"]
    assert_on_guide(resp.json()["polyline"])

    # Removing the first stop cuts the road at the new first stop.
    first = resp.json()["stops"][0]["id"]
    resp = await client.patch(f"/api/v1/admin/stops/{first}", headers=headers, json={"active": False})
    assert resp.status_code == 200 and fake_routes.calls == []
    assert decode_polyline(resp.json()["polyline"])[0] == pytest.approx(ON_EAST_LEG, abs=1e-4)
    audit = await con.fetchval(
        "select meta from public.audit_log where action = 'route.polyline_generated' order by created_at desc limit 1")
    assert audit["source"] == "guide"

    # Moving a stop off the road routes through the stops (Google) and drops the guide.
    mid = resp.json()["stops"][0]["id"]
    resp = await client.patch(f"/api/v1/admin/stops/{mid}", headers=headers, json={"lat": 34.1300, "lng": 74.8360})
    assert resp.status_code == 200, resp.text
    assert len(fake_routes.calls) == 1
    assert await con.fetchval("select guide_polyline from public.routes where id = $1", route["id"]) is None


async def test_guided_create_with_stops_off_the_road_routes_through_stops(client, admin, fake_routes, con):
    _, headers = await admin()
    resp = await client.post("/api/v1/admin/routes", headers=headers, json={
        "name": "Off", "stops": [stop("Start", A), stop("Far", (34.1300, 74.8360)), stop("End", B)],
        "guide_polyline": GUIDE})
    assert resp.status_code == 201, resp.text
    assert len(fake_routes.calls) == 1
    assert await con.fetchval("select guide_polyline from public.routes where id = $1", resp.json()["id"]) is None


async def test_guided_create_rejects_bad_polyline(client, admin, fake_routes):
    _, headers = await admin()
    resp = await client.post("/api/v1/admin/routes", headers=headers, json={
        "name": "Bad", "stops": [stop("Start", A), stop("End", B)], "guide_polyline": "_p~iF~ps|U_"})
    assert resp.status_code == 400 and err(resp) == "VALIDATION_ERROR"
    assert "guide_polyline" in resp.json()["error"]["message"]
