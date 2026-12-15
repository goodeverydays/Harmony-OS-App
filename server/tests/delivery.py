"""Fault simulation restricted to synthetic fixtures in the local mall-dev stack."""
from concurrent.futures import ThreadPoolExecutor
import json
from threading import Barrier
import secrets
import time
from acceptance import address as email, code, compose, login, register, request, sql
from commerce import account, call
from orders import address, cart, checkout, orders, product, stock


def identity(role):
    addr, password = email(), secrets.token_urlsafe(20)
    assert register(role, addr, password, code(role, addr)) == 201
    def sign_in():
        status, data = login(role, addr, password)
        assert status == 200
        return data["access_token"]
    return sign_in


def wait_for(test, timeout=35):
    end = time.monotonic() + timeout
    while time.monotonic() < end:
        if test():
            return
        time.sleep(.3)
    raise AssertionError("asynchronous result timeout")


def change(admin, role, uid, action):
    call("POST", f"admin/accounts/{role}/{uid}/{action}", admin, {"reason":"合成验收"}, 204)


def replay(role, event):
    # Re-enqueue only the current fixture through the confirmed publisher.
    where = f"kind='{role}' AND source_id={event}"
    wait_for(lambda: sql("SELECT state FROM commerce.deliveries WHERE "+where) == "done")
    sql("UPDATE commerce.deliveries SET state='waiting',next_at=NOW(6) WHERE "+where)
    wait_for(lambda: sql("SELECT state FROM commerce.deliveries WHERE "+where) == "done")


def ban_cases():
    seller_login, buyer_login = identity("seller"), identity("buyer")
    a, buyer, b, admin = seller_login(), buyer_login(), account("seller"), account("admin")
    aid = call("GET", "me", a)["id"]
    uid = call("GET", "me", buyer)["id"]
    x, y, addr = product(a), product(b), address(buyer)

    def new(*items, paid=True):
        path = orders+"/"+str(checkout(buyer, cart(buyer, addr, *items)))
        if paid:
            call("POST", path+"/pay", buyer, expected=204)
        return path

    def children(path):
        return call("GET", path, buyer)["seller_orders"]

    def ship(path, seller, index=0, expected=204):
        cid = children(path)[index]["id"]
        call("POST", f"seller/orders/{cid}/ship", seller, {"tracking":"合成单号"}, expected)

    def receive(path, index=0, expected=204):
        cid = children(path)[index]["id"]
        call("POST", f"{path}/seller-orders/{cid}/receive", buyer, expected=expected)

    mixed, sent, finished, pending = new(x,y), new(x), new(x), new(x,y,paid=False)
    untouched = new(x,y,paid=False)
    ship(sent, a)
    ship(finished, a)
    receive(finished)
    assert stock(x) == 5 and stock(y) == 7
    compose("stop","rabbitmq")
    try:
        change(admin,"seller",aid,"ban")
        event = int(sql(f"SELECT MAX(id) FROM seller_auth.outbox WHERE user_id={aid} AND published_at IS NULL"))
        assert call("POST", pending+"/pay", buyer, expected=409)["error"] == "recheckout_required"
        assert call("GET",pending,buyer)["status"] == "cancelled"
        assert stock(y) == 8
        change(admin,"seller",aid,"unban")
        a = seller_login()
        ship(mixed,a,expected=409)
        receive(sent,expected=409)
        call("POST", pending+"/pay", buyer, expected=409)
        call("POST", pending+"/cancel", buyer, expected=204)
        fresh = new(x)
        assert children(mixed)[0]["status"] == "paid"
    finally:
        compose("start","rabbitmq")
    wait_for(lambda: children(sent)[0]["status"] == "invalid")
    replay("seller",event)
    assert sql(f"SELECT published_at IS NOT NULL FROM seller_auth.outbox WHERE id={event}") == "1"
    assert call("GET",mixed,buyer)["status"] == "partial_invalid"
    for path in (pending,untouched):
        oid = int(path.split("/")[-1])
        assert [c["status"] for c in children(path)] == ["cancelled","cancelled"]
        assert sql(f"SELECT COUNT(*) FROM commerce.payments WHERE order_id={oid}") == "0"
        assert call("POST",path+"/pay",buyer,expected=409)["error"] == "recheckout_required"
    assert stock(x) == 7 and stock(y) == 9
    print("PASS ban before payment cancels both stores, including untouched order, no charge or double return")
    oid = int(mixed.split("/")[-1])
    assert sql(f"SELECT amount_cents FROM commerce.payments WHERE order_id={oid}") == "2500"
    assert [c["status"] for c in children(mixed)] == ["invalid","paid"]
    ship(mixed,b,1)
    receive(mixed,1)
    assert [c["status"] for c in children(mixed)] == ["invalid","completed"]
    assert children(finished)[0]["status"] == "completed"
    assert children(fresh)[0]["status"] == "paid"
    assert [t["event"] for t in children(sent)[0]["timeline"]] == ["created","paid","shipped","invalid"]
    assert stock(x) == 7 and stock(y) == 9
    print("PASS RabbitMQ outage, delayed seller ban, unban, old event replay, unaffected store and completed history")

    both = new(x,y)
    ship(both,b,1)
    change(admin,"buyer",uid,"ban")
    event = int(sql(f"SELECT MAX(id) FROM buyer_auth.outbox WHERE user_id={uid}"))
    change(admin,"buyer",uid,"unban")
    buyer = buyer_login()
    replay("buyer",event)
    assert call("GET",both,buyer)["status"] == "invalid"
    assert [c["status"] for c in children(both)] == ["invalid","invalid"]
    assert children(fresh)[0]["status"] == "invalid"
    assert children(finished)[0]["status"] == "completed"
    assert stock(x) == 8 and stock(y) == 8
    print("PASS buyer ban across stores; paid reservations restored once, shipped stock unchanged")


