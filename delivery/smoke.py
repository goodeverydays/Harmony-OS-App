"""End-to-end synthetic smoke test. The only host-facing endpoint is TLS."""
import json
import os
import pathlib
import secrets
import ssl
import subprocess
import sys
import time
import urllib.error
import urllib.request

assert __debug__, "Run without Python optimization"
project = os.environ["COMPOSE_PROJECT_NAME"]
assert project.startswith("mall-e-")
home = pathlib.Path(os.environ["MALL_HOME"])
port = int(os.environ["TLS_PORT"])
root = f"https://127.0.0.1:{port}"
context = ssl.create_default_context(cafile=str(home / "tls/cert.pem"))
opener = urllib.request.build_opener(urllib.request.ProxyHandler({}),
                                    urllib.request.HTTPSHandler(context=context))


def dc(*args, stdin=None):
    result = subprocess.run(["docker", "compose", *sys.argv[1:], *args],
                            text=True, input=stdin, capture_output=True, timeout=50)
    if result.returncode:
        raise RuntimeError("Compose operation failed: " + args[0])
    return result.stdout.strip()


def sql(statement):
    return dc("exec", "-T", "mysql", "sh", "-c",
              'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" mysql -N -uroot', stdin=statement)


def request(method, path, token="", body=None, expect=200, key=""):
    headers = {"Content-Type": "application/json"}
    if token:
        headers["Authorization"] = "Bearer " + token
    if key:
        headers["Idempotency-Key"] = key
    payload = None if body is None else json.dumps(body).encode()
    req = urllib.request.Request(root+"/api/v1/"+path, payload, headers, method=method)
    try:
        with opener.open(req, timeout=20) as res:
            status, data = res.status, json.loads(res.read() or b"{}")
    except urllib.error.HTTPError as exc:
        status, data = exc.code, {}
    assert status == expect, (method, path, status, expect)
    return data


def mail(path):
    # Mailpit stays internal, including during tests.
    return json.loads(dc("exec", "-T", "mailpit", "wget", "-Y", "off", "-qO-",
                         "http://127.0.0.1:8025/api/v1/"+path))


def received(email, subject):
    for _ in range(12):
        for item in mail("messages?limit=40")["messages"]:
            if item["Subject"] == subject and item["To"][0]["Address"] == email:
                return mail("message/"+item["ID"])["Text"].strip()
        time.sleep(.3)
    raise TimeoutError("isolated test message missing")


def account(role):
    email = secrets.token_hex(10) + "@example.test"
    pwd = secrets.token_urlsafe(20)
    path = "auth/"+role+"/"
    invite = ""
    if role == "admin":
        dc("run", "--rm", "-T", "--no-deps", "invite", "-email", email)
        invite = received(email, "Mall admin invitation")
    request("POST", path+"codes", body=dict(email=email), expect=202)
    code = received(email, "Mall "+role+" verification")
    request("POST", path+"register", body=dict(email=email, password=pwd, code=code, invite=invite), expect=201)
    token = request("POST", path+"login", body=dict(email=email, password=pwd))["access_token"]
    me = request("GET", role+"/me", token)
    assert me["role"] == role
    return token, me["id"]


def infrastructure():
    rows = [json.loads(s) for s in dc("ps","--format","json").splitlines()]
    assert {r["Service"] for r in rows} == {"api","worker","gateway","mailpit","mysql","rabbitmq","redis"}
    for row in rows:
        assert row["Health"] == "healthy", row["Service"]
        bindings = [p for p in row.get("Publishers") or [] if p["PublishedPort"]]
        if row["Service"] == "gateway":
            assert len(bindings) == 1
            assert bindings[0]["URL"] == "127.0.0.1" and bindings[0]["PublishedPort"] == port
        else:
            assert not bindings
    with opener.open(root+"/readyz",timeout=5) as response:
        assert response.status == 204
    assert dc("exec","-T","redis","redis-cli","PING") == "PONG"
    queues = dc("exec","-T","rabbitmq","rabbitmqctl","-q","list_queues","name","consumers")
    assert "commerce.work\t1" in queues and "commerce.dead" in queues
    assert sql("""SELECT COUNT(*) FROM information_schema.TRIGGERS
     WHERE TRIGGER_SCHEMA IN ('buyer_auth','seller_auth','admin_auth')""") == "5"
    assert sql("""SELECT COUNT(*) FROM information_schema.USER_PRIVILEGES
     WHERE GRANTEE LIKE '%mall_%' AND PRIVILEGE_TYPE<>'USAGE'""") == "0"
    assert sql("""SELECT COUNT(*) FROM information_schema.SCHEMA_PRIVILEGES
     WHERE GRANTEE LIKE '%mall_%' AND GRANTEE NOT LIKE '%mall_migrate%'""") == "0"
    assert sql("""SELECT COUNT(*) FROM information_schema.TABLE_PRIVILEGES
     WHERE GRANTEE LIKE '%mall_%' AND PRIVILEGE_TYPE IN ('DROP','ALTER','CREATE','TRIGGER')""") == "0"
    assert sql("""SELECT CONCAT(TABLE_SCHEMA,'.',TABLE_NAME,':',PRIVILEGE_TYPE)
     FROM information_schema.TABLE_PRIVILEGES WHERE GRANTEE LIKE '%mall_issuer%'""") == "admin_auth.invites:INSERT"
    assert sql("""SELECT COUNT(*) FROM information_schema.COLUMN_PRIVILEGES
     WHERE GRANTEE LIKE '%mall_admin%' AND TABLE_SCHEMA='commerce'
     AND TABLE_NAME IN ('orders','seller_orders')
     AND (PRIVILEGE_TYPE<>'SELECT' OR COLUMN_NAME IN ('address','recipient','phone','tracking'))""") == "0"
    assert sql("""SELECT COUNT(*) FROM information_schema.TABLE_PRIVILEGES
     WHERE GRANTEE LIKE '%mall_admin%' AND TABLE_SCHEMA='commerce'
     AND TABLE_NAME IN ('orders','seller_orders','payments','addresses')""") == "0"
    print("PASS checked TLS, loopback-only port, seven healthy services, Redis, Rabbit consumer, SQL triggers and grants")


