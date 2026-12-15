"""Run only against this project's local Compose test stack. No secret output."""
from concurrent.futures import ThreadPoolExecutor
import json
import re
import secrets
import subprocess
import time
import urllib.error
import urllib.request


def compose(*args, stdin=None):
    result = subprocess.run(["docker", "compose", *args], input=stdin, text=True,
                            capture_output=True, timeout=45)
    if result.returncode:
        raise RuntimeError("Compose test operation failed: " + args[0])
    return result.stdout.strip()


def sql(statement):
    return compose("exec", "-T", "mysql", "sh", "-c",
                   'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" mysql -N -uroot', stdin=statement)


def get_json(url):
    with urllib.request.urlopen(url, timeout=5) as response:
        return json.load(response)


def message(email, subject):
    base = "http://127.0.0.1:18025/api/v1/"
    for _ in range(40):
        for item in get_json(base + "messages?limit=100")["messages"]:
            if item["Subject"] == subject and item["To"][0]["Address"] == email:
                data = get_json(base + "message/" + item["ID"])
                return data["Text"].strip()
        time.sleep(0.1)
    raise RuntimeError("mail delivery timeout")


def request(path, body=None, token=None, method=None, key=None):
    headers = {"Content-Type": "application/json"}
    if key:
        headers["Idempotency-Key"] = key
    if token:
        headers["Authorization"] = "Bearer " + token
    payload = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request("http://127.0.0.1:18080/api/v1/" + path, payload, headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=15) as response:
            return response.status, json.loads(response.read() or b"{}")
    except urllib.error.HTTPError as exc:
        return exc.code, json.loads(exc.read() or b"{}")


def code(role, address):
    status, body = request(f"auth/{role}/codes", {"email": " " + address.upper() + " "})
    assert status == 202 and not body, ("delivery", status)
    value = message(address, f"Mall {role} verification")
    assert re.fullmatch(r"[0-9]{6}", value)
    return value


def issue(address, bound=True):
    options = [] if bound else ["-unbound"]
    assert not compose("run", "--rm", "--no-deps", "invite", "-email", address, *options)
    value = message(address, "Mall admin invitation")
    assert re.fullmatch(r"[a-f0-9]{64}", value)
    return value


def register(role, address, password, value, invite=""):
    return request(f"auth/{role}/register", dict(email=address, password=password,
                                               code=value, invite=invite))[0]


def login(role, address, password):
    return request(f"auth/{role}/login", dict(email=address, password=password))


def address():
    return secrets.token_hex(10) + "@example.test"


def main():
    assert __debug__, "Enable Python assertions"
    email = address()
    roles = ("buyer", "seller", "admin")
    passwords = {r: secrets.token_urlsafe(24) for r in roles}
    tokens = {}
    missing = address()
    assert register("admin", missing, passwords["admin"], code("admin", missing)) == 400
    assert sql(f"SELECT COUNT(*) FROM admin_auth.users WHERE email='{missing}'") == "0"
    print("PASS missing invitation rolls back account")
    invite = issue(email)
    other = address()
    assert register("admin", other, passwords["admin"], code("admin", other), invite) == 400
    for role in roles:
        otp = code(role, email)
        assert request(f"auth/{role}/codes", {"email": email})[0] == 429
        attempt = lambda: register(role, email, passwords[role], otp, invite if role == "admin" else "")
        with ThreadPoolExecutor(2) as pool:
            results = list(pool.map(lambda _: attempt(), range(2)))
        assert sorted(results) == [201, 400], ("registration", role, results)
        assert sql(f"SELECT COUNT(*) FROM {role}_auth.users WHERE email='{email}' "
                   "AND LENGTH(password_hash)=60 AND LEFT(password_hash,2)='$2'") == "1"
        status, data = login(role, email, passwords[role])
        assert status == 200 and data["role"] == role and data["expires_in"] == 900
        tokens[role] = data["access_token"]
        assert request("me", token=tokens[role])[1]["email"] == email
    print("PASS normalized shared email, separate bcrypt credentials, concurrent code redemption, cooldown")
    for role in roles:
        for target in roles:
            expected = 200 if target == role else 403
            assert request(target + "/me", token=tokens[role])[0] == expected
            if target != role:
                assert login(target, email, passwords[role]) == login(target, address(), passwords[role]) == (
                    401, {"error": "invalid_credentials"})
    assert request("me")[0] == 401
    print("PASS role matrix and uniform login errors")
    accounts = [address(), address()]
    one_use = issue(address(), bound=False)
    codes = [code("admin", a) for a in accounts]
    with ThreadPoolExecutor(2) as pool:
        def redeem(i):
            return register("admin", accounts[i], passwords["admin"], codes[i], one_use)
        results = list(pool.map(redeem, range(2)))
    assert sorted(results) == [201, 400], results
    assert sql(f"SELECT COUNT(*) FROM admin_auth.users WHERE email IN ('{accounts[0]}','{accounts[1]}')") == "1"
    expired = address()
    invalid = issue(expired)
    sql(f"UPDATE admin_auth.invites SET expires_at=UTC_TIMESTAMP()-INTERVAL 1 SECOND WHERE bound_email='{expired}'")
    assert register("admin", expired, passwords["admin"], code("admin", expired), invalid) == 400
    print("PASS bound, concurrent single-use and expired invitations")
    limited = address()
    actual = code("buyer", limited)
    for _ in range(5):
        assert register("buyer", limited, passwords["buyer"], "invalid") == 400
    assert register("buyer", limited, passwords["buyer"], actual) == 400
    print("PASS verification attempt limit")

    def code_keys():
        return set(compose("exec", "-T", "redis", "redis-cli", "--scan",
                           "--pattern", "mall:buyer:verify:*").splitlines())

    before = code_keys()
    timed = address()
    value = code("buyer", timed)
    new_keys = code_keys() - before
    assert len(new_keys) == 1
    key = new_keys.pop()
    assert 0 < int(compose("exec", "-T", "redis", "redis-cli", "ttl", key)) <= 300
    compose("exec", "-T", "redis", "redis-cli", "pexpire", key, "1")
    time.sleep(0.05)
    assert register("buyer", timed, passwords["buyer"], value) == 400
    print("PASS verification TTL and expiry")
    sql(f"UPDATE seller_auth.users SET status='banned' WHERE email='{email}'")
    assert request("me", token=tokens["seller"])[0] == 401
    assert login("seller", email, passwords["seller"])[0] == 401
    assert request("me", token=tokens["buyer"])[0] == 200
    assert request("me", token=tokens["admin"])[0] == 200
    sql(f"UPDATE seller_auth.users SET status='active' WHERE email='{email}'")
    assert request("me", token=tokens["seller"])[0] == 401
    assert login("seller", email, passwords["seller"])[0] == 200
    assert request("logout", {}, tokens["buyer"])[0] == 204
    assert request("me", token=tokens["buyer"])[0] == 401
    print("PASS authoritative account status, role isolation and logout")


if __name__ == "__main__":
    main()