def contention():
    a, buyer, admin = account("seller"), account("buyer"), account("admin")
    aid = call("GET","me",a)["id"]
    pid, addr = product(a), address(buyer)
    def order():
        return orders+"/"+str(checkout(buyer,cart(buyer,addr,pid)))
    shipping, pending = order(), order()
    call("POST",shipping+"/pay",buyer,expected=204)
    cid = call("GET",shipping,buyer)["seller_orders"][0]["id"]
    gate = Barrier(3,timeout=5)
    def run(args):
        gate.wait()
        return request(*args,method="POST")[0]
    with ThreadPoolExecutor(3) as pool:
        paid, shipped, banned = pool.map(run, [
            (pending+"/pay",None,buyer),
            (f"seller/orders/{cid}/ship",{"tracking":"T"},a),
            (f"admin/accounts/seller/{aid}/ban",{"reason":"合成验收"},admin)])
    assert banned == 204 and paid in (204,409) and shipped in (204,401,409), (paid,shipped,banned)
    change(admin,"seller",aid,"unban")
    wait_for(lambda: call("GET",shipping,buyer)["status"] == "invalid")
    if paid == 204:
        wait_for(lambda: call("GET",pending,buyer)["status"] == "invalid")
    else:
        call("POST",pending+"/pay",buyer,expected=409)
        call("POST",pending+"/cancel",buyer,expected=204)
    oid = int(pending.split("/")[-1])
    assert int(sql(f"SELECT COUNT(*) FROM commerce.payments WHERE order_id={oid}")) == int(paid == 204)
    assert stock(pid) == 10-int(shipped == 204)
    print("PASS concurrent ban/pay/ship consistent with committed payment and actual shipment",paid,shipped,banned)


queue = "buyer/order-requests"


def submit(user, body, key, expected=202):
    status,result = request(queue,body,user,"POST",key)
    assert status == expected, ("queue",status,result.get("error"))
    return result


def dead_count():
    lines = compose("exec","-T","rabbitmq","rabbitmqctl","-q","list_queues","name","messages")
    return next(int(s.split()[1]) for s in lines.splitlines() if s.startswith("commerce.dead"))


def changed_cart():
    buyer, seller = account("buyer"), account("seller")
    uid = call("GET","me",buyer)["id"]
    a, b = product(seller), product(seller)
    data = cart(buyer,address(buyer),a)
    def read():
        return call("GET","buyer/cart",buyer)
    def check_rejected(rid):
        path = f"{queue}/{rid}"
        wait_for(lambda: call("GET",path,buyer)["state"] == "rejected")
        assert call("GET",path,buyer) == dict(request_id=rid,state="rejected",reason="cart_changed")
        assert call("GET",orders,buyer) == [] and stock(a) == stock(b) == 10
    version = read()["cart_version"]
    compose("stop","worker")
    try:
        rid = submit(buyer,data,"edit")["request_id"]
        intent = json.loads(sql(f"SELECT payload FROM commerce.order_requests WHERE buyer_id={uid} AND id={rid} AND state='queued'"))
        assert intent["checkout"] == dict(data,cart_version=version)
        call("PUT",f"buyer/cart/{a}",buyer,dict(quantity=2),204)
        call("PUT",f"buyer/cart/{b}",buyer,dict(quantity=1),204)
        after = read()
        assert after["cart_version"] > version
        assert [(i["product_id"],i["quantity"]) for i in after["items"]] == [(a,2),(b,1)]
        assert submit(buyer,data,"edit")["request_id"] == rid
        assert submit(buyer,dict(data,cart_version=version),"stale-edit",409)["error"] == "cart_changed"
    finally:
        compose("restart","--no-deps","worker")
    check_rejected(rid)
    replay("checkout",rid)
    check_rejected(rid)
    assert read() == after
    print("PASS queued A, edited A and added B: persisted conflict, no purchase and both edits survive replay")

    # Same contents after delete/re-add must not revive a prior intent.
    call("DELETE",f"buyer/cart/{b}",buyer,expected=204)
    call("PUT",f"buyer/cart/{a}",buyer,dict(quantity=1),204)
    before = read()
    compose("stop","worker")
    try:
        rid = submit(buyer,dict(data,cart_version=before["cart_version"]),"restore")["request_id"]
        call("POST","buyer/cart/batch",buyer,dict(action="delete_selected"),204)
        call("PUT",f"buyer/cart/{a}",buyer,dict(quantity=1),204)
        after = read()
        assert before["items"] == after["items"] and before["cart_version"] != after["cart_version"]
    finally:
        compose("restart","--no-deps","worker")
    check_rejected(rid)
    assert read() == after
    print("PASS identical cart restored at a new revision cannot revive a stale intent")


