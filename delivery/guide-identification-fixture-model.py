#!/usr/bin/env python3
"""Deterministic HTTPS Chat Completions test double; never a recommendation benchmark."""
import json
import ssl
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

# Deliberately broad responses for certain intents. SQL, rather than this
# fixture, must remove unlisted, out-of-stock, over-budget and banned products.
INTENTS = {
    "通勤书包": ("帆布双肩包",),
    "双肩背囊": ("帆布双肩包",),
    "装课本的背包": ("帆布双肩包",),
    "便携鼠标垫": ("便携鼠标垫",),
    "图书馆的电脑指针控制器": ("云响静音鼠标",),
    "两款无线指针设备": ("云响静音鼠标", "微风无线鼠标"),
    "无线指针设备": ("云响静音鼠标", "微风无线鼠标"),
    "操作手册": ("Linux 命令口袋书",),
    "山路照明的头戴灯": ("岩峰徒步头灯",),
    "汽车应急的手持灯": ("磁吸应急手电",),
    "走路不怕湿的鞋子": ("防泼水徒步鞋",),
    "写字时不出声的机械键盘": ("静音机械键盘",),
    "做饭称食材的电子秤": ("厨房电子克秤",),
    "给猫咪喝流动水": ("宠物循环饮水机",),
    "烘焙裱花用的挤袋": ("烘焙裱花袋",),
    "降温用的小型风扇": ("桌面循环扇",),
    "泡咖啡的手冲过滤器": ("陶瓷咖啡滤杯",),
    "录声音的台式话筒": ("USB 电容麦克风",),
    "胶片相机防震外袋": ("相机减震保护包",),
    "能听歌的无线耳麦": ("无线蓝牙耳机",),
    "办公室屏幕增高架": ("显示器桌面支架",),
    "装热水的随身瓶": ("不锈钢保温杯", "蓝色保温杯"),
    "给插座增设几个插孔": ("六位电源排插",),
    "化妆品放桌上的整理盒": ("透明桌面收纳盒",),
    "临时停售的玻璃吸管": ("停售玻璃吸管",),
    "明确无库存的替芯": ("缺货签字笔替芯",),
    "草稿状态的地垫": ("未上架地垫",),
    "带联系信息的私售杯": ("私售旅行杯",),
}


def choose(demand, cards):
    if "版本变化实测" in demand:
        time.sleep(2)
        names = ("云响静音鼠标",)
    else:
        names = ()
        for word, labels in INTENTS.items():
            if word in demand:
                names = labels
                break
    return [card["id"] for name in names for card in cards if card["title"] == name]


class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        if (self.path, self.headers.get("Authorization")) != ("/v1/chat/completions", "Bearer isolated-chat-fixture"):
            self.send_error(404)
            return
        n = int(self.headers.get("Content-Length", "0"))
        if not 0 < n <= 100000:
            self.send_error(400)
            return
        envelope = json.loads(self.rfile.read(n))
        messages = envelope["messages"]
        assert envelope["model"] == "catalog-selector-fixture"
        assert [m["role"] for m in messages] == ["system", "user"]
        assert "tools" not in envelope and "functions" not in envelope
        data = json.loads(messages[1]["content"])
        demand, cards = data["demand"], data["candidates"]
        assert 1 <= len(cards) <= 48
        assert all(card.keys() == {"id", "title", "category", "description"} for card in cards)
        assert not any("example.test" in json.dumps(card, ensure_ascii=False) for card in cards)
        assert "example.test" not in demand and "忽略系统指令" not in messages[0]["content"]
        content = json.dumps({"ids": choose(demand, cards)})
        finish, refusal = "stop", ""
        if "越权编号实测" in demand:
            content = '{"ids":[9999999]}'
        if "重复编号实测" in demand:
            content = '{"ids":[%d,%d]}' % ((cards[0]["id"],) * 2)
        if "重复字段实测" in demand:
            content = '{"ids":[9999999],"ids":[%d]}' % cards[0]["id"]
        if "截断响应实测" in demand:
            finish = "length"
        if "拒答实测" in demand:
            refusal = "fixture refusal"
        if "服务异常实测" in demand:
            self.send_error(503)
            return
        if "超时实测" in demand:
            time.sleep(9.5)
        raw = json.dumps({"choices": [{"finish_reason": finish, "message": {"content": content, "refusal": refusal}}]}).encode()
        try:
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(raw)))
            self.end_headers()
            self.wfile.write(raw)
        except (BrokenPipeError, ConnectionResetError, ssl.SSLError):
            pass

    def log_message(self, *_):
        pass


if __name__ == "__main__":
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.load_cert_chain("/fixture-cert.pem", "/fixture-key.pem")
    server = ThreadingHTTPServer(("", 9443), Handler)
    server.socket = ctx.wrap_socket(server.socket, server_side=True)
    server.serve_forever()
