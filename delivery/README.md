# 单机 HTTPS 交付与恢复

这是可在授权开发机运行的独立验收栈，限合成数据。默认只发布回环 TLS 端口。没有外部 SMTP、支付通道、公共域名或生产高可用配置。开发模式仍使用根目录 `compose.yaml`，直接开放回环 API 和 Mailpit 页面。交付模式叠加本目录的配置，移除这两个端口。

## 第一次启动

从仓库根目录执行。准备 Linux 或支持 Linux 容器的开发机、Bash、Go 1.26、Docker Compose 2.24.4 以上、Python 3、OpenSSL、curl、gzip 和 sha256sum。构建机和 Docker 目标使用相同架构。实例名使用小写字母开头的短名称。首次运行使用一个新名称及未占用的回环端口。

```sh
delivery/mall proof init 18443
delivery/mall proof build
delivery/mall proof up
delivery/mall proof status
delivery/mall proof smoke
```

- `init` 生成独立的 `mall-e-proof` 项目配置，拒绝覆盖同名目录。使用 [字段示例](.env.example) 核对各密钥用途。`.secrets/mall-e-proof` 的权限为 0700。只有网关挂载其中的 tls 子目录，非 root 进程只读证书。保持父目录私有，不要将其放进构建上下文、聊天或版本库。
- `build` 编译 Linux 二进制并构建项目专用镜像。`up` 等待 MySQL，使用短时迁移容器建库和授权，再等待 Redis、RabbitMQ、邮件服务、API、Worker 和网关。成功时显示本机地址。`status` 应有七个健康服务。迁移任务完成后退出。
- 业务入口为 `https://127.0.0.1:18443/api/v1`。服务就绪时 `/readyz` 返回 204。若 Worker 或依赖尚未就绪，返回 503。网关不转发 Mailpit 管理页面。只对已授权的本机客户端提供证书公钥文件，不能分享私钥。

```sh
curl --noproxy '*' --cacert .secrets/mall-e-proof/tls/cert.pem -i https://127.0.0.1:18443/readyz
curl --noproxy '*' --cacert .secrets/mall-e-proof/tls/cert.pem https://127.0.0.1:18443/api/v1/products
```

`smoke` 会创建新的合成账号和交易，执行上架、选购、跨店排队、付款、发货、收货、脱敏审核、封禁解封和平台下架。只在隔离环境执行。验证码和邀请由脚本在内部 Mailpit 中提取，不打印。管理员维护者可用 `delivery/mall proof invite operator@example.test` 签发测试邀请。开发机手动查阅合成信件可另用[开发模式](../server/README.md)的独立邮箱，两个项目之间不共享账号或信件。

## 日常操作与升级

```sh
delivery/mall proof restart
delivery/mall proof status
delivery/mall proof backup
delivery/mall proof stop
```

`restart` 重启 API、Worker、网关，重新等待就绪。`stop` 保留普通 Compose 命名卷。后续运行 `delivery/mall proof up`，无需再次初始化。避免 `down -v` 和全局清理命令。需要外部网关、正式邮件或真机时，先完成[原生与网络检查](../docs/native.md)。

升级前记录当前提交，停止接入新流量，等待已接收请求收敛，备份并在另一实例演练还原。停止旧服务，保留实例目录和卷。切换已审查的版本后使用相同实例名执行 `build`、`up` 和 `status`。现有迁移支持重复执行，新版本涉及结构变动时须随版本新增显式迁移。不要单独替换数据库或 RabbitMQ 密码，既有卷中的账号不会因环境变量变化自动更新。回退时用原提交和对应备份在空白实例恢复，避免把旧程序直接接到新结构上。

默认测试证书有效期 30 天。续期前停用网关，在私有目录替换匹配的证书和私钥，保留 127.0.0.1 的 IP SAN，重启并用新证书核对就绪。开发证书只用于本机。

## 备份与隔离恢复

备份覆盖四个库的 InnoDB 业务数据，使用单一一致性快照。备份期间避免 DDL 和接单容量变更。账号口令哈希、订单、地址、发件箱和投递进度属于敏感数据。限制访问，异机保管时使用受控加密存储。文件旁的 SHA-256 用于校验意外损坏，无法证明来源可信。仅还原本人保管的可信备份。

```sh
file="$(delivery/mall proof backup)"
delivery/mall recover init 19443
delivery/mall recover restore proof "$file"
```

恢复目标必须没有既有容器和数据卷。脚本验证文件摘要与压缩流，创建空白 MySQL 和迁移后的表，再导入数据。输出依次为买家数、主单数、付款笔数与金额分、孤立子单数。核实结果和原备份一致且孤立子单为零后，才在隔离网络运行以下命令。

```sh
delivery/mall recover build
delivery/mall recover up
delivery/mall recover status
```

- 恢复时不复制系统数据库、数据库账户、会话、管理员邀请、验证码、Redis 缓存、邮箱或 RabbitMQ 卷。新密码和密钥由新实例生成。需要用户重新登录，管理员重新签发未使用邀请。
- 恢复后 Worker 通过 MySQL 中的发件箱与未完成投递重新发布事件。等待已发布任务的 30 秒可见性期限，复核积压、待人工复核凭证及模拟付款记录。避免原实例与恢复实例同时承接同一业务流量。
- 如校验失败或中途退出，保留现场，另取新的实例名恢复。禁用未经审核的 SQL 文件。Cloud 本次验收用了临时内存卷，不能把这种特例当作持久化存储。常规命令使用 Docker 命名卷。
