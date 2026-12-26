# 配置文件，根据 config.simple.yaml 修改创建。
server:
  host: "0.0.0.0"
  port: 8080
  mode: "release"
  router:
    externalBasePath: "/user-indicator/api/v1"
    internalBasePath: "/internal/indicator/api/v1"

storage:
  type: "elasticsearch"

es:
  addresses: ["http://es:9200"]
  username: "elastic"
  password: "{{PASSWORD_ELASTIC}}"
  tls:
    enable: true
    certPath: ""
    skipVerify: true
  dataStream:
    enabled: true
    rolloverMaxAge: "30d"
    rolloverMaxSize: "50gb"
    rolloverMaxDocs: 10000000

jwtSettings:
  enable: true
  userIdField: ["displayName"]
  userNameField: ["properties", "oauth_GitHub_username"]

userIndicatorConfig:
  enable: true
  esIndex: "costrict_user_metrics_v2"
  supportedLanguages: ["javascript","python","java","c","c++","typescript","go","sql","php","rust","swift","kotlin","ruby","scala","dart","shell","bash","_","others","html","css","json","yaml","xml","dockerfile","markdown","latex"]
  supportedIndicator: ["code_accept_frequency","code_accept_lines","code_reject_frequency","code_reject_lines","code_completion_frequency","code_completion_response_time","errors_frequency","code_completion_lines"]
  stringValueIndicator:
    - name: "code_completion_frequency"
      values: ["accepted","rejected"]
    - name: "code_completion_lines"
      values: ["accepted","rejected"]
    - name: "errors_frequency"
  values: []
  processTimeOut: 5000
  batchProcessTimeOut: 10000
  maxBatchSize: 100
  maxMetricsSize: 50
  enableSyncUserInfo: false
  reportIntervalMinutes: 20

knowledgeUsageConfig:
    esIndex: "costrict_kb_usage_events_v1"
    maxBatchSize: 0
    processTimeOut: 10000

chatIndicatorConfig:
  enable: true
  esIndex: "costrict_chat_metrics_v4"
  metricsSize: 50
  processTimeOut: 5000

# 统一指标上报（v2）：启用后注册 v2 路由，并在启动时创建 esIndex 对应的数据流。
# 不配置时 enable 默认 false，costrict-admin 的 v2 指标查询会因索引不存在而报 404。
unifiedMetricsConfig:
  enable: true
  esIndex: "costrict_metrics_unified_v1"
  # 与 costrict-admin 的 user_indicator.internal_token 保持一致；
  # 留空时内部接口 fail-closed，拒绝所有请求。
  internalToken: "costrict-user-indicator-token"
  processTimeOut: 10000
  rateLimit:
    enable: false
  rollup:
    enable: false
  lifecycle:
    rawRetentionDays: 15
    queryThresholdDays: 7

# ============================================================
# 指标 Spec（口径）配置
# 主文件定义分类词表 / 标签词表与基线指标，metrics.spec.d 目录下的
# *.yaml 片段按 priority 升序合并，同名指标冲突需显式 override: true。
# 支持热更新（轮询 + SIGHUP + /internal/.../spec/reload），无需重启。
# 环境变量覆盖：METRICS_SPEC_PATH / METRICS_SPEC_DIR /
#               METRICS_SPEC_WATCH / METRICS_SPEC_FALLBACK(strict)
# ============================================================
metricsSpecConfig:
  enable: true
  path: "/app/config/metrics.spec.yaml"
  dir: 
    - "/app/config/metrics.spec.d"
  writeDir: "/app/data/metrics.spec.d"
  watch: true
  watchIntervalSeconds: 2
  failFast: false                # false：加载失败回退内置默认 Spec；true：拒绝启动

rawDumpConfig:
  enable: true
  blobStorageType: "disk"
  basePath: "./data/raw"
  allowedUAPrefix: "csc"
  maxBodySize: 10485760
  fileIndexStorageType: ""
  jsonlChunkEnabled: true

logger:
  level: "info"
  format: "json"
  output: "console"
  # filename: "logs/app.log"  # 日志文件路径
  # max_size: 100         # 单个日志文件最大大小，单位MB
  # max_backups: 5        # 保留的旧日志文件最大数量
  # max_age: 30           # 旧日志文件最多保留天数
  # compress: true        # 是否压缩旧日志文件

