"""HTTP acceptance against the local mall-dev stack only."""
from concurrent.futures import ThreadPoolExecutor
import secrets
from urllib.parse import urlencode
from acceptance import address, code, compose, issue, login, register, request, sql


def call(method, path, token=None, body=None, expected=200):
    status, result = request(path, body, token, method)
    assert status == expected, (method, path, status, expected)
    return result


def account(role, email=None):
    email = email or address()
    password = secrets.token_urlsafe(20)
    invite = issue(email) if role == "admin" else ""
    assert register(role, email, password, code(role, email), invite) == 201
    status, data = login(role, email, password)
    assert status == 200
    return data["access_token"]


def ttl(product):
    return int(compose("exec", "-T", "redis", "redis-cli", "ttl", f"mall:product:{product}"))


def main():
    assert __debug__
    shared = address()
    seller = account("seller", shared)
    buyer = account("buyer", shared)
    other_seller = account("seller")
    other_buyer = account("buyer")
    admin = account("admin")
    seller_id = call("GET", "me", seller)["id"]
    buyer_id = call("GET", "me", buyer)["id"]
    tag = secrets.token_hex(8)
    item = dict(name="样品" + tag, description="Type-C", category="数码", stock=5, price_cents=1250)
    catalog = "seller/products"
    call("GET", catalog, buyer, expected=403)
    call("GET", "buyer/cart", admin, expected=403)
    call("POST", catalog, seller, dict(item, stock=-1), 400)
    product = call("POST", catalog, seller, item)["id"]
    own = f"{catalog}/{product}"
    public = f"products/{product}"
    assert call("GET", catalog, seller)[0]["status"] == "draft"
    assert call("GET", catalog, other_seller) == []
    call("GET", public, expected=404)
    call("PUT", own, other_seller, item, 404)
    call("POST", own + "/list", other_seller, expected=404)
    call("POST", own + "/list", seller, expected=204)
    search = "products?" + urlencode(dict(q=tag, category="数码"))
    assert [p["id"] for p in call("GET", search)] == [product]
    assert call("GET", "products?" + urlencode(dict(q=tag, category="生活"))) == []
    assert call("GET", public)["price_cents"] == 1250
    assert 0 < ttl(product) <= 75
    item.update(price_cents=1600, stock=4)
    call("PUT", own, seller, item)
    assert ttl(product) == -2
    with ThreadPoolExecutor(4) as pool:
        assert all(p["price_cents"] == 1600 for p in pool.map(lambda _: call("GET", public), range(4)))
    call("POST", own + "/unlist", seller, expected=204)
    call("GET", public, expected=404)
    call("POST", own + "/list", seller, expected=204)
    missing = 10**15 + secrets.randbelow(10**6)
    call("GET", f"products/{missing}", expected=404)
    assert 0 < ttl(missing) <= 3
    print("PASS seller ownership, listing, search, cache expiry bounds, concurrent reads and invalidation")

    second = call("POST", catalog, other_seller, dict(item, name="样品二"+tag))["id"]
    call("POST", f"{catalog}/{second}/list", other_seller, expected=204)
    cart = "buyer/cart"
    def batch(action, expected=204):
        call("POST", cart+"/batch", buyer, {"action": action}, expected)
    def put(pid, **kwargs):
        call("PUT", f"{cart}/{pid}", buyer, kwargs, 204)
    call("PUT", f"{cart}/{product}", buyer, {"quantity": 5}, 409)
    put(product, quantity=2)
    put(second, quantity=1, selected=False)
    assert call("GET", cart, buyer)["total_cents"] == 3200
    assert not call("GET", cart, other_buyer)["items"]
    call("DELETE", f"{cart}/{product}", other_buyer, expected=204)
    batch("clear_selection")
    batch("delete_selected", 409)
    batch("select_all")
    assert call("GET", cart, buyer)["total_cents"] == 4800
    put(product, selected=False)
    batch("delete_selected")
    assert [p["product_id"] for p in call("GET", cart, buyer)["items"]] == [product]
    batch("select_all")
    call("PUT", own, seller, dict(item, stock=1))
    assert not call("GET", cart, buyer)["can_checkout"]
    call("PUT", own, seller, item)
    print("PASS cross-store selections, totals, stock refresh and buyer isolation")

    book = "buyer/addresses"
    home = dict(recipient="合成收件人", phone="13800000000", detail="教学地址", is_default=False)
    first = call("POST", book, buyer, home)["id"]
    assert call("GET", book, buyer)[0]["is_default"]
    second_addr = call("POST", book, buyer, dict(home, detail="第二处", is_default=True))["id"]
    listing = call("GET", book, buyer)
    assert [a["is_default"] for a in listing] == [True, False]
    assert listing[0]["id"] == second_addr
    assert not call("GET", book, other_buyer)
    call("PUT", f"{book}/{first}", other_buyer, home, 404)
    call("DELETE", f"{book}/{first}", other_buyer, expected=404)
    call("PUT", f"{book}/{first}", buyer, dict(home, detail="更新地址"))
    call("DELETE", f"{book}/{second_addr}", buyer, expected=204)
    remaining = call("GET", book, buyer)[0]
    assert remaining["is_default"] and remaining["detail"] == "更新地址"
    print("PASS address ownership, default switch and fallback")

    target = f"admin/accounts/seller/{seller_id}"
    review = f"admin/products/{product}"
    reason = {"reason": "教学审核"}
    for path in [target, f"admin/accounts/buyer/{buyer_id}", review]:
        call("GET", path, seller, expected=403)
        call("GET", path, buyer, expected=403)
        result = call("GET", path, admin)
        if path == review:
            assert set(result) == {"id", "seller_id", "price_cents", "stock", "status"}
        else:
            assert set(result) == {"id", "role", "status", "masked_email"}
            assert result["masked_email"] == shared[0] + "***@***"
    call("POST", target+"/ban", admin, {}, 400)
    call("POST", target+"/ban", buyer, reason, 403)
    call("GET", public)
    assert ttl(product) > 0
    with ThreadPoolExecutor(2) as pool:
        list(pool.map(lambda _: call("POST", target+"/ban", admin, reason, 204), range(2)))
    assert sql(f"SELECT COUNT(*) FROM seller_auth.outbox WHERE user_id={seller_id} "
               "AND event_type='account.banned' AND published_at IS NULL") == "1"
    call("GET", catalog, seller, expected=401)
    call("GET", public, expected=404)
    assert [p["id"] for p in call("GET", search)] == [second]
    assert not call("GET", cart, buyer)["can_checkout"]
    call("POST", target+"/unban", admin, reason, 204)
    call("GET", catalog, seller, expected=401)
    assert call("GET", public)["id"] == product
    assert call("GET", cart, buyer)["can_checkout"]
    history = call("GET", f"admin/audit?target=seller&id={seller_id}", admin)["records"]
    assert [e["action"] for e in history] == ["unban", "ban_noop", "ban", "view_account"]
    print("PASS masked reviews, concurrent ban, one outbox event, session revocation and visibility")

    other_review = f"admin/products/{second}"
    call("GET", f"products/{second}")
    call("POST", other_review+"/takedown", admin, {"reason": " "}, 400)
    call("POST", other_review+"/takedown", admin, reason, 204)
    call("GET", f"products/{second}", expected=404)
    call("POST", f"{catalog}/{second}/list", other_seller, expected=409)
    call("PUT", f"{catalog}/{second}", other_seller, item, 409)
    call("POST", catalog, other_seller, dict(item, name="样品二"+tag), 409)
    blocked = call("GET", other_review, admin)
    assert blocked["status"] == "blocked"
    call("GET", "admin/audit", admin, expected=400)
    trail = call("GET", f"admin/audit?target=product&id={second}", admin)["records"]
    assert any(e["action"] == "takedown" and e["reason"] == reason["reason"] for e in trail)
    print("PASS platform takedown, relisting guard and scoped audit trail")

    buyer_target = f"admin/accounts/buyer/{buyer_id}"
    call("POST", buyer_target+"/ban", admin, reason, 204)
    call("GET", book, buyer, expected=401)
    call("GET", cart, buyer, expected=401)
    assert sql(f"SELECT COUNT(*) FROM buyer_auth.outbox WHERE user_id={buyer_id} "
               "AND event_type='account.banned' AND published_at IS NULL") == "1"
    call("POST", buyer_target+"/unban", admin, reason, 204)
    call("GET", cart, buyer, expected=401)
    assert call("GET", public)["id"] == product
    print("PASS buyer ban, independent buyer outbox and no session resurrection")


if __name__ == "__main__":
    main()
