#!/usr/bin/env python3
"""Repeatable HTTP guide acceptance against an isolated, fixed synthetic catalog."""
import argparse
import getpass
import http.client
import json
import ssl
import sys
import time
from urllib.parse import urlsplit

# case: (query, category, budget, cheapest, top name contains one of,
#        every name contains one of, max price in cents, must be empty)
CASES = {
    "mouse-library": ("100元以内适合图书馆用的鼠标", "", "", False,
                      ("鼠标",), ("鼠标",), 10000, False),
    "mouse-sort": ("100元以内的静音鼠标", "", "", True,
                   ("鼠标",), ("鼠标",), 10000, False),
    "manual": ("操作手册", "", "", False,
               ("手册", "口袋书", "教程", "指南", "说明书"),
               ("手册", "口袋书", "教程", "指南", "说明书"), None, False),
    "water-bottle": ("骑行用的水壶", "", "100", False, ("水壶",), ("水壶",), 10000, False),
    "budget-only": ("100元以下的商品", "", "", True, (), (), 10000, False),
    "exact-category": ("", "图书阅读", "60", True, (), (), 6000, False),
    "no-eligible-stock": ("鼠标", "", "1", False, (), (), 100, True),
    "unknown-product": ("潜水减压舱", "", "", False, (), (), None, True),
}


def validate(case, payload):
    _, category, _, cheapest, top, each, budget, empty = case
    mode, products = payload.get("mode"), payload.get("products")
    if mode not in ("rules", "semantic") or not isinstance(products, list):
        raise ValueError("unexpected guide response")
    if not products:
        if not empty:
            raise ValueError("expected at least one eligible item")
        return mode, 0
    if empty:
        raise ValueError("expected no result")
    ids = set()
    prior_price = -1
    for i, row in enumerate(products):
        cost, name = row["price_cents"], row["name"]
        if row["id"] in ids or row["stock"] < 1 or row["status"] != "listed":
            raise ValueError("duplicate or ineligible item")
        ids.add(row["id"])
        if (category and row["category"] != category) or (budget is not None and cost > budget):
            raise ValueError("violated category or budget")
        if cheapest and cost < prior_price:
            raise ValueError("price order not ascending")
        prior_price = cost
        if i == 0 and top and not any(s in name for s in top):
            raise ValueError("top result is irrelevant")
        if each and not any(s in name for s in each):
            raise ValueError("contains an irrelevant result")
    return mode, len(products)


def self_test():
    mouse = dict(id=1, name="静音无线鼠标", price_cents=5900, stock=9,
                 status="listed", category="数码配件")
    towel = dict(id=2, name="快干运动毛巾", price_cents=3200, stock=9,
                 status="listed", category="运动户外")
    assert validate(CASES["mouse-library"], dict(mode="semantic", products=[mouse])) == ("semantic", 1)
    assert validate(CASES["unknown-product"], dict(mode="rules", products=[])) == ("rules", 0)
    try:
        book = dict(towel, id=3, name="Docker部署手册", category="图书阅读")
        validate(CASES["manual"], dict(mode="semantic", products=[book, towel]))
    except ValueError as e:
        assert str(e) == "contains an irrelevant result"
    else:
        raise AssertionError("did not reject towel")
    print("PASS: evaluator accepts eligible fixtures and rejects an unrelated item")


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--origin", default="https://127.0.0.1:18443")
    cli.add_argument("--ca", help="trusted CA PEM, without relaxing hostname verification")
    cli.add_argument("--semantic", action="store_true", help="allow real embedding calls on target")
    cli.add_argument("--case", choices=CASES, action="append")
    cli.add_argument("--self-test", action="store_true")
    cli.epilog = ("Use a synthetic buyer and the demo catalog, plus a stocked manual "
                  "with title or description matching 操作手册. The fixture cases assume no "
                  "mouse at <=1 CNY and no 潜水减压舱. This script does not publish listings.")
    opt = cli.parse_args()
    if opt.self_test:
        self_test()
        return
    if not sys.stdin.isatty():
        cli.error("Use an interactive terminal; passwords are not accepted in arguments or stdin.")
    origin = urlsplit(opt.origin)
    if (origin.scheme != "https" or not origin.hostname or origin.username is not None or
            origin.path not in ("", "/") or origin.query or origin.fragment):
        cli.error("--origin must be an HTTPS origin without path or credentials")
    ctx = ssl.create_default_context(cafile=opt.ca)
    conn = http.client.HTTPSConnection(origin.hostname, origin.port or 443, context=ctx, timeout=15)
    token = None

    def post(path, obj):
        h = {"Content-Type": "application/json"}
        if token:
            h["Authorization"] = "Bearer " + token
        conn.request("POST", "/api/v1/" + path, body=json.dumps(obj).encode("utf-8"), headers=h)
        response = conn.getresponse()
        data = response.read(2_000_001)
        if len(data) > 2_000_000 or not 200 <= response.status < 300:
            raise ValueError("{}: HTTP {}".format(path, response.status))
        return json.loads(data or b"{}")

    failures = 0
    semantic = 0
    selected = opt.case or list(CASES)
    try:
        email = input("Synthetic buyer email: ").strip()
        password = getpass.getpass("Password (not shown): ")
        try:
            token = post("auth/buyer/login", dict(email=email, password=password))["access_token"]
        finally:
            del password
        for i, name in enumerate(selected):
            if i:
                time.sleep(16)  # stay under the public edge 4/minute and AI 10s/buyer limits
            case = CASES[name]
            query, category, budget, cheapest = case[:4]
            try:
                mode, count = validate(case, post("buyer/guide",
                    dict(query=query, category=category, budget=budget, cheapest=cheapest,
                         semantic=opt.semantic)))
                semantic += mode == "semantic"
                print("PASS", name, mode, count, flush=True)
            except ValueError as exc:
                failures += 1
                print("FAIL", name, exc, flush=True)
        if opt.semantic and not semantic and any(CASES[n][0] and not CASES[n][-1] and CASES[n][4] for n in selected):
            failures += 1
            print("FAIL: no case used the semantic path")
    finally:
        if token:
            try:
                post("logout", {})
            except (OSError, ValueError, http.client.HTTPException):
                print("Could not confirm logout", file=sys.stderr)
        conn.close()
    if failures:
        sys.exit(1)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, http.client.HTTPException):
        sys.exit("Guide evaluation could not complete; check endpoint, TLS, fixture account and service health.")
