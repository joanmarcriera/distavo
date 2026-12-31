#!/usr/bin/env python3
"""Create the one-time unlock in App Store Connect from apple/metadata/unlock.json (docs/unlock-design.md).

Usage:
  scripts/setup-unlock-purchase.py          dry run: only reads, prints what it would change
  scripts/setup-unlock-purchase.py --go     creates or completes the purchase

It writes the product, its names and descriptions, its price, the countries and the review screenshot
(apple/metadata/unlock-review.png). Nothing goes on sale: Apple reviews the first purchase of an app together with a
new version, and it is added by hand on that version's page. A product id can never be used again, even after deletion.
Safe to run again: it only fills in what is missing or different. A price that exists is left alone.

Auth: as setup-appstore-listing.py. Deps: PyJWT[crypto], requests.
"""

from __future__ import annotations

import argparse
import hashlib
import importlib.util
import json
import sys
from pathlib import Path

import requests

ROOT = Path(__file__).resolve().parents[1]
_spec = importlib.util.spec_from_file_location("listing", ROOT / "scripts" / "setup-appstore-listing.py")
_listing = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(_listing)
SubmitError = _listing.SubmitError

SPEC = ROOT / "apple" / "metadata" / "unlock.json"
SCREENSHOT = ROOT / "apple" / "metadata" / "unlock-review.png"
MAX_NAME, MAX_DESCRIPTION = 30, 45


def load_spec() -> dict:
    spec = json.loads(SPEC.read_text(encoding="utf-8"))
    for locale, text in spec["localizations"].items():
        if not 2 <= len(text["name"]) <= MAX_NAME or not 0 < len(text["description"]) <= MAX_DESCRIPTION:
            raise SubmitError(f"{locale}: name 2 to {MAX_NAME} characters, description 1 to {MAX_DESCRIPTION}")
    return spec


def rel(kind: str, id_: str) -> dict:
    return {"data": {"type": kind, "id": id_}}


def ensure_product(client, app_id: str, spec: dict) -> str | None:
    attributes = {"name": spec["referenceName"], "reviewNote": spec["reviewNote"], "familySharable": spec["familySharable"]}
    found = [p for p in client.get(f"/v1/apps/{app_id}/inAppPurchasesV2", params={"limit": "200"})["data"]
             if p["attributes"]["productId"] == spec["productId"]]
    if found:
        product = found[0]
        print(f"purchase {spec['productId']}: exists (state {product['attributes'].get('state')})")
        _listing.patch_missing(client, "inAppPurchases", "/v2/inAppPurchases", product["id"],
                               product["attributes"], attributes, "purchase")
        return product["id"]
    created = client.mutate(
        "POST", "/v2/inAppPurchases",
        {"data": {"type": "inAppPurchases",
                  "attributes": {**attributes, "productId": spec["productId"], "inAppPurchaseType": spec["type"]},
                  "relationships": {"app": rel("apps", app_id)}}},
        f"create the purchase {spec['productId']}")
    return created["data"]["id"] if created else None


def ensure_texts(client, product: str, spec: dict) -> None:
    have = {t["attributes"]["locale"]: t for t in client.get(
        f"/v2/inAppPurchases/{product}/inAppPurchaseLocalizations", params={"limit": "200"})["data"]}
    for locale, text in spec["localizations"].items():
        if locale in have:
            _listing.patch_missing(client, "inAppPurchaseLocalizations", "/v1/inAppPurchaseLocalizations",
                                   have[locale]["id"], have[locale]["attributes"], text, f"text {locale}")
        else:
            client.mutate("POST", "/v1/inAppPurchaseLocalizations",
                          {"data": {"type": "inAppPurchaseLocalizations", "attributes": {"locale": locale, **text},
                                    "relationships": {"inAppPurchaseV2": rel("inAppPurchases", product)}}},
                          f"add text {locale}: {text['name']} / {text['description']}")