def queue_cases():
    buyer, other, a = account("buyer"), account("buyer"), account("seller")
    x, y, addr = product(a), product(a), address(buyer)
    data = cart(buyer,addr,x,y)
    def receipt(rid):
        return call("GET", f"{queue}/{rid}",buyer)
    compose("stop","worker")
    original = int(sql("SELECT capacity FROM commerce.admission WHERE lane='checkout'"))
    try:
        sql("UPDATE commerce.admission SET capacity=1 WHERE lane='checkout'")
        rid = submit(buyer,data,"first")["request_id"]
        assert receipt(rid)["state"] == "queued" and stock(x) == 10
        assert submit(buyer,data,"first")["request_id"] == rid
        assert submit(buyer,data,"second",429)["error"] == "queue_full"
        submit(buyer,dict(data,address_id=addr+1),"first",409)
        checkout(buyer,data,"first",409)
        call("GET", f"{queue}/{rid}",other,expected=404)
        compose("restart","--no-deps","api")
        time.sleep(1)
        assert receipt(rid)["state"] == "queued"
        # Simulate a confirmed publish whose delivery failed to arrive
        # before the visibility timeout. No actual broker data is removed.
        sql(f"UPDATE commerce.deliveries SET state='published',next_at=NOW()-INTERVAL 1 SECOND WHERE kind='checkout' AND source_id={rid}")
    finally:
        sql(f"UPDATE commerce.admission SET capacity={original} WHERE lane='checkout'")
        compose("restart","--no-deps","worker")
    wait_for(lambda: receipt(rid)["state"] == "created")
    order = receipt(rid)["order_id"]
    replay("checkout",rid)
    assert receipt(rid)["order_id"] == order and stock(x) == stock(y) == 9
    assert call("GET",f"{orders}/{order}",buyer)["status"] == "pending"
    call("POST",f"{orders}/{order}/pay",buyer,expected=204)
    print("PASS bounded admission, key isolation, receipt survives API restart, worker recovery and duplicate consumption")
    data = cart(buyer,addr,x,y)
    data["items"][1]["price_cents"] = 1
    rid = submit(buyer,data,"stale")["request_id"]
    wait_for(lambda: receipt(rid)["state"] == "rejected")
    assert stock(x) == stock(y) == 9 and len(call("GET","buyer/cart",buyer)["items"]) == 2
    print("PASS stale queued quote rolls back all inventory and retains selected lines")
    before = dead_count()
    compose("stop","worker")
    try:
        rid = submit(buyer,data,"fault")["request_id"]
        # Simulate a non-decodable legacy payload on this synthetic receipt.
        sql(f"UPDATE commerce.order_requests SET payload=JSON_OBJECT() WHERE id={rid}")
    finally:
        compose("restart","--no-deps","worker")
    wait_for(lambda: receipt(rid)["state"] == "review")
    assert sql(f"SELECT failures,state FROM commerce.deliveries WHERE kind='checkout' AND source_id={rid}") == "3\tdead"
    wait_for(lambda: dead_count() == before+1)
    assert stock(x) == 9
    print("PASS three failed attempts, durable review state and RabbitMQ dead letter")
    data["items"][1]["price_cents"] = 1250
    compose("stop","redis")
    try:
        oid = checkout(buyer,data,"degraded")
        assert checkout(buyer,data,"degraded") == oid
        call("POST",f"{orders}/{oid}/pay",buyer,expected=204)
        assert sql(f"SELECT COUNT(*) FROM commerce.payments WHERE order_id={oid}") == "1"
    finally:
        compose("start","redis")
    assert stock(x) == stock(y) == 8
    print("PASS Redis outage, durable replay and synchronous payment")


if __name__ == "__main__":
    assert __debug__
    contention()
    ban_cases()
    changed_cart()
    queue_cases()
