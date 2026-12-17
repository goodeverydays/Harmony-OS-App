#!/usr/bin/env python3
"""Full-chain Qdrant plus chat acceptance in the disposable identify-matrix project."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from importlib.util import module_from_spec, spec_from_file_location
import json
from pathlib import Path
import random
import subprocess
import time

HERE = Path(__file__).parent
QDRANT = "http://127.0.0.1:28233"
COLLECTION = "/collections/guide_recall_fixture"
REDIS = "mall-guide-identify-matrix-redis-1"
PROJECT = "mall-guide-identify-matrix"
VECTOR_BOX = PROJECT + "-qdrant-1"


def load(name, filename):
    spec = spec_from_file_location(name, HERE / filename)
    mod = module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


A = load("guide_acceptance", "check-guide-identification.py")
M = load("fixture_model", "guide-identification-fixture-model.py")


def qdrant(path, method="GET", body=None):
    code, result = A.read(QDRANT, path, method, body)
    assert code == 200, (path, method, code)
    return result["result"]


def assert_project(container):
    labels = subprocess.run(["docker", "inspect", "--format",
        '{{index .Config.Labels "com.docker.compose.project"}}', container],
        check=True, capture_output=True, text=True)
    assert labels.stdout.strip() == PROJECT, "refusing to touch a non-fixture container"


def seed_more(file, state, seller):
    assert "extra" not in state
    extras = []
    for i in range(30):
        data = dict(name=f"额外向量噪声 {i+1}", category="占位",
                    price_cents=2500, stock=4, description="用于跨类别相似度测试")
        p = A.api("/seller/products", "POST", data, seller)
        extras.append(p["id"])
        A.api(f"/seller/products/{p['id']}/list", "POST", {}, seller, status=204)
    state["extra"] = extras
    file.write_text(json.dumps(state, ensure_ascii=False), encoding="utf-8")
    print("SEEDED", len(extras), "extra large-catalog rows")


def expect(case, response, source="ai", candidates=None):
    assert response["mode"] == ("semantic" if source == "ai" else "rules"), response.get("mode")
    assert response.get("ranking_source", "rules") == source, response.get("ranking_source")
    if candidates:
        assert response.get("candidate_source") == candidates, response.get("candidate_source")
    assert tuple(x["name"] for x in response["products"]) == case.names, [x["name"] for x in response["products"]]
    cap = response["filters"]["max_cents"]
    assert case.cents is None or cap == case.cents, cap
    for p in response["products"]:
        assert p["stock"] > 0 and p["status"] == "listed"
        assert not cap or p["price_cents"] <= cap
        assert not case.category or case.category == p["category"]


def run(opt):
    assert_project(REDIS)
    touches_index = opt.round in ("trace", "on", "shuffled", "faults")
    if touches_index:
        assert_project(VECTOR_BOX)
    state = json.loads(opt.state.read_text(encoding="utf-8"))
    buyer = A.login("buyer", state["accounts"]["buyer"])
    seller = A.login("seller", state["accounts"]["seller"])
    actor = A.api("/buyer/me", token=buyer)["id"]

    def ask(case):
        A.reset(actor)
        return A.api("/buyer/guide", "POST", dict(query=case.query, category=case.category,
                     budget=case.budget, cheapest=case.cheapest, semantic=True), buyer)

    def trace():
        assert len(state["extra"]) == 30
        count = qdrant(COLLECTION+"/points/count", "POST", {"exact": True})["count"]
        assert count >= 56, count  # verifies actual writes beyond a 48-row candidate page
        ids = state["ids"]
        name_to_id = {n: ids[n] for n in ("云响静音鼠标", "微风无线鼠标", "快干运动毛巾", "极简桌面台历", "静音机械键盘")}
        requested = "两款无线指针设备用于召回顺序实测"
        qvec = M.embed_text(requested)
        route = COLLECTION+"/points"
        tampered = ["极简桌面台历", "静音机械键盘"]
        saved = qdrant(route, "POST", dict(ids=[name_to_id[n] for n in tampered], with_payload=True, with_vector=True))
        assert all(set(x["payload"]) == {"signature"} and x["vector"] for x in saved) and len(saved) == 2
        tmp = []
        forged = 99999999
        assert not qdrant(route, "POST", dict(ids=[forged], with_payload=True))
        for p in saved:
            payload = dict(p["payload"])
            if p["id"] == name_to_id["极简桌面台历"]:
                payload["signature"] = "stale-fixture-signature"
            tmp.append(dict(id=p["id"], vector=qvec, payload=payload))
        tmp.append(dict(id=forged, vector=qvec, payload={"signature": "synthetic-no-mysql-row"}))
        try:
            qdrant(route+"?wait=true", "PUT", dict(points=tmp))
            raw = qdrant(route+"/query", "POST", dict(query=qvec, limit=48,
                         score_threshold=.25, with_payload=True, with_vector=False))
            order = [p["id"] for p in raw["points"]]
            assert forged in order and all(name_to_id[n] in order for n in tampered)
            expected_vector_order = [name_to_id[n] for n in ("快干运动毛巾", "微风无线鼠标", "云响静音鼠标")]
            assert sorted(expected_vector_order, key=order.index) == expected_vector_order
            c = A.Case("trace", requested, ("云响静音鼠标", "微风无线鼠标"), budget="100", cents=10000)
            answer = ask(c)
            expect(c, answer, "ai", "qdrant+lexical")
            chosen = [p["id"] for p in answer["products"]]
            assert chosen == expected_vector_order[1:][::-1]
            print("TRACE indexed=%d qdrant_top=%s ai=%s candidate_source=%s" %
                  (count, expected_vector_order, chosen, answer["candidate_source"]))
            print("TRACE rejected=forged_id,stale_fingerprint,over_budget; misleading_near_neighbor_not_selected")
        finally:
            qdrant(route+"?wait=true", "PUT", dict(points=saved))
            qdrant(route+"/delete?wait=true", "POST", dict(points=[forged]))

    def stale():
        name = "云响静音鼠标"
        category, price, description = A.PRODUCTS[name]
        url = "/seller/products/" + str(state["ids"][name])
        c = A.Case("", "静音鼠标用于版本变化实测")
        with ThreadPoolExecutor(max_workers=1) as pool:
            future = pool.submit(ask, c)
            try:
                time.sleep(.85)
                A.api(url, "PUT", dict(name=name, category=category, stock=9,
                    price_cents=price-100, description=description+" - 改动"), seller)
                out = future.result()
                expect(c, out)
            finally:
                A.api(url, "PUT", dict(name=name, category=category, stock=9,
                    price_cents=price, description=description), seller)

    def test_round(cases, mode):
        qdrant_paths = 0
        for c in cases:
            out = ask(c)
            expect(c, out, mode)
            qdrant_paths += out.get("candidate_source") == "qdrant+lexical"
            print("PASS", c.label, out.get("candidate_source", "rules"), flush=True)
        if mode == "ai":
            assert qdrant_paths >= 12, qdrant_paths
        print(f"TOTAL {opt.round} {len(cases)}/{len(cases)} QDRANT_TO_CHAT {qdrant_paths}", flush=True)

    try:
        if opt.seed_more:
            seed_more(opt.state, state, seller)
        if opt.round == "seed":
            return
        if opt.round == "trace":
            trace()
            return
        if opt.round in ("on", "shuffled"):
            cases = list(A.QUALITY)
            if opt.round == "shuffled":
                random.Random(208).shuffle(cases)
            test_round(cases, "ai")
            return
        if opt.round in ("outage", "mismatch", "off"):
            cases = [
                (A.Case("synonym-no-fake-match", "双肩背囊"), "rules", "lexical"),
                (A.Case("lexical-exact-ai-still-orders", "静音鼠标用于缺库回退", ("云响静音鼠标",)), "ai", "lexical"),
                (A.Case("category-is-small", "操作手册", ("Linux 命令口袋书",), "图书"), "ai", "catalog"),
                (A.Case("unknown-stays-empty", "潜水减压阀"), "rules", "lexical"),
                (A.Case("budget-still-hard", "低于59元的无线指针设备", cents=5899), "ai", "catalog"),
                (A.Case("privacy-local-only", "邮箱 buyer＠example.test"), "rules", None),
            ]
            for case, mode, source in cases:
                expect(case, ask(case), mode, source)
                print("PASS", case.label, mode, source, flush=True)
            print(f"TOTAL {opt.round} {len(cases)}/{len(cases)}", flush=True)
            return
        for label, marker in A.FAULTS:
            c = A.Case(label, "静音鼠标用于"+marker, ("云响静音鼠标",))
            start = time.monotonic()
            expect(c, ask(c), "rules", "lexical")
            if label == "real-client-timeout":
                latency = time.monotonic()-start
                assert 7.0 <= latency <= 12, latency
                print("CHAT_TIMEOUT_AFTER_REAL_RECALL_SECONDS", round(latency, 2))
            print("PASS", label)
        stale()
        print("PASS", "listing-changed-during-chat")
        print(f"TOTAL faults {len(A.FAULTS)+1}/{len(A.FAULTS)+1}")
    finally:
        A.api("/logout", "POST", {}, buyer, status=204)
        A.api("/logout", "POST", {}, seller, status=204)


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    if not __debug__:
        cli.error("run without Python -O")
    cli.add_argument("--state", required=True, type=Path)
    cli.add_argument("--seed-more", action="store_true")
    cli.add_argument("--round", choices=("seed", "trace", "on", "shuffled", "faults", "off", "outage", "mismatch"), required=True)
    run(cli.parse_args())
