"""Run against the isolated Compose stack only. All identities are synthetic."""
from concurrent.futures import ThreadPoolExecutor
import secrets
import time
from acceptance import sql, request
from commerce import account, call

orders = "buyer/orders"
home = dict(recipient="合成用户", phone="13800000000", detail="测试地址", is_default=True)


def product(seller, stock=10):
    body = dict(name=secrets.token_hex(8), description="测试", category="样品", stock=stock, price_cents=1250)
    pid = call("POST", "seller/products", seller, body)["id"]
    call("POST", f"seller/products/{pid}/list", seller, expected=204)
    return pid


def stock(pid):
    return call("GET", f"products/{pid}")["stock"]


def address(buyer):
    return call("POST", "buyer/addresses", buyer, home)["id"]


def cart(buyer, addr, *products):
    items = []
    for pid in products:
        call("PUT", f"buyer/cart/{pid}", buyer, dict(quantity=1, selected=True), 204)
        items.append(dict(product_id=pid, quantity=1, price_cents=1250))
    return dict(address_id=addr, items=items)


def checkout(buyer, data, key=None, expected=200):
    status, result = request(orders, data, buyer, "POST", key or secrets.token_hex(10))
    assert status == expected, ("checkout", status, expected)
    return result.get("order_id")


def main():
    assert __debug__
    a, b = account("seller"), account("seller")
    user, other, admin = account("buyer"), account("buyer"), account("admin")
    x, y, z = product(a), product(b), product(a)
    addr, addr2 = address(user), address(other)
    data = cart(user, addr, x, y)
    key = secrets.token_hex(12)
    call("PUT", f"buyer/cart/{z}", user, dict(quantity=1, selected=False), 204)
    call("POST", orders, user, data, 400)
    call("POST", orders, a, data, 403)
    checkout(user, dict(data, address_id=addr2), expected=404)
    checkout(user, dict(data, items=data["items"][:1]), expected=409)
    checkout(user, dict(data, items=[data["items"][0], dict(data["items"][1], price_cents=1)]), expected=409)
    assert stock(x) == stock(y) == 10
    assert len(call("GET", "buyer/cart", user)["items"]) == 3
    with ThreadPoolExecutor(3) as pool:
        ids = list(pool.map(lambda _: checkout(user, data, key), range(3)))
    assert len(set(ids)) == 1
    oid = ids[0]
    assert checkout(user, dict(data, items=data["items"][::-1]), key) == oid
    checkout(user, dict(data, address_id=addr2), key, 409)
    assert stock(x) == stock(y) == 9
    assert [i["product_id"] for i in call("GET", "buyer/cart", user)["items"]] == [z]
    call("PUT", f"buyer/addresses/{addr}", user, dict(home, detail="已更改"))
    path = f"{orders}/{oid}"
    view = call("GET", path, user)
    assert view["address"]["detail"] == home["detail"] and view["total_cents"] == 2500
    original = call("GET", f"products/{x}")
    edit = {k: original[k] for k in ("name","category","description","stock","price_cents")}
    call("PUT",f"seller/products/{x}",a,dict(edit,stock=1000000),409)
    call("PUT",f"seller/products/{x}",a,dict(edit,name=edit["name"]+"改",price_cents=3200))
    snapshot = call("GET",path,user)["seller_orders"][0]["items"][0]
    assert snapshot["price_cents"] == 1250 and snapshot["name"] == edit["name"]
    call("PUT",f"seller/products/{x}",a,edit)
    assert len(view["seller_orders"]) == 2 and call("GET", orders, user)[0]["id"] == oid
    print("PASS atomic rollback, canonical replay, key conflict, unselected lines, address snapshot")
    ca, cb = [s["id"] for s in view["seller_orders"]]
    sub = f"seller/orders/{ca}"
    call("GET", path, other, expected=404)
    call("GET", sub, b, expected=404)
    assert "address" not in call("GET", sub, a)
    call("POST", path+"/pay", other, expected=404)
    call("POST", sub+"/ship", a, dict(tracking="T1"), 409)
    with ThreadPoolExecutor(3) as pool:
        list(pool.map(lambda _: call("POST", path+"/pay", user, expected=204), range(3)))
    assert sql(f"SELECT COUNT(*),SUM(amount_cents) FROM commerce.payments WHERE order_id={oid}") == "1\t2500"
    call("POST", path+"/cancel", user, expected=409)
    call("POST", sub+"/ship", b, dict(tracking="T1"), 404)
    assert len(call("GET", "seller/orders", a)) == 1
    assert call("GET", sub, a)["total_cents"] == 1250
    assert call("GET", sub, a)["address"] == view["address"]
    for child, seller in ((ca,a), (cb,b)):
        call("POST", f"seller/orders/{child}/ship", seller, dict(tracking="T1"), 204)
        receive = path+f"/seller-orders/{child}/receive"
        call("POST", receive, other, expected=404)
        call("POST", receive, user, expected=204)
    detail = call("GET", path, user)
    assert detail["status"] == "completed"
    for child in detail["seller_orders"]:
        assert [t["event"] for t in child["timeline"]] == ["created","paid","shipped","completed"]
        assert all(t["at"] for t in child["timeline"])
    summary = call("GET", f"admin/orders/{oid}", admin)
    assert set(summary) == {"id","buyer_id","total_cents","status","created_at","seller_orders"}
    assert all(set(i) == {"id","seller_id","total_cents","status"} for i in summary["seller_orders"])
    assert sql(f"SELECT COUNT(*) FROM commerce.admin_audit WHERE action='view_order' AND target_id={oid}") == "1"
    print("PASS one payment, store isolation, delivery, recorded timeline and audited admin projection")
    last = product(a, 1)
    cases = [(user, cart(user, addr, last)), (other, cart(other, addr2, last))]
    with ThreadPoolExecutor(2) as pool:
        results = list(pool.map(lambda c: request(orders,c[1],c[0],"POST","last"), cases))
    statuses = [r[0] for r in results]
    assert sorted(statuses) == [200,409] and stock(last) == 0, statuses
    i = statuses.index(200)
    winner = cases[i][0]
    path = orders+"/"+str(results[i][1]["order_id"])
    for _ in range(2):
        call("POST", path+"/cancel", winner, expected=204)
    assert stock(last) == 1
    call("POST", path+"/pay", winner, expected=409)
    oid = checkout(*cases[1-i], "last")
    path = orders+"/"+str(oid)
    with ThreadPoolExecutor(2) as pool:
        outcomes = list(pool.map(lambda act: request(path+"/"+act, None, cases[1-i][0],"POST")[0], ("pay","cancel")))
    assert sorted(outcomes) == [204,409], outcomes
    paid = int(outcomes[0] == 204)
    assert stock(last) == 1-paid and sql(f"SELECT COUNT(*) FROM commerce.payments WHERE order_id={oid}") == str(paid)
    print("PASS two buyers, one unit, one winner; repeated cancellation and concurrent pay/cancel")
    oid = checkout(user, cart(user, addr, x))
    sql(f"UPDATE commerce.orders SET expires_at=NOW()-INTERVAL 1 SECOND WHERE id={oid}")
    call("POST", f"{orders}/{oid}/pay", user, expected=409)
    for _ in range(50):
        if call("GET", f"{orders}/{oid}", user)["status"] == "cancelled":
            break
        time.sleep(.1)
    assert stock(x) == 9
    print("PASS expired order rejected and stock released")


if __name__ == "__main__":
    main()
