#!/bin/bash

#
# start-nginx.sh - 启动本地离线包下载/上传镜像站点
#
# 作用:
#   1. 读取 users.json 中的上传配置和用户权限，校验后生成 nginx 运行时配置:
#        .mirror-runtime/config.js                 前端上传开关与挂载点列表
#        .mirror-runtime/upload.d/http.conf        client_max_body_size / 临时目录 / log_format
#        .mirror-runtime/upload.d/<mount>.conf     各挂载点的 WebDAV(PUT) 与 Basic 认证配置
#        .mirror-runtime/htpasswd/<mount>.htpasswd 各挂载点允许上传的用户与密码哈希
#   2. 确保 Docker 守护进程已启动并就绪（轮询等待，避免刚启动即调用 docker 失败）。
#   3. 确保本地存在 nginx:1.31.1 镜像，缺失时按当前 CPU 架构从离线镜像包中加载。
#   4. 使用 docker-compose.yml 启动(重建) nginx 容器，监听宿主机 80 端口:
#        http://<host>/               首页 index.html（目录浏览与下载入口）
#        http://<host>/upload.html    上传页面
#        http://<host>/costrict/      -> ../packages       (data 目录)
#        http://<host>/shenma-images/ -> ../images
#        http://<host>/costrict-static/ -> ../costrict-static
#
# 使用方法:
#   ./start-nginx.sh
#
#   - 一般通过同目录的 init.sh 调用（先安装/检测 docker、jq 等依赖再执行本脚本）。
#   - 需要 root 权限（修改数据目录属主、service docker start）。
#   - 修改 users.json 后重新执行本脚本即可生效（--force-recreate 重建容器）。
#   - 依赖: docker、docker compose、jq；无 jq 或 users.json 不合法时直接退出。
#
# 环境变量:
#   SITE_USER_CONFIG  用户配置文件路径，默认 ./users.json
#   IMAGES_BASE       离线镜像包基目录，默认 ../images（备选查找路径）
#
# 详细说明见同目录 README.md。
#
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd)"
[ -n "$SCRIPT_DIR" ] || SCRIPT_DIR="$(pwd)"

STATIC_DIR="${SCRIPT_DIR}/../costrict-static"
PACKAGES_DIR="${SCRIPT_DIR}/../packages"
SHENMA_IMAGES_DIR="${SCRIPT_DIR}/../images"

# 用户与上传权限配置文件，字段与 helm/costrict-mirror-site/values.yaml 对应：
#   upload.enabled / upload.maxBodySize / upload.accessLog / users[]
USER_CONFIG_FILE="${SITE_USER_CONFIG:-${SCRIPT_DIR}/users.json}"
RUNTIME_DIR="${SCRIPT_DIR}/.mirror-runtime"
MOUNTS=(costrict shenma-images costrict-static)

if ! command -v jq >/dev/null 2>&1; then
    echo "错误: 未找到 jq，无法解析 ${USER_CONFIG_FILE}" >&2
    exit 1
fi

if [ -f "${USER_CONFIG_FILE}" ]; then
    CONFIG_JSON="$(cat "${USER_CONFIG_FILE}")"
else
    echo "警告: 未找到 ${USER_CONFIG_FILE}，使用默认上传配置（允许上传但无用户可认证）" >&2
    CONFIG_JSON='{"upload":{"enabled":true,"maxBodySize":"0","accessLog":true},"users":[]}'
fi

if ! printf '%s' "${CONFIG_JSON}" | jq -e . >/dev/null 2>&1; then
    echo "错误: 配置文件不是合法 JSON: ${USER_CONFIG_FILE}" >&2
    exit 1
fi

