# 识别模型导购回归

这套验收用真实买家/卖家 HTTP 登录、MySQL、Redis、Mailpit 和本地 TLS 聊天接口测试替身。替身有意会选择某些数据库里不合格的商品（若错误地收到这些候选），也会返回无效编号、拒答、错误和超时。它不调用真实供应商，不安装或启动 Qdrant。结果只验证链路、过滤和故障处理，**不是模型理解能力、推荐准确率或生产压测**。

## 复跑

在 Linux 或支持 Docker Compose 的 shell，从独立仓库副本执行。以下命令只使用合成的新实例，不使用自己的商城环境文件。需要 Docker Compose 2.24.4+，因为覆盖文件使用 !override。确保测试端口 28225、28280 没有被占用。

~~~sh
repo="$(pwd -P)"
export GUIDE_QA_DIR="$(mktemp -d)"
(cd "$GUIDE_QA_DIR" && sh "$repo/init-env.sh")
openssl req -x509 -newkey rsa:2048 -sha256 -nodes -days 2 -subj /CN=model \
  -addext 'subjectAltName=DNS:model' \
  -keyout "$GUIDE_QA_DIR/fixture-key.pem" -out "$GUIDE_QA_DIR/fixture-cert.pem"
# 目录保持私有；容器内的非 root 进程需要读取合成证书。
chmod 0700 "$GUIDE_QA_DIR"
chmod 0644 "$GUIDE_QA_DIR"/fixture-*.pem
mkdir -p server/bin
(cd server && CGO_ENABLED=0 GOOS=linux GOARCH=amd64 \
  go build -buildvcs=false -trimpath -tags nomsgpack -o bin/ ./cmd/...)

dc() {
  docker compose --env-file "$GUIDE_QA_DIR/.env" -p mall-guide-identify-matrix \
    -f compose.yaml -f delivery/guide-identification-qa.compose.yaml "$@"
}
export GUIDE_QA_CHAT_ENABLED=true
dc up -d --build --wait mysql migrate redis mailpit model api
python3 -B delivery/check-guide-identification.py --state "$GUIDE_QA_DIR/client.json" --seed --round ai
python3 -B delivery/check-guide-identification.py --state "$GUIDE_QA_DIR/client.json" --round repeat
python3 -B delivery/check-guide-identification.py --state "$GUIDE_QA_DIR/client.json" --round faults
export GUIDE_QA_CHAT_ENABLED=false
dc up -d --no-deps --force-recreate --wait api
dc stop model
python3 -B delivery/check-guide-identification.py --state "$GUIDE_QA_DIR/client.json" --round off
dc stop
~~~

首轮上架 32 件合成商品（另制造缺货、下架和草稿状态），用 35 个条件组合查找。第二轮换用固定随机顺序重跑同一批查询。第三轮验证角色、编号、拒答、超时、请求限频、查询隐私、商品在模型响应前发生更新、纯预算不调用模型，以及超过小目录上限不随意取新商品凑数。最后关闭模型，检查规则查询仍可用。脚本只连接回环地址，重置的限流键仅属于有固定 Compose 项目标记的合成 Redis 容器；合成账号文件不要提交。

2026-12-17 本机隔离验收：两轮多品类各 35/35，故障和边界轮 14/14，模型关闭后规则轮 6/6。测试替身没有使用供应商额度。
