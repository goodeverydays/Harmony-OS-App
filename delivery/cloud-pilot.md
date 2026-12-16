# 鸿蒙商城：云端试部署清单

这份清单用于一台你已授权的 Linux 测试服务器。商城仍是模拟支付；试部署用合成商品和自有测试邮箱，不接真实用户或收款。不需要把本机 `.env`、数据库或卷复制上去。

## 1. 服务器和网络

- 准备 Docker Engine、Compose（至少 2.24.4）、Go 1.26、Bash、Python 3、OpenSSL、curl、gzip 和 sha256sum。使用服务器本机架构编译。
- 首轮建议从 2 vCPU / 4 GiB 开始，仅作为验收预留，不是容量保证。先检查剩余内存、磁盘、Docker 端口及镜像下载条件。
- 网关保持在服务器的 `127.0.0.1:18443`。不要公开 MySQL、Redis、RabbitMQ、Mailpit、Qdrant 或后端调试端口。远程 Qdrant 和模型需出站 HTTPS；目前 SMTP 需要出站 TCP 465。先确认云平台和防火墙允许出站。公开给鸿蒙客户端前，再配置域名、受信任的 HTTPS 证书和反向代理，并验证代理后的鉴权与限流。

## 2. 先用 Mailpit 验收基础服务

从交付源码根目录执行：

```sh
export MALL_INTEGRATIONS=off
delivery/mall staging init 18443
delivery/mall staging preflight
delivery/mall staging build
delivery/mall staging up
delivery/mall staging status
delivery/mall staging smoke
```

不要对同一实例重复 `init`。验收 `/readyz` 为 `204`；默认 `smoke` 使用合成注册、上架、结算、模拟支付、发货和收货。

```sh
curl --noproxy '*' --cacert .secrets/mall-e-staging/tls/cert.pem -i https://127.0.0.1:18443/readyz
```

默认自签证书只做回环检测，可经授权的 SSH 隧道测试；不要在应用里关证书校验，也不要把默认测试证书直接用作公网证书。

## 3. 再启用真实外部服务

把下列集成字段手动追加到服务器实例 `.secrets/mall-e-staging/.env`。保留 `init` 为云端生成的数据库、JWT、队列密钥；文件仅实例管理员可读。根目录 `.env` 不参与实例配置。

- 模型：`GUIDE_AI_ENABLED=true`、`GUIDE_API_BASE`（支持 `/embeddings` 的 HTTPS 基址）、`GUIDE_API_KEY`、`GUIDE_EMBEDDING_MODEL`、`GUIDE_EMBEDDING_DIMENSIONS`。
- 远程向量库：`GUIDE_QDRANT_URL`（HTTPS）、`GUIDE_QDRANT_API_KEY`、`GUIDE_QDRANT_COLLECTION`。给云端试部署使用独立空集合；当前实现要求与模型同维的未命名 Cosine 向量。不要指向已经含真实商品的本地或生产集合。按已选模型填写实际维度。
- 邮件：`SMTP_TEST_ONLY=false`、`SMTP_ADDR=主机名:465`、`SMTP_TLS_MODE=implicit`、`SMTP_FROM`、`SMTP_USERNAME`、`SMTP_PASSWORD`。不使用带协议前缀的地址。

```sh
export MALL_INTEGRATIONS=remote
delivery/mall staging preflight
delivery/mall staging up
delivery/mall staging status
```

`remote` 只给 API 增加外部网络，不启动本地 Qdrant。要改用同机向量库，用 `MALL_INTEGRATIONS=local`、`GUIDE_QDRANT_URL=http://qdrant:6333`，并清空 `GUIDE_QDRANT_API_KEY`；向量库无主机端口。新终端或服务启动环境里须保持相同模式。换模式前用原模式 `stop`，避免漏停可选服务。

打开真实 SMTP 后不要再跑依赖 Mailpit 的整套 `smoke`。用获授权的测试邮箱，当面验证验证码、首次注册和登录。管理员邀请 CLI 仍只支持测试邮件；上线若需要外部管理员，先另做安全签发和交付流程。

## 4. 上云验收与回退

1. 用测试卖家上架合成商品，再用测试买家显式开启语义导购。核实远程集合、商品向量写入、导购返回 `mode=semantic` 和商品命中；分别记录首次调用和已建索引的调用。首次建集合和索引可能触发 3.2 秒语义超时并安全回退，正式演示前先用测试数据提前跑通，不要把回退当语义验收。
2. 用鸿蒙模拟器或真机通过正式 HTTPS 域名复测注册、登录、商品筛选、购物车、跨店结算和模拟支付；真实支付不在此范围。若计划多人测试，先验证反向代理后的验证码和登录限流不会把所有人误判为同一来源。
3. 显式复启同一 Compose 项目并核对商品和订单留存；把加密备份放在服务器外，按 [备份与恢复说明](README.md) 在空白实例演练。Qdrant 索引可从 MySQL 重建，未包括在 MySQL 备份中。
4. 未通过则撤掉入口或用同模式 `delivery/mall staging stop`，保留卷和日志，不运行 `down -v`。升级或回滚前备份，并保留部署版本和校验值。

上云前还需要确定服务器、CPU 架构和可用的访问方式。交付包不含任何 .env、访问密钥、证书私钥或数据库备份。

## 低内存 x86_64 服务器：用预编译包

有 `prebuilt-linux-amd64/` 的交付包不需要在服务器安装 Go。确认架构是 x86_64、Docker 可用且回环端口空闲后，从仓库根目录操作：

```sh
(cd prebuilt-linux-amd64 && sha256sum -c SHA256SUMS)
export MALL_INTEGRATIONS=off
delivery/mall staging init 18443
install -m 0555 prebuilt-linux-amd64/api prebuilt-linux-amd64/invite prebuilt-linux-amd64/gateway .secrets/mall-e-staging/bin/
delivery/mall staging preflight
delivery/mall staging build-image
```

如果现有 Docker 权限不足，先由服务器管理员确认可用的部署方式；不要改 Docker 套接字的权限，不要停止现有服务。内存不足时暂不启动，不能把 swap 视作可用 RAM。完成镜像构建并得到负责人批准后，才执行前面的 `up` 和验收命令。端口 80/443 在用时，首轮保持网关回环绑定，不改现有反向代理。
