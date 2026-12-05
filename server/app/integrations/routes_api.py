"""Route polylines from the Google Routes API `computeRoutes` (ADR-8, not legacy Directions).

    provider = get_route_provider(request)                  # app.state.route_provider, built lazily
    route = await provider.compute_route([(lat, lng), ...])  # stops in order; raises RoutesApiError

Request shape (developers.google.com/maps/documentation/routes/compute_route_directions and
.../reference/rest/v2/TopLevel/computeRoutes, checked 2026-11-08):

    POST https://routes.googleapis.com/directions/v2:computeRoutes
    X-Goog-Api-Key: <key>
    X-Goog-FieldMask: routes.polyline.encodedPolyline,routes.distanceMeters
    {"origin": Waypoint, "destination": Waypoint, "intermediates": [Waypoint, ...],   # <= 25
     "travelMode": "DRIVE", "routingPreference": "TRAFFIC_UNAWARE", ...}
    Waypoint = {"location": {"latLng": {"latitude": .., "longitude": ..}}}

Response: {"routes": [{"distanceMeters": 772, "polyline": {"encodedPolyline": "..."}}]}; an
empty or missing `routes` array means no route could be found.

Route suggestions (admin route search) use the same call with `computeAlternativeRoutes: true` and
SUGGEST_FIELD_MASK. Google returns up to three alternatives besides the default route, but none
when the request has intermediates (developers.google.com/maps/documentation/routes/alternative-routes,
checked 2026-12-05). `duration` is a string such as "5309s".
"""

from __future__ import annotations

from collections.abc import Sequence
from dataclasses import dataclass
from typing import Protocol

import httpx
from fastapi import Request

from app.config import Settings
from app.modules.routes.geo import encode_polyline

FIELD_MASK = "routes.polyline.encodedPolyline,routes.distanceMeters"
SUGGEST_FIELD_MASK = (
    "routes.polyline.encodedPolyline,routes.distanceMeters,routes.duration,routes.description,routes.routeLabels"
)

LatLng = tuple[float, float]


class RoutesApiError(Exception):
    """The route could not be generated. `reason` is a short code safe for the audit log."""

    def __init__(self, reason: str, message: str) -> None:
        self.reason = reason
        self.message = message
        super().__init__(message)


@dataclass(frozen=True, slots=True)
class ComputedRoute:
    encoded_polyline: str
    distance_m: float | None


@dataclass(frozen=True, slots=True)
class SuggestedRoute:
    encoded_polyline: str
    distance_m: float | None
    duration_s: int | None
    description: str | None


class RouteProvider(Protocol):
    async def compute_route(self, stops: Sequence[LatLng]) -> ComputedRoute: ...

    async def suggest_routes(self, points: Sequence[LatLng]) -> list[SuggestedRoute]: ...


def _waypoint(point: LatLng) -> dict:
    return {"location": {"latLng": {"latitude": point[0], "longitude": point[1]}}}


def build_request_body(stops: Sequence[LatLng], *, alternatives: bool = False) -> dict:
    body: dict = {
        "origin": _waypoint(stops[0]),
        "destination": _waypoint(stops[-1]),
        "travelMode": "DRIVE",
        "routingPreference": "TRAFFIC_UNAWARE",
        "polylineQuality": "HIGH_QUALITY",
        "polylineEncoding": "ENCODED_POLYLINE",
        "computeAlternativeRoutes": alternatives,
        "units": "METRIC",
    }
    if len(stops) > 2:
        body["intermediates"] = [_waypoint(p) for p in stops[1:-1]]
    return body


def _google_error_message(resp: httpx.Response) -> str:
    try:
        message = resp.json().get("error", {}).get("message")
    except ValueError:
        message = None
    return str(message or resp.reason_phrase or "error")[:300]


def _parse_duration(value: object) -> int | None:
    """Routes API durations are strings such as "165s" (protobuf Duration JSON)."""
    if not isinstance(value, str) or not value.endswith("s"):
        return None
    try:
        return round(float(value[:-1]))
    except ValueError:
        return None