if ! printf '%s' "${CONFIG_JSON}" | jq -e '
    (([.users[]?.username] | length) == ([.users[]?.username] | unique | length))
    and ((.users // []) | all(
        (.username | type == "string" and length > 0)
        and (.passwordHash | type == "string" and length > 0)
        and ((.mounts // []) | type == "array")
        and ((.mounts // []) | all(. == "*" or . == "costrict" or . == "shenma-images" or . == "costrict-static"))
    ))
' >/dev/null 2>&1; then
    echo "错误: 用户配置校验失败（检查 username、passwordHash、mounts 及用户名重复）: ${USER_CONFIG_FILE}" >&2
    exit 1
fi

UPLOAD_ENABLED="$(printf '%s' "${CONFIG_JSON}" | jq -r 'if ((.upload // {}) | .enabled) == false then "false" else "true" end')"
ACCESS_LOG_ENABLED="$(printf '%s' "${CONFIG_JSON}" | jq -r 'if ((.upload // {}) | .accessLog) == false then "false" else "true" end')"
MAX_BODY_SIZE="$(printf '%s' "${CONFIG_JSON}" | jq -r '(.upload // {}) | .maxBodySize // "0"')"
if ! printf '%s' "${MAX_BODY_SIZE}" | grep -Eq '^[0-9]+[kKmMgG]?$'; then
    echo "错误: upload.maxBodySize 非法: ${MAX_BODY_SIZE}" >&2
    exit 1
fi

mkdir -p "${RUNTIME_DIR}/upload.d" "${RUNTIME_DIR}/htpasswd"

{
    printf 'client_max_body_size %s;\n' "${MAX_BODY_SIZE}"
    printf 'client_body_temp_path /var/tmp/nginx;\n'
    cat <<'EOF'
log_format mirror '$remote_addr - $remote_user [$time_local] "$request" '
                  '$status $body_bytes_sent "$http_referer" '
                  '"$http_user_agent"';
EOF
} > "${RUNTIME_DIR}/upload.d/http.conf"

for mount in "${MOUNTS[@]}"; do
    {
        printf '# 由 start-nginx.sh 根据 %s 生成\n' "$(basename "${USER_CONFIG_FILE}")"
        if [ "${UPLOAD_ENABLED}" = "true" ]; then
            printf 'dav_methods PUT;\n'
            printf 'create_full_put_path on;\n'
            printf 'dav_access user:rw group:r all:r;\n'
            if [ "${ACCESS_LOG_ENABLED}" = "true" ]; then
                printf 'access_log /dev/stdout mirror;\n'
            fi
            printf 'limit_except GET HEAD OPTIONS {\n'
            printf '    auth_basic "CoStrict Mirror Upload";\n'
            printf '    auth_basic_user_file /etc/nginx/htpasswd/%s.htpasswd;\n' "${mount}"
            printf '}\n'
        else
            printf '# 上传功能已关闭\n'
        fi
    } > "${RUNTIME_DIR}/upload.d/${mount}.conf"

    printf '%s' "${CONFIG_JSON}" | jq -r --arg mount "${mount}" '
        (.users // [])[]
        | select(((.mounts // []) | index("*") != null) or ((.mounts // []) | index($mount) != null))
        | "\(.username):\(.passwordHash)"
    ' > "${RUNTIME_DIR}/htpasswd/${mount}.htpasswd"
done

if [ "${UPLOAD_ENABLED}" = "true" ]; then
    UPLOAD_ENABLED_JS="true"
else
    UPLOAD_ENABLED_JS="false"
fi

cat > "${RUNTIME_DIR}/config.js" <<EOF
window.MIRROR_CONFIG = {
  uploadEnabled: ${UPLOAD_ENABLED_JS},
  mounts: ["costrict", "shenma-images", "costrict-static"]
};
EOF

chmod 644 "${RUNTIME_DIR}/config.js" "${RUNTIME_DIR}/upload.d/"*.conf "${RUNTIME_DIR}/htpasswd/"*.htpasswd 2>/dev/null || true

if [ "$(id -u)" -eq 0 ]; then
    if [ "${UPLOAD_ENABLED}" = "true" ]; then
        # nginx 镜像默认 worker 为 uid/gid 101，确保数据目录（含已有子目录）可写
        for dir in "${PACKAGES_DIR}" "${SHENMA_IMAGES_DIR}" "${STATIC_DIR}"; do
            if [ -d "${dir}" ]; then
                find "${dir}" -type d -exec chown 101:101 {} + 2>/dev/null || true
            fi
        done
    fi
else
    echo "提示: 当前非 root 运行，未调整数据目录属主；若上传返回 403，请以 root 运行或执行 chown -R 101:101 ${PACKAGES_DIR} ${SHENMA_IMAGES_DIR} ${STATIC_DIR}" >&2
fi

# 依据宿主机 CPU 架构选择 nginx 镜像。
# 离线包中的 nginx 镜像按架构分别提供，若加载到异构架构镜像会导致：
#   exec /docker-entrypoint.sh: exec format error
# 本地已存在目标镜像则跳过加载，否则依次尝试候选镜像包
ensure_nginx_image() {
    local images_base="${IMAGES_BASE:-${SCRIPT_DIR}/../images}"
    local image="nginx:1.31.1"
    local arch=""
    case "$(uname -m)" in
        x86_64)        arch="amd64" ;;
        aarch64|arm64) arch="arm64" ;;
    esac

    if docker image inspect "${image}" >/dev/null 2>&1; then
        echo "镜像 ${image} 已存在，跳过加载"
        return 0
    fi

    # 候选镜像包，按优先级排列：优先按架构命名，兼容回退到旧的单架构文件名
    local tars=()
    [ -n "${arch}" ] && tars+=("${STATIC_DIR}/nginx-1.31.1-${arch}.tar")
    tars+=("${STATIC_DIR}/nginx-1.31.1.tar")
    [ -n "${arch}" ] && tars+=("${images_base}/${arch}/nginx/nginx-1.31.1.tar")
    tars+=("${images_base}/nginx/nginx-1.31.1.tar")

    local tar
    for tar in "${tars[@]}"; do
        if [ -f "${tar}" ] && docker load -i "${tar}"; then
            return 0
        fi
    done

    echo "错误: 未找到可用的 nginx 镜像包 (架构: ${arch:-unknown})" >&2
    exit 1
}

ensure_docker_running() {
    if docker info >/dev/null 2>&1; then
        return 0
    fi

    if command -v service >/dev/null 2>&1; then
        service docker start >/dev/null 2>&1 || true
    elif command -v systemctl >/dev/null 2>&1; then
        systemctl start docker >/dev/null 2>&1 || true
    fi

    # service docker start 返回时守护进程往往尚未就绪，需轮询等待
    local i
    for i in $(seq 1 30); do
        if docker info >/dev/null 2>&1; then
            return 0
        fi
        sleep 1
    done

    echo "错误: Docker 守护进程未就绪，请检查 docker 服务状态" >&2
    exit 1
}

ensure_docker_running

ensure_nginx_image

# --force-recreate 让新的上传配置/用户权限在每次启动时立即生效
docker compose -f "${SCRIPT_DIR}/docker-compose.yml" up -d --force-recreate
