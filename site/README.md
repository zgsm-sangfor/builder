# 镜像站点（site）

基于单个 `nginx:1.31.1` 容器搭建的本地离线包下载 / 上传站点。提供三个挂载点的目录浏览、文件下载与（经认证的）WebDAV 上传，供 CoStrict 软件更新使用。

## 1. 目录与文件

| 文件 | 说明 |
| --- | --- |
| `start-nginx.sh` | 主启动脚本：校验 `users.json` 并生成运行时配置，启动 Docker 与 nginx 容器 |
| `init.sh` | 一键入口：依次执行 `install-os-firmware.sh` 与 `start-nginx.sh` |
| `install-os-firmware.sh` | 离线检测 / 安装 `docker`、`docker compose`、`jq` |
| `docker-compose.yml` | 容器定义：`nginx:1.31.1`，映射端口 80，挂载数据目录与站点文件 |
| `nginx.conf` | nginx 主配置：静态下载、目录列表、三个挂载点的上传 location |
| `index.html` | 站点首页：三个挂载点的目录浏览与下载；上传开启时显示「上传文件」入口 |
| `upload.html` | 上传页面：选择挂载点/目录、输入用户凭据、PUT 上传并显示进度 |
| `users.json` | 用户与上传配置（**唯一需要人工维护的配置**），格式见第 3 节 |
| `.mirror-runtime/` | `start-nginx.sh` 生成的运行时配置（自动生成，不要手动修改，已忽略版本控制） |
| `utils.sh` | 公共 shell 工具函数 |

数据目录位于上一级目录，通过 volume 挂进容器：

| 宿主机路径 | 容器路径 | 站点 URL |
| --- | --- | --- |
| `../packages` | `/var/www/costrict` | `http://<host>/costrict/` |
| `../images` | `/var/www/shenma-images` | `http://<host>/shenma-images/` |
| `../costrict-static` | `/var/www/costrict-static` | `http://<host>/costrict-static/` |

## 2. 启动方法

### 前置条件

- 以 **root** 运行（需要 `service docker start` 及调整数据目录属主）。
- 已安装 `docker`、`docker compose`、`jq`（缺失时先执行 `./install-os-firmware.sh`，它会在同目录 `downloads/` 中查找离线二进制）。
- 本地已有 `nginx:1.31.1` 镜像，或存在可加载的离线镜像包（按优先级依次尝试）：
  1. `../costrict-static/nginx-1.31.1-<arch>.tar`
  2. `../costrict-static/nginx-1.31.1.tar`
  3. `../images/<arch>/nginx/nginx-1.31.1.tar`
  4. `../images/nginx/nginx-1.31.1.tar`

  其中 `<arch>` 依据 `uname -m` 取 `amd64`（x86_64）或 `arm64`（aarch64）。**不要加载异构架构镜像**，否则容器会报 `exec format error`。
- 宿主机 80 端口未被占用。

### 启动

```bash
# 方式一：完整初始化（安装依赖 + 启动站点）
./init.sh

# 方式二：依赖已齐全时直接启动
./start-nginx.sh
```

脚本会先等待 Docker 守护进程就绪，再检查 / 加载 nginx 镜像，最后执行 `docker compose up -d --force-recreate`。启动成功后可访问：

- `http://<host>/`：站点首页（端口 80）
- 本机使用时即为 `http://localhost/`

### 修改配置后重启

`users.json` 修改后**重新执行一次** `./start-nginx.sh` 即可：脚本会重新生成 `.mirror-runtime/` 下的配置，并用 `--force-recreate` 重建容器，新配置立即生效。

### 停止 / 查看日志

```bash
docker compose -f docker-compose.yml down        # 停止并移除容器
docker compose -f docker-compose.yml logs -f     # 查看日志（上传访问日志输出到 stdout）
```

## 3. 设置方法（users.json）

### 3.1 配置结构

```json
{
  "upload": {
    "enabled": true,
    "maxBodySize": "0",
    "accessLog": true
  },
  "users": [
    {
      "username": "zbc",
      "passwordHash": "$apr1$faNc4c7t$3Y20A6qsc01E9Yn.Hskup1",
      "mounts": ["*"]
    }
  ]
}
```

### 3.2 upload 字段

