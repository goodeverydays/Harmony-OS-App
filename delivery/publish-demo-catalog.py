#!/usr/bin/env python3
"""Publish synthetic filter fixtures as a signed-in seller; never writes SQL."""
import argparse
import getpass
import json
import ssl
from urllib.error import HTTPError
from urllib.parse import urlencode, urlsplit
from urllib.request import HTTPSHandler, ProxyHandler, Request, build_opener

CATALOG = """
数码配件|静音无线鼠标:59:图书馆办公 低噪 蓝牙|折叠蓝牙键盘:129:便携 平板 轻薄|七合一扩展坞:169:USB-C 网口 HDMI|可调笔记本支架:79:铝合金 折叠 桌面办公|编织快充数据线:29:USB-C 耐弯折|降噪头戴耳机:329:主动降噪 通勤
办公文具|点阵笔记本:19:手账 记录 便携|速干中性笔套装:26:备考 速干 黑色|磁吸白板:69:周计划 可擦写|桌面文件收纳架:49:A4 文件 分类|极简台历:23:月计划 桌面|可充电护眼台灯:159:学习 阅读 可调光
运动户外|不锈钢运动水壶:45:防漏 骑行 便携|快干运动毛巾:32:轻薄 健身 速干|便携折叠坐垫:25:露营 户外 防潮|弹力训练带:39:居家训练 多阻力|轻量登山杖:99:伸缩 徒步|防泼水徒步背包:199:二十升 短途户外
生活家居|抽屉式收纳盒:35:透明 可叠放 桌面|真空压缩袋:28:换季衣物 节省空间|硅胶锅铲套装:49:耐热 不伤涂层|双层玻璃杯:39:耐热 防烫|棉麻靠垫:59:沙发 可拆洗|低噪桌面风扇:109:多档 办公 散热
旅行通勤|轻量折叠伞:69:通勤 防晒 防雨|多层旅行分装袋:43:行李归类 防泼水|可折叠颈枕:79:高铁 长途 便携|轻薄电脑内胆包:89:十三寸 通勤 防震|帆布双肩包:149:上课 电脑夹层|万向轮登机箱:399:二十寸 短差
图书阅读|Go 并发练习册:59:教材 练习 协程|SQL 查询实战:49:数据库 索引 实例|Linux 命令口袋书:39:运维 速查 终端|计算机网络入门:65:TCP HTTP 图解|后端系统设计笔记:89:缓存 消息队列 服务拆分|Docker 部署手册:79:容器 Compose 云部署
"""


def fixtures():
    rows = []
    for group in CATALOG.strip().splitlines():
        category, *items = group.split("|")
        for pos, entry in enumerate(items):
            name, yuan, description = entry.split(":")
            rows.append(dict(name="【演示】" + name, category=category,
                             description=description + "。用于商城筛选演示。",
                             price_cents=int(yuan)*100, stock=0 if pos == 5 else 6 + 3*pos))
    if len(rows) != 36 or len({r["name"] for r in rows}) != 36:
        raise ValueError("Unexpected fixture count or duplicate names")
    return rows


def publish(request, owner, rows):
    existing = {}
    query = {"q": "【演示】"}
    while True:
        batch = request("/seller/products?" + urlencode(query))
        existing.update((item["name"], item) for item in batch)
        if len(batch) < 50:
            break
        query["before"] = batch[-1]["id"]

    # Refuse to overwrite items with matching names and different ownership/data.
    for record in rows:
        item = existing.get(record["name"])
        if item is not None:
            if (item["seller_id"] != owner or
                    any(item[k] != v for k, v in record.items()) or
                    item["status"] not in ("draft", "offline", "listed")):
                raise ValueError("Conflicting fixture: " + record["name"] + "; no items changed")
    created = published = already = 0
    for record in rows:
        item = existing.get(record["name"])
        if item is not None and item["status"] == "listed":
            already += 1
            continue
        if item is None:
            item = request("/seller/products", method="POST", body=record)
            created += 1
        request("/seller/products/{}/list".format(item["id"]), method="POST")
        published += 1
    return created, published, already


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument("--origin", default="https://127.0.0.1:18443")
    cli.add_argument("--ca", help="optional trusted public CA PEM; hostname checking stays enabled")
    cli.add_argument("--preview", action="store_true")
    args = cli.parse_args()
    rows = fixtures()
    if args.preview:
        print("FIXTURES={} CATEGORIES={} IN_STOCK={} OUT_OF_STOCK={}".format(
            len(rows), len({x["category"] for x in rows}),
            sum(x["stock"] > 0 for x in rows), sum(x["stock"] == 0 for x in rows)))
        return
    host = urlsplit(args.origin)
    if (host.scheme != "https" or not host.hostname or host.username or host.password or
            host.path not in ("", "/") or host.query or host.fragment):
        cli.error("--origin must be an HTTPS origin without user info, path or query")
    ctx = ssl.create_default_context()
    if args.ca:
        ctx.load_verify_locations(cafile=args.ca)
    client = build_opener(ProxyHandler({}), HTTPSHandler(context=ctx))
    token = ""

    def request(path, method="GET", body=None):
        headers = {"Accept": "application/json"}
        if token:
            headers["Authorization"] = "Bearer " + token
        if body is not None:
            headers["Content-Type"] = "application/json"
        req = Request(args.origin.rstrip("/") + "/api/v1" + path, method=method,
                      headers=headers, data=json.dumps(body).encode("utf-8") if body is not None else None)
        try:
            with client.open(req, timeout=15) as response:
                return json.loads(response.read() or b"null")
        except HTTPError as exc:
            raise RuntimeError("{} {} returned HTTP {}".format(method, path.split("?")[0], exc.code)) from None

    # Use the terminal even when this file was provided on stdin.
    with open("/dev/tty", "r") as tty:
        def prompt(label):
            print(label, end="", flush=True)
            line = tty.readline()
            if not line:
                raise ValueError("Interactive terminal required")
            return line.strip()

        email = prompt("Seller email: ")
        password = getpass.getpass("Seller password (not shown): ")
        try:
            grant = request("/auth/seller/login", method="POST", body=dict(email=email, password=password))
        finally:
            del password
        token = grant["access_token"]
        try:
            me = request("/seller/me")
            if me["role"] != "seller" or me["status"] != "active":
                raise ValueError("Not an active seller")
            if prompt("Seller #{}: type PUBLISH to list 36 demo items: ".format(me["id"])) != "PUBLISH":
                print("Cancelled; no items changed")
                return
            result = publish(request, me["id"], rows)
            print("CREATED={} PUBLISHED={} ALREADY_LISTED={}".format(*result))
        finally:
            try:
                request("/logout", method="POST")
            except (RuntimeError, OSError):
                print("Could not close the temporary session; it expires automatically.")


if __name__ == "__main__":
    try:
        main()
    except (ValueError, RuntimeError, OSError) as exc:
        raise SystemExit(str(exc))
