# Qdrant 到 AI 导购：完整链路验证

## 数据分工

- **MySQL** 决定商品是否真实、在售、卖家是否有效、库存是否大于零、是否符合品类、预算和明确的排除条件。
- **Qdrant** 仅放用于候选召回的向量、商品编号和内容指纹，不存商品正文，不做最终推荐。没启用时，小目录选取全量符合条件的商品，大目录只提供有字面证据的候选。
- **识别模型** 决定推荐哪几件、按什么顺序；它可以明确返回空。若指定“低价优先”，只对它选中的真商品按当前价格排序。后端只接受已发给模型的编号，并重新核对当前可售状态和商品版本，不会补结果。

新链路默认关闭。要启用，需配置 GUIDE_IDENTIFY_ENABLED=true 和聊天模型，另设 GUIDE_IDENTIFY_QDRANT_ENABLED=true 与独立的 GUIDE_IDENTIFY_QDRANT_COLLECTION（不要复用旧向量排序的集合）。填写原有的 GUIDE_API_BASE / GUIDE_API_KEY / GUIDE_EMBEDDING_MODEL / GUIDE_EMBEDDING_DIMENSIONS 和 GUIDE_QDRANT_URL（需要时再填写 GUIDE_QDRANT_API_KEY）；**不需要**开启旧的 GUIDE_AI_ENABLED。生产凭据只写私有实例配置，不放在仓库。Qdrant 不需要开公网端口。

在已部署的**测试实例**内，可以用 /api guide-index 刷新索引。该命令只读 MySQL，按 16 件分批写入 Qdrant，上限 512 件在售、有货、卖家有效的商品，超上限则在写入前拒绝，不会用最新一页冒充全量。缺失或指纹变化的点才更新；识别到疑似联系资料的商品不会发送给外部嵌入服务。索引不是实时同步；新增或编辑后，需要重跑。过期的点不自动物理删除，但不符合 MySQL 条件或指纹不匹配的点不会提供给模型。命令失败时可能已成功写入部分批次，修复后可重跑。索引是有上限的测试方案，不是企业目录的全量或永久同步承诺。

小候选集（符合硬条件的商品不超过 48 件）直接交给识别模型。更大的候选集才尝试 Qdrant，限取 48 个编号、再按硬条件回查，和字面候选去重后给模型最多 48 件。索引不可用、维度不兼容、结果无可用指纹等情况只用字面候选；模型不可用则返回规则结果；两者均无有效匹配时返回空。Qdrant 召回超时上限 2.3 秒，仍受整次请求的总时间限制。API 的 ranking_source=ai 指明最终由识别模型决定，candidate_source=qdrant+lexical / catalog / lexical 说明候选来源。召回不会通过连续翻页重新凑满，因此当前限制下可能有漏召回。

## 本地可复跑

先按[识别模型导购回归](guide-identification-qa.md)准备隔离环境并上架初始商品，但保持同一个专用 Compose 项目。以下命令沿用其中定义的 dc 函数与私有合成目录；模型凭据全为替身字符串。Compose 中的 Qdrant 端口 28233 仅绑定本机，用于观测合成索引；这不是生产端口配置。

~~~sh
export GUIDE_QA_CHAT_ENABLED=true GUIDE_QA_RECALL_ENABLED=true
export GUIDE_QA_QDRANT_COLLECTION=guide_recall_fixture
dc --profile recall up -d --build --wait mysql migrate redis mailpit model qdrant api
state="$GUIDE_QA_DIR/client.json"

# 用已有初始合成目录；增加 30 件噪声商品以进入大目录召回链。
python3 -B delivery/check-guide-qdrant-ai.py --state "$state" --seed-more --round seed
# 如果刚启动 Qdrant，先等待本机 28233 的健康接口可用。
dc exec -T api /api guide-index
dc exec -T api /api guide-index
for round in trace on shuffled faults; do
  python3 -B delivery/check-guide-qdrant-ai.py --state "$state" --round "$round" || exit
done

# 停真实 Qdrant、保留聊天模型，验证服务不可用时的低风险回退。
dc --profile recall stop qdrant
python3 -B delivery/check-guide-qdrant-ai.py --state "$state" --round outage
dc --profile recall up -d qdrant

# 单独造一个维度故意错误的合成集合，不改原集合。
curl --noproxy '*' -fsS -X PUT http://127.0.0.1:28233/collections/guide_recall_wrong \
  -H 'Content-Type: application/json' -d '{"vectors":{"size":8,"distance":"Cosine"}}'
export GUIDE_QA_QDRANT_COLLECTION=guide_recall_wrong
dc up -d --no-deps --force-recreate --wait api
if dc exec -T api /api guide-index; then
  echo 'ERROR: accepted a wrong-dimension index' >&2
  exit 1
fi
python3 -B delivery/check-guide-qdrant-ai.py --state "$state" --round mismatch

export GUIDE_QA_RECALL_ENABLED=false GUIDE_QA_QDRANT_COLLECTION=guide_recall_fixture
dc up -d --no-deps --force-recreate --wait api
python3 -B delivery/check-guide-qdrant-ai.py --state "$state" --round off
dc --profile recall stop
~~~

trace 期间仅篡改合成集合中的探针点，并在退出时复原。该测试故意让毛巾的向量比鼠标更近，并检查同一导购接口只按识别模型顺序返回两款鼠标；越权编号、过期指纹和超预算商品不能到达模型。此测试验证数据库与应用链路，并不验证真实嵌入或聊天模型的理解能力、推荐准确率、稳定性能或生产容量。

## 2026-12-17 独立本机验收记录

真实 Qdrant 1.20.3、MySQL 8.4 和 Redis 运行于同一个合成项目；共 62 件合成商品。首次写入 58 个向量点，立即重建写入 0 点；改动商品后重启 Qdrant，再刷新恰好写入 1 点。可核对的导购请求中，Qdrant 在三件通过硬条件的候选中的相似度次序为「运动毛巾、微风鼠标、云响鼠标」，识别模型最终只返回「云响鼠标、微风鼠标」，没有毛巾。过期指纹、越权编号和超预算商品没有发送给识别模型。

- 35 个查询条件分别以原顺序和打乱顺序各跑一轮，均为 35/35；每轮 31 项实际走 Qdrant → 识别模型，另 4 项属于较小的完整 MySQL 候选集。
- 模型故障与商品更新 8/8；超时约 8.2 秒后返回规则结果，商品在模型响应前更新时不会显示旧数据。
- 真停 Qdrant、故意选错集合维度、只关召回开关分别 6/6；错维度无法建立索引，未写入任何点。重启后完整链路再次通过。
- 关闭聊天模型时，即使遗留旧的向量排序开关，不会从启用召回的路径偷偷退回 Qdrant 最终排序。

嵌入和聊天均使用本地确定性 TLS 测试替身，未调用真实模型服务，不是线上效果或容量证明。
