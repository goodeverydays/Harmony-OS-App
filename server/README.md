# 商城服务端 · 开发模式

Go 1.26、Gin、MySQL 8.4、Redis 7.4、RabbitMQ 4.4.2 和 Mailpit。开发栈仅在本机开放 API 与测试收件箱。在线客户端通过 HTTPS 接入服务端，详见[客户端说明](../app/README.md)。

[独立 HTTPS 交付模式](../delivery/README.md)使用单独项目名、环境及数据卷。以下命令只用于开发模式。

## 本地启动

准备 Go 1.26、Make、OpenSSL、Python 3 及带 Compose v2 的 Docker。以下命令在仓库根目录执行。构建机与容器使用相同 CPU 架构。

```sh
sh init-env.sh
make -C server build
docker compose up -d --build api worker
docker compose ps -a
```

从 A/B 升级时跳过初始化，保留原有密钥和数据卷。若缺少 RabbitMQ 密钥，先在仓库根目录执行以下命令，再执行构建和启动命令。

```sh
test -f .env && { grep -q '^RABBIT_PASSWORD=' .env || printf 'RABBIT_PASSWORD=%s\n' "$(openssl rand -hex 32)" >> .env; }
```

首次运行时初始化脚本生成权限为 0600 的本地 `.env`。已有配置会阻止覆盖。复用数据卷时保留原凭据。修改 Go 后重新执行构建和启动两步。等待迁移任务以 0 退出，API 监听 `127.0.0.1:18080`，Mailpit 位于 `http://127.0.0.1:18025`。使用合成的 `.test` 邮箱，邮件由内部 SMTP 送入测试收件箱。请仅在隔离开发环境运行此栈。

## 注册与维护

使用 [OpenAPI 契约](../docs/auth.yaml) 向对应角色请求验证码、注册和登录。买家与卖家只需邮箱验证码和密码。首位及后续管理员均需维护者执行以下命令，将一次性邀请发送至指定测试收件箱。

```sh
docker compose run --rm --no-deps invite -email operator@example.test
```

邀请使用 256 位随机值，数据库仅存 SHA-256 摘要，默认绑定收件邮箱，1 小时后过期。仅在内部测试需要跨邮箱核销时使用 `-unbound`。管理员仍须完成本人邮箱验证。凭据、验证码和邀请只通过相应的认证流程传递，避免将其复制到日志或提交。

邮箱去首尾空白并转为小写，支持 ASCII 地址。密码按 UTF-8 字节计数，范围为 8 到 72 字节。验证码有效期 5 分钟，最多尝试 5 次，每个角色和邮箱每分钟可请求一次。正确验证码在尝试注册时即消耗，数据库失败后需重新申请。登录和注册分别限制每个角色邮箱每 5 分钟 10 次，同角色各操作每 IP 每分钟 60 次。令牌有效期 15 分钟，退出时撤销当前会话。封禁会使该账号的全部旧会话失效。

## 隔离与验证

迁移任务通过共享 MySQL 套接字引导建库和授权，使用 mall_migrate 账户执行表结构迁移。三个身份库各自使用独立运行账户，API 只读取与写入业务所需字段。mall_issuer 只可新增邀请。commerce 运行账户管理商品、购物车、地址、收藏、最近浏览、评价、订单和投递状态，可读取买卖家编号、状态及封禁事件，回写事件发布时间。Worker 使用此业务账户和专用消息凭据。管理账户通过掩码视图读取账号摘要，可更新账号状态及商品下架状态，按授权列只读订单摘要并写入审计。运行 API 不需要 root、迁移或邀请签发密钥。

```sh
make -C server test
python3 -B server/tests/acceptance.py
python3 -B server/tests/commerce.py
python3 -B server/tests/orders.py
python3 -B server/tests/delivery.py
docker compose stop
```

验收脚本使用当前 Compose 项目和本机回环地址，创建随机合成账号，模拟状态变化并检查数据库、Redis 和邮件。仅在本项目独立开发栈运行，避免与其他验收并发。数据保留在本地卷中。容器内运行的 Linux 二进制由主机预先编译，Docker 构建只复制两个可执行文件。

## 商品和治理

[业务接口与状态约束](../docs/commerce.md)列出了卖家商品、公开浏览、买家购物车和地址、管理员审核及封禁事件的使用方式。升级已有 A 阶段开发栈时保留原配置和数据卷，重新构建后执行 `docker compose up -d --build api worker`，等待迁移成功再验收。仅验证 B 时可单独运行 `python3 -B server/tests/commerce.py`。


## 跨店交易

[订单契约和恢复说明](../docs/orders.md)列出同步、可选排队、支付与履约路径。API 和 Worker 使用同一构建产物。Worker 仅连接内部 MySQL 和 RabbitMQ，两者均不映射主机端口。等待 Worker 连接后再运行消息测试。

`delivery.py` 专供此隔离开发栈。它会短暂停止和恢复 RabbitMQ、Redis、Worker，重启 API，临时降低接单容量并恢复原值，改变本轮合成订单凭证以验证故障处理。测试后会保留合成死信和待复核记录。不要与其他测试并行运行。