| 字段 | 取值 | 说明 |
| --- | --- | --- |
| `enabled` | `true` / `false`，默认 `true` | 是否开放上传。`false` 时首页隐藏上传入口，三个挂载点不生成 `dav_methods`（PUT 返回 `405`） |
| `maxBodySize` | 如 `"0"`、`"2g"`、`"512m"`，默认 `"0"` | 单次上传请求体上限（nginx `client_max_body_size`）。`"0"` 表示不限制，适合上传大镜像 / 大安装包 |
| `accessLog` | `true` / `false`，默认 `true` | 是否对上传请求输出访问日志（格式 `mirror`），输出到容器 stdout |

### 3.3 users 字段

每个用户对象包含三个必填字段：

| 字段 | 说明 |
| --- | --- |
| `username` | 用户名，必须**唯一**；重复会导致脚本校验失败退出 |
| `passwordHash` | 密码哈希，**不能写明文**；nginx 的 `auth_basic_user_file` 不支持明文。建议统一使用 `$apr1$`（MD5 apr1）格式；nginx 也支持 `{SHA}`、`{SSHA}`、crypt 格式 |
| `mounts` | 允许上传的挂载点列表，取值只能是 `"costrict"`、`"shenma-images"`、`"costrict-static"` 或 `"*"`（表示全部挂载点）。空数组 `[]` 表示该用户不可上传 |

校验规则（不满足则 `start-nginx.sh` 报错退出，不启动站点）：

- 文件必须是合法 JSON；
- `username` 非空且不重复；
- `passwordHash` 非空字符串；
- `mounts` 必须是数组，元素只能是上述三个挂载点或 `"*"`；
- `upload.maxBodySize` 必须匹配 `^[0-9]+[kKmMgG]?$`。

### 3.4 生成密码哈希

密码明文不落在 users.json 中，先用工具生成 `$apr1$` 哈希，再填入 `passwordHash`：

```bash
# 方式一：openssl（任选其一）
openssl passwd -apr1                          # 交互式输入密码（不回显）
openssl passwd -apr1 'your-password'          # 命令行直接指定

# 方式二：htpasswd（apache2-utils / httpd-tools）
htpasswd -nbm uploader 'your-password'        # 输出形如 uploader:$apr1$xxxx$yyyy
```

取输出中 `username:` 之后的部分填入 `passwordHash`。同一密码每次生成的哈希不同（随机盐），属正常现象。

**添加 / 修改用户示例**：如需新增一个仅能上传 `costrict` 的用户 `ci-bot`：

```bash
openssl passwd -apr1 'ci-bot-password'
# 假设输出 $apr1$AbCdEfGh$0123456789abcdefghijklmnopqrstuv
```

编辑 `users.json`：

```json
{
  "upload": { "enabled": true, "maxBodySize": "0", "accessLog": true },
  "users": [
    { "username": "zbc", "passwordHash": "$apr1$faNc4c7t$3Y20A6qsc01E9Yn.Hskup1", "mounts": ["*"] },
    { "username": "ci-bot", "passwordHash": "$apr1$AbCdEfGh$0123456789abcdefghijklmnopqrstuv", "mounts": ["costrict"] }
  ]
}
```

删掉某个用户对象并重新执行 `./start-nginx.sh` 后，该用户立即失去上传权限（旧凭据返回 401）。

### 3.5 配置路径覆盖

默认读取脚本同目录的 `users.json`，也可通过环境变量指定其他文件：

```bash
SITE_USER_CONFIG=/path/to/users.json ./start-nginx.sh
```

### 3.6 生成的运行时文件

`start-nginx.sh` 根据 `users.json` 在 `.mirror-runtime/` 下生成：

| 文件 | 内容 |
| --- | --- |
| `config.js` | `window.MIRROR_CONFIG`：`uploadEnabled` 与挂载点列表，供 `index.html` / `upload.html` 读取 |
| `upload.d/http.conf` | `client_max_body_size`、`client_body_temp_path /var/tmp/nginx`、`log_format mirror` |
| `upload.d/<mount>.conf` | 各挂载点的 `dav_methods PUT`、`create_full_put_path on`、`dav_access`，以及 `limit_except GET HEAD OPTIONS` 内的 Basic 认证（`auth_basic_user_file` 指向对应 htpasswd） |
| `htpasswd/<mount>.htpasswd` | 该挂载点允许上传的用户，每行 `username:passwordHash`；只包含 `mounts` 命中该挂载点或 `"*"` 的用户 |

