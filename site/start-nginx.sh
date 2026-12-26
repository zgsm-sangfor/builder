#!/bin/bash

#
#   在本地启动一个nginx，构建一个可供下载包的站点
#   设置cloud地址为http://localhost即可通过该站点更新软件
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

service docker start

ensure_nginx_image

# --force-recreate 让新的上传配置/用户权限在每次启动时立即生效
docker compose -f "${SCRIPT_DIR}/docker-compose.yml" up -d --force-recreate