def run():
    infrastructure()
    buyer, _ = account("buyer")
    a, aid = account("seller")
    b, bid = account("seller")
    admin, _ = account("admin")
    request("GET","admin/accounts/seller/"+str(aid),buyer,expect=403)
    seller_email = request("GET","seller/me",a)["email"]
    assert request("GET","admin/accounts/seller/"+str(aid),admin)["email"] == seller_email
    path = "admin/accounts/seller/lookup"
    matched = request("POST",path,admin,dict(email=seller_email.upper()))
    assert matched["email"] == seller_email and matched["id"] == aid
    request("POST",path,buyer,dict(email=seller_email),expect=403)
    request("POST",path,body=dict(email=seller_email),expect=401)
    request("POST",path,admin,dict(email="*"),expect=400)
    request("POST",path,admin,dict(email=secrets.token_hex(12)+"@example.test"),expect=404)
    audit = request("GET","admin/audit?target=seller&id="+str(aid),admin)["records"]
    assert any(x["action"]=="view_account_by_email" for x in audit)
    assert all(seller_email not in x["reason"] for x in audit)
    print("PASS SMTP codes, registration, role restriction and audited exact email lookup")
    ids = []
    quotes = []
    for seller, amount in [(a,1200),(b,750)]:
        listing = dict(name=secrets.token_hex(8),category="验收",description="合成商品",stock=3,price_cents=amount)
        pid = request("POST","seller/products",seller,listing)["id"]
        ids.append(pid)
        request("POST",f"seller/products/{pid}/list",seller,expect=204)
        request("PUT",f"buyer/cart/{pid}",buyer,dict(quantity=1,selected=True),204)
        quotes.append(dict(product_id=pid,price_cents=amount,quantity=1))
    addr = request("POST","buyer/addresses",buyer,
                   dict(recipient="合成买家",phone="13800000000",detail="模拟地址",is_default=True))["id"]
    cart = request("GET","buyer/cart",buyer)
    assert cart["total_cents"] == 1950
    body = dict(address_id=addr,cart_version=cart["cart_version"],items=quotes)
    key = secrets.token_hex(18)
    rid = request("POST","buyer/order-requests",buyer,body,202,key)["request_id"]
    assert request("POST","buyer/order-requests",buyer,body,202,key)["request_id"] == rid
    for _ in range(60):
        receipt = request("GET",f"buyer/order-requests/{rid}",buyer)
        if receipt["state"] == "created":
            break
        time.sleep(.25)
    oid = receipt["order_id"]
    path = f"buyer/orders/{oid}"
    for _ in range(2):
        request("POST",path+"/pay",buyer,expect=204)
    order = request("GET",path,buyer)
    assert order["total_cents"] == 1950 and len(order["seller_orders"]) == 2
    child = next(o["id"] for o in order["seller_orders"] if o["seller_id"]==aid)
    request("GET",f"seller/orders/{child}",b,expect=404)
    request("POST",f"seller/orders/{child}/ship",a,dict(tracking="TEST"),204)
    request("POST",f"{path}/seller-orders/{child}/receive",buyer,expect=204)
    assert sql(f"SELECT COUNT(*),SUM(amount_cents) FROM commerce.payments WHERE order_id={oid}") == "1\t1950"
    print("PASS cross-store queued checkout, idempotent replay, one simulated payment, shipping and delivery")
    target = f"admin/accounts/seller/{bid}"
    assert "***" in request("GET",target,admin)["masked_email"]
    request("POST",target+"/ban",admin,dict(reason="合成验收"),204)
    request("GET","seller/orders",b,expect=401)
    for _ in range(60):
        if request("GET",path,buyer)["status"] == "partial_invalid":
            break
        time.sleep(.25)
    summary = request("GET",f"admin/orders/{oid}",admin)
    assert summary["status"]=="partial_invalid" and "address" not in summary
    assert {c["seller_id"]:c["status"] for c in summary["seller_orders"]}=={aid:"completed",bid:"invalid"}
    assert sql(f"SELECT stock FROM commerce.products WHERE id={ids[1]}")=="3"
    request("POST",target+"/unban",admin,dict(reason="验收结束"),204)
    request("POST",f"admin/products/{ids[0]}/takedown",admin,dict(reason="合成下架"),204)
    request("GET",f"products/{ids[0]}",expect=404)
    assert request("GET",f"admin/audit?target=order&id={oid}",admin)["records"]
    for token in [buyer,a,admin]:
        request("POST","logout",token,expect=204)
    print("PASS seller ban, session revocation, partial invalidation, inventory, scoped summaries, audit and takedown")
    print("Synthetic order",oid,"receipt",rid)


if __name__ == "__main__":
    run()