class GoogleRoutesClient:
    def __init__(self, api_key: str | None, *, url: str, timeout_s: float, max_intermediates: int = 25,
                 transport: httpx.AsyncBaseTransport | None = None) -> None:
        self._api_key = api_key
        self._url = url
        self._timeout_s = timeout_s
        self._max_intermediates = max_intermediates
        self._transport = transport

    def _check(self, points: Sequence[LatLng]) -> None:
        if len(points) < 2:
            raise RoutesApiError("too_few_stops", "A route needs at least 2 stops")
        if len(points) - 2 > self._max_intermediates:
            raise RoutesApiError("too_many_stops", f"A route can have at most {self._max_intermediates + 2} stops")
        if not self._api_key:
            raise RoutesApiError("not_configured", "GOOGLE_DIRECTIONS_KEY is not configured on the server")

    async def _routes(self, body: dict, field_mask: str) -> list[dict]:
        """POST computeRoutes; the non-empty `routes` array, or RoutesApiError."""
        headers = {"X-Goog-Api-Key": self._api_key or "", "X-Goog-FieldMask": field_mask}
        try:
            async with httpx.AsyncClient(timeout=self._timeout_s, transport=self._transport) as client:
                resp = await client.post(self._url, json=body, headers=headers)
        except httpx.TimeoutException as exc:
            raise RoutesApiError("timeout", "Routes API timed out") from exc
        except httpx.HTTPError as exc:
            raise RoutesApiError("network", f"Routes API unreachable ({type(exc).__name__})") from exc
        if resp.status_code != 200:
            raise RoutesApiError(f"http_{resp.status_code}",
                                 f"Routes API error (HTTP {resp.status_code}): {_google_error_message(resp)}")
        try:
            routes = resp.json().get("routes") or []
        except ValueError as exc:
            raise RoutesApiError("bad_response", "Routes API returned invalid JSON") from exc
        if not routes:
            raise RoutesApiError("no_route", "No drivable route found between the stops")
        return routes

    async def compute_route(self, stops: Sequence[LatLng]) -> ComputedRoute:
        self._check(stops)
        routes = await self._routes(build_request_body(stops), FIELD_MASK)
        encoded = (routes[0].get("polyline") or {}).get("encodedPolyline")
        if not encoded:
            raise RoutesApiError("bad_response", "Routes API response has no polyline")
        distance = routes[0].get("distanceMeters")
        return ComputedRoute(encoded_polyline=encoded, distance_m=float(distance) if distance is not None else None)

    async def suggest_routes(self, points: Sequence[LatLng]) -> list[SuggestedRoute]:
        """The default route plus Google's alternatives (none when `points` has intermediates)."""
        self._check(points)
        routes = await self._routes(build_request_body(points, alternatives=True), SUGGEST_FIELD_MASK)
        suggestions = []
        for route in routes:
            encoded = (route.get("polyline") or {}).get("encodedPolyline")
            if not encoded:
                continue
            distance = route.get("distanceMeters")
            suggestions.append(SuggestedRoute(
                encoded_polyline=encoded,
                distance_m=float(distance) if distance is not None else None,
                duration_s=_parse_duration(route.get("duration")),
                description=route.get("description") or None,
            ))
        if not suggestions:
            raise RoutesApiError("bad_response", "Routes API response has no polyline")
        return suggestions


class FakeRouteProvider:
    """Test double: a straight line through the stops, or `RoutesApiError` while `fail` is set."""

    def __init__(self, fail: RoutesApiError | None = None) -> None:
        self.fail = fail
        self.calls: list[list[LatLng]] = []
        self.suggest_calls: list[list[LatLng]] = []

    async def compute_route(self, stops: Sequence[LatLng]) -> ComputedRoute:
        self.calls.append(list(stops))
        if self.fail is not None:
            raise self.fail
        return ComputedRoute(encoded_polyline=encode_polyline(stops), distance_m=None)

    async def suggest_routes(self, points: Sequence[LatLng]) -> list[SuggestedRoute]:
        """The straight line through `points`, plus (without intermediates) a dog-leg alternative."""
        self.suggest_calls.append(list(points))
        if self.fail is not None:
            raise self.fail
        direct = SuggestedRoute(encode_polyline(points), None, None, "Direct")
        if len(points) > 2:
            return [direct]
        corner = (points[0][0], points[1][1])
        detour = SuggestedRoute(encode_polyline([points[0], corner, points[1]]), None, None, "Detour")
        return [direct, detour]


def build_route_provider(config: Settings) -> GoogleRoutesClient:
    return GoogleRoutesClient(config.google_directions_key, url=config.routes_api_url,
                              timeout_s=config.routes_api_timeout_s,
                              max_intermediates=config.routes_api_max_intermediates)


def get_route_provider(request: Request) -> RouteProvider:
    provider = getattr(request.app.state, "route_provider", None)
    if provider is None:
        provider = build_route_provider(request.app.state.config)
        request.app.state.route_provider = provider
    return provider