## 4. 使用方法

### 4.1 浏览器访问

- 打开 `http://localhost/`（或宿主机 IP）：
  - 首页列出三个挂载点，可逐级浏览目录、下载文件；下载**无需登录**。
  - `upload.enabled` 为 `true` 时右上角显示「上传文件」，进入 `/upload.html`（可带 `mount`、`path` 参数直接定位目标目录）。
  - 在上传页选择挂载点与目录，输入 `users.json` 中的用户名和对应明文密码，选择文件后上传；同名文件会覆盖（提示确认），页面显示进度与结果链接。

### 4.2 命令行上传（curl）

```bash
# 上传到 costrict 挂载点（自动创建不存在的子目录）
curl -u zbc:your-password -T ./file.tar http://localhost/costrict/path/to/file.tar

# 上传到 shenma-images 挂载点
curl -u zbc:your-password -T ./app.tar http://localhost/shenma-images/app/app.tar

# 无认证下载（公开只读）
curl -O http://localhost/costrict/path/to/file.tar
```

常见响应码：

| 状态码 | 含义 |
| --- | --- |
| `201 Created` | 新文件写入成功 |
| `204 No Content` | 覆盖已有文件成功 |
| `401 Unauthorized` | 未提供凭据、密码错误，或该用户不在对应挂载点的 htpasswd 中 |
| `403 Forbidden` | 目录/文件权限不足（见第 5 节属主问题），或请求方法不被允许 |
| `405 Method Not Allowed` | `upload.enabled=false` 时收到 PUT，或使用了 PUT 之外的方法（仅允许 PUT） |

### 4.3 作为 CoStrict 更新源

将待分发的包放到 `../packages`（或 `../images`、`../costrict-static`）对应路径，然后把 CoStrict 客户端的 cloud 地址设置为 `http://localhost`（或运行站点的宿主机 IP），即可通过该站点更新 / 安装软件。

### 4.4 WebDAV 客户端

`dav_methods` 仅开放 `PUT`（不提供 `DELETE`、`MKCOL`、`PROPFIND` 等），因此只适合单向上传（如 `curl`），davfs2 / rclone 等需要 PROPFIND 的客户端不可用。

## 5. 排障

| 现象 | 原因与处理 |
| --- | --- |
| `Cannot connect to the Docker daemon` / 报「未找到可用的 nginx 镜像包」 | 刚执行 `service docker start` 守护进程尚未就绪。现行脚本会轮询等待最多 30 秒；超时会明确报守护进程未就绪。若容器内无法自启 docker，改用 `systemctl start docker` 或手动启动后重试 |
| `exec /docker-entrypoint.sh: exec format error` | 加载了异构架构镜像。删除旧镜像后确认离线包与 `uname -m` 匹配，再重新执行脚本 |
| 上传返回 `403` / `500` | 数据目录属主或 WSL DrvFs 权限问题。以 root 重新执行脚本（脚本会对三个数据目录执行 `chown 101:101`），或手动执行 `chown -R 101:101 ../packages ../images ../costrict-static`。不要在 DrvFs 上改回 nginx 默认 worker 用户运行（`nginx.conf` 固定 `user root;` 正是为此） |
| 上传返回 `401` | 用户名/密码错误，或该用户 `mounts` 未包含目标挂载点；确认修改的是 `users.json` 并已重新运行 `./start-nginx.sh` |
| 上传返回 `413 Request Entity Too Large` | `upload.maxBodySize` 过小，调大（如 `"0"` 表示不限制）后重启脚本 |
| 上传返回 `405` | `upload.enabled` 为 `false`，改为 `true` 后重启脚本 |
| 首页看不到「上传文件」按钮 | 同上，`config.js` 中 `uploadEnabled` 为 `false`，检查 `users.json` 的 `upload.enabled` 并重启脚本 |
| 脚本报「未找到 jq」 | 执行 `./install-os-firmware.sh` 离线安装 jq，或在有网络机器上安装 |
