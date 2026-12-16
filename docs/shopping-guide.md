# 买家智能导购（本地调试）
买家登录后在「逛逛」点「帮我挑商品」。POST /api/v1/buyer/guide 需要买家令牌。
基础版支持关键词、品类、最高预算（输入元，内部整数分）、低价优先；仅在售、
活跃商家且有库存。不会自动扩大预算、代下单或模拟已有结果。「左右」按最高预算
处理，不放宽。商品详情沿用原入口。

## 私有配置
把根目录 .env.example 中需要的键追加到现有私有 .env，不要覆盖原数据库密钥。
启动本地联调栈：docker compose -f compose.yaml -f compose.guide.yaml --profile guide up -d --build
这是开发栈。默认不调用外部 API，不发送真实邮件。私有凭据不要提交或打印。
若需用于 delivery 版，将 compose.guide.yaml 放在 delivery/compose.yaml 之后作为最后
一个覆盖文件，并保留原本的 --env-file / 实例配置及 TLS 策略。该覆盖文件允许 API 出站。
启用 real SMTP 或语义匹配后应按需要限制主机出站、保护私有环境文件。

- 模型：GUIDE_AI_ENABLED=true，填 OpenAI 兼容 HTTPS API 基址（通常以 /v1 结尾）、
  API Key、嵌入模型名称和实际向量维度。适配器调用 /embeddings，不会调用聊天生成接口。
  Qdrant 默认走容器内部，不映射端口。远端带 API key 时必须 HTTPS；换模型或维度，
  使用新的集合名，避免旧维度冲突。演示无需先批量索引。
- 仅买家显式勾选语义匹配才会发送非私人导购文本和公开商品描述给外部模型。
  按预算和品类从 MySQL 取最多 24 个候选，Qdrant 只重排此窗口，不是全库语义搜索；
  商品改动按内容指纹更新，向量结果仍与当前 MySQL 商品可售状态核对。
  低价排序不走外部服务。失败、未配置、超时、空匹配或限流时回落规则结果；
  单买家至多每 10 秒一次外部请求链，每个服务进程最多 2 条同时执行。
- 邮件：SMTP_TEST_ONLY=false 后，填 SMTP_ADDR、SMTP_FROM、SMTP_USERNAME、
  SMTP_PASSWORD 和 SMTP_TLS_MODE（465 常用 implicit；587 常用 starttls）。
  仅在服务器证书验证成功且加密后认证，没有降级明文。服务仍保留原验证码频控。
  保留默认 true 则只发给 Mailpit 的 .test 收件人。旧的管理员邀请码 CLI 仍限定测试邮箱，不会自动改成外部邮件发送。

语义排序准确性、实际 API 配额与邮箱投递需用自己的服务验收；请先用测试环境与测试邮箱，不要输入真实买家资料。
