"""Place search for the admin route designer: Google Places API (New) Text Search.

    provider = get_places_provider(request)          # app.state.places_provider, built lazily
    places = await provider.search(query, bias=(lat, lng, radius_m))   # raises PlacesApiError

Request shape (developers.google.com/maps/documentation/places/web-service/text-search and
.../reference/rest/v1/places/searchText, checked 2026-12-05):

    POST https://places.googleapis.com/v1/places:searchText
    X-Goog-Api-Key: <key>
    X-Goog-FieldMask: places.id,places.displayName,places.formattedAddress,places.location
    {"textQuery": "...", "pageSize": 1..20,
     "locationBias": {"circle": {"center": {"latitude": .., "longitude": ..}, "radius": 0..50000}}}

Response: {"places": [{"id", "displayName": {"text"}, "formattedAddress", "location": {"latitude", "longitude"}}]};
no `places` key means nothing matched. A location named in the query overrides the bias.
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import Protocol

import httpx
from fastapi import Request

from app.config import Settings

FIELD_MASK = "places.id,places.displayName,places.formattedAddress,places.location"

Bias = tuple[float, float, float]  # lat, lng, radius in metres


class PlacesApiError(Exception):
    """The search failed. `reason` is a short code safe for logs."""

    def __init__(self, reason: str, message: str) -> None:
        self.reason = reason
        self.message = message
        super().__init__(message)


@dataclass(frozen=True, slots=True)
class Place:
    place_id: str
    name: str
    address: str | None
    lat: float
    lng: float


class PlacesProvider(Protocol):
    async def search(self, query: str, *, bias: Bias | None) -> list[Place]: ...


def build_request_body(query: str, *, page_size: int, bias: Bias | None) -> dict:
    body: dict = {"textQuery": query, "pageSize": page_size}
    if bias is not None:
        lat, lng, radius = bias
        body["locationBias"] = {"circle": {"center": {"latitude": lat, "longitude": lng}, "radius": radius}}
    return body


def _place(raw: dict) -> Place | None:
    location = raw.get("location") or {}
    lat, lng = location.get("latitude"), location.get("longitude")
    if raw.get("id") is None or lat is None or lng is None:
        return None
    name = (raw.get("displayName") or {}).get("text") or raw.get("formattedAddress") or "Unnamed place"
    return Place(place_id=raw["id"], name=name, address=raw.get("formattedAddress"), lat=float(lat), lng=float(lng))


class GooglePlacesClient:
    def __init__(self, api_key: str | None, *, url: str, timeout_s: float, page_size: int,
                 transport: httpx.AsyncBaseTransport | None = None) -> None:
        self._api_key = api_key
        self._url = url
        self._timeout_s = timeout_s
        self._page_size = page_size
        self._transport = transport

    async def search(self, query: str, *, bias: Bias | None) -> list[Place]:
        if not self._api_key:
            raise PlacesApiError("not_configured", "GOOGLE_PLACES_KEY / GOOGLE_DIRECTIONS_KEY is not configured")
        headers = {"X-Goog-Api-Key": self._api_key, "X-Goog-FieldMask": FIELD_MASK}
        body = build_request_body(query, page_size=self._page_size, bias=bias)
        try:
            async with httpx.AsyncClient(timeout=self._timeout_s, transport=self._transport) as client:
                resp = await client.post(self._url, json=body, headers=headers)
        except httpx.TimeoutException as exc:
            raise PlacesApiError("timeout", "Places API timed out") from exc
        except httpx.HTTPError as exc:
            raise PlacesApiError("network", f"Places API unreachable ({type(exc).__name__})") from exc
        if resp.status_code != 200:
            try:
                detail = resp.json().get("error", {}).get("message")
            except ValueError:
                detail = None
            detail = str(detail or resp.reason_phrase or "error")[:300]
            raise PlacesApiError(f"http_{resp.status_code}", f"Places API error (HTTP {resp.status_code}): {detail}")
        try:
            raw_places = resp.json().get("places") or []
        except ValueError as exc:
            raise PlacesApiError("bad_response", "Places API returned invalid JSON") from exc
        return [p for p in map(_place, raw_places) if p is not None]


class FakePlacesProvider:
    """Test double: returns `places`, or raises `fail` while it is set."""

    def __init__(self, places: list[Place] | None = None, fail: PlacesApiError | None = None) -> None:
        self.places = places or []
        self.fail = fail
        self.calls: list[tuple[str, Bias | None]] = []

    async def search(self, query: str, *, bias: Bias | None) -> list[Place]:
        self.calls.append((query, bias))
        if self.fail is not None:
            raise self.fail
        return list(self.places)


def build_places_provider(config: Settings) -> GooglePlacesClient:
    return GooglePlacesClient(config.google_places_key or config.google_directions_key, url=config.places_api_url,
                              timeout_s=config.places_api_timeout_s, page_size=config.places_page_size)


def get_places_provider(request: Request) -> PlacesProvider:
    provider = getattr(request.app.state, "places_provider", None)
    if provider is None:
        provider = build_places_provider(request.app.state.config)
        request.app.state.places_provider = provider
    return provider