def ensure_price(client, product: str, usd: str) -> None:
    try:
        if client.get(f"/v2/inAppPurchases/{product}/iapPriceSchedule").get("data"):
            print("price: a price schedule exists, left alone")
            return
    except SubmitError as error:   # none yet: Apple answers 404
        if "404" not in str(error):
            raise
    points = client.get(f"/v2/inAppPurchases/{product}/pricePoints",
                        params={"filter[territory]": "USA", "limit": "8000"})["data"]
    point = next((p for p in points if float(p["attributes"]["customerPrice"]) == float(usd)), None)
    if point is None:
        raise SubmitError(f"Apple has no price point of USD {usd}")
    client.mutate(
        "POST", "/v1/inAppPurchasePriceSchedules",
        {"data": {"type": "inAppPurchasePriceSchedules", "relationships": {
            "inAppPurchase": rel("inAppPurchases", product), "baseTerritory": rel("territories", "USA"),
            "manualPrices": {"data": [{"type": "inAppPurchasePrices", "id": "${price}"}]}}},
         "included": [{"type": "inAppPurchasePrices", "id": "${price}", "attributes": {"startDate": None},
                       "relationships": {"inAppPurchaseV2": rel("inAppPurchases", product),
                                         "inAppPurchasePricePoint": rel("inAppPurchasePricePoints", point["id"])}}]},
        f"set the price to USD {usd}; Apple works out the other countries")


def ensure_countries(client, product: str) -> None:
    try:
        if client.get(f"/v2/inAppPurchases/{product}/inAppPurchaseAvailability").get("data"):
            print("countries: already set, left alone")
            return
    except SubmitError as error:
        if "404" not in str(error):
            raise
    territories = client.get("/v1/territories", params={"limit": "200"})["data"]
    client.mutate(
        "POST", "/v1/inAppPurchaseAvailabilities",
        {"data": {"type": "inAppPurchaseAvailabilities", "attributes": {"availableInNewTerritories": True},
                  "relationships": {"inAppPurchase": rel("inAppPurchases", product),
                                    "availableTerritories": {"data": [{"type": "territories", "id": t["id"]}
                                                                      for t in territories]}}}},
        f"offer it in {len(territories)} countries")


def ensure_screenshot(client, product: str) -> None:
    if not SCREENSHOT.exists():
        print(f"WARNING: no {SCREENSHOT.relative_to(ROOT)}; Apple needs a review screenshot")
        return
    try:
        if client.get(f"/v2/inAppPurchases/{product}/appStoreReviewScreenshot").get("data"):
            print("review screenshot: already uploaded")
            return
    except SubmitError as error:
        if "404" not in str(error):
            raise
    data = SCREENSHOT.read_bytes()
    reserved = client.mutate(
        "POST", "/v1/inAppPurchaseAppStoreReviewScreenshots",
        {"data": {"type": "inAppPurchaseAppStoreReviewScreenshots",
                  "attributes": {"fileName": SCREENSHOT.name, "fileSize": len(data)},
                  "relationships": {"inAppPurchaseV2": rel("inAppPurchases", product)}}},
        "upload the review screenshot")
    if reserved is None:
        return
    shot = reserved["data"]
    for op in shot["attributes"]["uploadOperations"]:
        requests.request(op["method"], op["url"], data=data[op["offset"]:op["offset"] + op["length"]],
                         headers={h["name"]: h["value"] for h in op.get("requestHeaders", [])},
                         timeout=120).raise_for_status()
    client.mutate("PATCH", f"/v1/inAppPurchaseAppStoreReviewScreenshots/{shot['id']}",
                  {"data": {"type": "inAppPurchaseAppStoreReviewScreenshots", "id": shot["id"],
                            "attributes": {"uploaded": True, "sourceFileChecksum": hashlib.md5(data).hexdigest()}}},
                  "confirm the review screenshot")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--go", action="store_true", help="make the changes (default: dry run)")
    args = parser.parse_args()
    spec = load_spec()
    client = _listing.AscClient(*_listing.load_auth(), not args.go)
    app_id = _listing._submit.resolve_app(client)
    product = ensure_product(client, app_id, spec)
    if product is None:
        print(f"DRY RUN: then {len(spec['localizations'])} texts, USD {spec['priceUSD']}, all countries and the screenshot "
              f"({'ready' if SCREENSHOT.exists() else 'MISSING'})")
        return 0
    ensure_texts(client, product, spec)
    ensure_price(client, product, spec["priceUSD"])
    ensure_countries(client, product)
    ensure_screenshot(client, product)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except SubmitError as error:
        print(f"ERROR: {error}", file=sys.stderr)
        sys.exit(1)
