#!/bin/bash

set -e

#
# Step 1: 调用check-update.sh检测dependency包的变更并更新版本号；
# Step 2: 调用check-build.sh检查哪些dependency包当前版本尚未构建；
#         dependency包的构建物包括：Docker镜像、前端页面包、可执行程序等；
#         若有，调用build-depends.sh进行构建（可选推送镜像），否则跳过；
#         注意：build-depends.sh的--update操作可能修改component包的配置文件（如image.env），
#         因此component包的版本递增必须在此步骤之后执行；
# Step 3: 调用gen-backend-spec.sh生成backend/system-spec.json；
# Step 4: 调用check-update.sh检测component包的变更并自动递增版本号；
# Step 5: 调用gen-manifest.sh生成costrict-system/manifest.json；
#         gen-manifest.sh可能修改了costrict-system的内容，因此再次检查并递增其版本；
# Step 6: 调用check-build.sh检查哪些component包当前版本尚未打包；
#         若有，调用build-components.sh执行--clean --pack（--pack = build/pack/index 完整流程，
#         若指定--upload则上传至云环境），否则跳过。
#
# 说明：check-update.sh 只负责更新包的版本号，不再用于获取待构建的包列表；
#       待构建的包列表统一由 check-build.sh 获取。
#

# build-costrict.sh支持以下可选参数：
#   --update [target]      检测 dependency 包变更并更新版本号（Step 1），默认不执行
#                          target 为逗号分隔的包名列表（如 "casdoor,chat-rag"），或下列值之一：
#                            all    - 检测并递增所有 enabled 依赖包
#                            auto   - 同 all（自动检测变更并递增）
#                            custom - 读取 custom.json 的 update 字段作为包名列表
#                          省略 target（仅 --update）等同于 all
#   --build <target>       指定要构建的依赖包列表（Step 2），传给 build-depends.sh 的 --packages 选项
#                          target 为逗号分隔的包名列表（如 "casdoor,chat-rag"），或下列值之一：
#                            all    - 构建所有 enabled 依赖
#                            auto   - 自动检测需要构建的依赖（默认行为，通过 check-build.sh 检测）
#                            custom - 读取 custom.json 的 build 字段作为包名列表
#   --push <ENV>           作为 --build 的子动作，指定镜像推送的环境，会传给 build-depends.sh
#                          构建镜像始终执行，此选项只控制是否推送。
#                          ENV 必须指定；支持逗号分隔的环境列表或关键字：
#                          关键字：docker（推送到 docker hub）
#                            hub（推送到 docker hub + DH_ENV_NAMES 中的所有环境）
#                            nfs（推送到 NFS_ENV_NAMES 中的所有环境）
#                            all（推送到 docker hub + DH_ENV_NAMES + NFS_ENV_NAMES 中的所有环境）
#                          环境名：具体环境名称（需在 DH_ENV_NAMES 或 NFS_ENV_NAMES 中存在）
#                          示例：--push docker, --push hub, --push nfs, --push test,prod,
#                                --push all, --push test,hub
#   --pack <target>        指定要打包的组件包列表（Step 6），传给 build-components.sh 的 --packages 选项
#                          （内部以 build-components.sh --clean --pack 执行 build/pack/index 完整流程）
#                          target 为逗号分隔的包名列表（如 "firmware,costrict-system"），或下列值之一：
#                            all    - 构建所有组件包
#                            auto   - 自动检测需要构建的组件包（默认行为，通过 check-build.sh 检测）
#                            custom - 读取 custom.json 的 pack 字段作为包名列表
#   --upload <env>         作为 --pack 的子动作，指定包上传的环境，会传给 build-components.sh
#   --version <version>    指定本次发布的 costrict-system 版本号（Step 5 中使用）
#                          指定时，在调用 gen-manifest.sh 之后，将该版本号写入
#                          components/costrict-system.json 的 version 字段，不再自动递增；
#                          未指定时，调用 check-update.sh 检测 costrict-system 变更并自动递增版本号
#   --mirror              构建离线镜像包（Step 7）：调用 build-mirror.sh 构建 costrict-mirror-{arch}.tar.gz，
#                          默认参数为 --no-images --github-first
#
# custom.json（默认路径可在环境变量 CUSTOM_JSON 覆盖）结构示例：
#   {
#     "update": ["casdoor", "chat-rag"],    # --update custom 使用
#     "build":  ["casdoor"],                # --build  custom 使用
#     "pack":   ["firmware"],               # --pack   custom 使用
#     "local":  ["smc", "costrict"]         # --local 使用的本地构建模块列表
#   }
# custom 可与普通包名混用（如 --build custom,casdoor），最终列表为两者合并去重。

source ./.env

# custom.json 文件路径：定义 update/build/pack 各自的目标包列表（custom 标记），
# 以及 --local 模式下需要本地构建的模块列表（local 字段）
# 可通过环境变量 CUSTOM_JSON 覆盖默认路径
CUSTOM_JSON="${CUSTOM_JSON:-custom.json}"

# 读取 custom.json 中指定字段的包名列表（数组 -> 逗号分隔字符串）
# 参数: $1 - 字段名（update/build/pack/local）
# 返回: 0=读取成功（可能为空串）, 1=文件不存在
custom_packages() {
    local field="$1"
    if [ ! -f "$CUSTOM_JSON" ]; then
        return 1
    fi
    jq -r --arg f "$field" '(.[$f] // []) | join(",")' "$CUSTOM_JSON" 2>/dev/null
    return 0
}

# 展开 target 中的 custom 标记：
# target 为逗号分隔的包名列表，其中 custom 会被替换为 custom.json 对应字段的包名列表，
# 最终结果去重并保持顺序。非 custom 的 target（含 all/auto）原样返回。
# 参数: $1 - 字段名（update/build/pack），$2 - 原始 target
expand_custom_target() {
    local field="$1" target="$2"
    local -a tokens=()
    IFS=',' read -ra tokens <<< "$target"

    local has_custom=false token
    for token in "${tokens[@]}"; do
        if [ "$token" = "custom" ]; then
            has_custom=true
        fi
    done
    if [ "$has_custom" = false ]; then
        echo "$target"
        return 0
    fi

    local custom_list
    if ! custom_list=$(custom_packages "$field"); then
        echo "Error: '$CUSTOM_JSON' not found; cannot resolve 'custom' for $field." >&2
        return 1
    fi
    if [ -z "$custom_list" ]; then
        echo "Error: no '$field' packages defined in '$CUSTOM_JSON'; cannot resolve 'custom'." >&2
        return 1
    fi

    # 先按出现顺序合并（custom 展开为对应字段的列表），再统一去重
    local -a merged=() custom_tokens=() result=()
    local pkg item seen
    IFS=',' read -ra custom_tokens <<< "$custom_list"
    for token in "${tokens[@]}"; do
        if [ "$token" = "custom" ]; then
            merged+=("${custom_tokens[@]}")
        else
            merged+=("$token")
        fi
    done
    for pkg in "${merged[@]}"; do
        seen=false
        for item in "${result[@]}"; do
            if [ "$item" = "$pkg" ]; then
                seen=true
                break
            fi
        done
        if [ "$seen" = false ]; then
            result+=("$pkg")
        fi
    done
    (IFS=','; echo "${result[*]}")
}

# 显示帮助信息
show_help() {
    echo "用法: $0 [选项]"
    echo ""
    echo "构建 CoStrict 系统包"
    echo ""
    echo "选项:"
    echo "  --update [target]     检测依赖包(dependency)变更并更新版本号（Step 1）"
    echo "                        默认不执行 Step 1，仅当指定此选项时才执行"
    echo "                        target 为逗号分隔的包名列表（如 \"casdoor,chat-rag\"），或："
    echo "                          all    - 检测并递增所有 enabled 依赖包"
    echo "                          auto   - 同 all（自动检测变更并递增）"
    echo "                          custom - 使用 ${CUSTOM_JSON} 的 update 字段作为包名列表"
    echo "                        省略 target（仅 --update）等同于 all"
    echo "  --build <target>      指定要构建的依赖包（Step 2）"
    echo "                        target 为逗号分隔的包名列表（如 \"casdoor,chat-rag\"），或："
    echo "                          all    - 构建所有 enabled 依赖"
    echo "                          auto   - 自动检测需要构建的依赖"
    echo "                          custom - 使用 ${CUSTOM_JSON} 的 build 字段作为包名列表"
    echo "                        custom 可与包名混用（如 \"custom,casdoor\"），结果合并去重"
    echo "                        无此选项，则无需构建依赖包"
    echo "    --push <ENV>        作为 --build 的子动作，推送镜像到指定环境 (会传递给 build-depends.sh)"
    echo "                        构建镜像始终执行，此选项只控制是否推送"
    echo "                        ENV 必须指定；支持逗号分隔的环境列表或关键字："
    echo "                        docker    - 推送到 docker hub"
    echo "                        hub       - 推送到 docker hub + DH_ENV_NAMES(${DH_ENV_NAMES[*]})"
    echo "                        nfs       - 推送到 NFS_ENV_NAMES(${NFS_ENV_NAMES[*]})"
    echo "                        all       - 推送到所有环境（docker + DH_ENV_NAMES(${DH_ENV_NAMES[*]})"
    echo "                                                          + NFS_ENV_NAMES(${NFS_ENV_NAMES[*]})）"
    echo "                        <env>     - 具体环境名称，可选范围：DH_ENV_NAMES(${DH_ENV_NAMES[*]})"
    echo "                                                          或 NFS_ENV_NAMES(${NFS_ENV_NAMES[*]})"
    echo "                        Examples: \"--push docker\", \"--push hub\", \"--push nfs\","
    echo "                                  \"--push test,prod\", \"--push all\", \"--push test,hub\""
    echo "    --local             启用本地构建模式，并将 --local 传递给"
    echo "                        check-update.sh（Step 1）和 build-depends.sh（Step 2）；"
    echo "                        此时从 ${CUSTOM_JSON} 的 local 字段读取需要本地构建的模块列表："
    echo "                        列表中的模块使用本地源码构建/检测，列表外的模块从 GitHub 获取"
    echo "                        版本列表与编译结果（未启用 --local 时，所有模块均从 GitHub 获取）"
    echo "  --pack <target>       指定要打包的组件包（Step 6）"
    echo "                        target 为逗号分隔的包名列表（如 \"firmware,costrict-system\"），或："
    echo "                          all    - 构建所有组件包"
    echo "                          auto   - 自动检测需要构建的组件包"
    echo "                          custom - 使用 ${CUSTOM_JSON} 的 pack 字段作为包名列表"
    echo "                        无此选项，则无需构建组件包"
    echo "    --upload <env>      作为 --pack 的子动作，指定包上传的环境 (会传递给 build-components.sh)"
    echo "  --version <version>   指定 costrict-system 发布版本号（Step 5）"
    echo "                        指定时，在 gen-manifest.sh 之后将该版本号写入"
    echo "                        components/costrict-system.json 的 version 字段（跳过自动递增）；"
    echo "                        未指定时，自动检测 costrict-system 变更并递增版本号"
    echo "  --mirror              构建离线镜像包（Step 7）：调用 build-mirror.sh 构建 costrict-mirror-{archs}.tar.gz"
    echo "                        默认参数为 --no-images --github-first"
    echo "  --help, -h            显示此帮助信息"
    echo ""
    echo "执行步骤:"
    echo "  1. (仅 --update) 检测 dependency 包变更并更新版本号（可指定 all/auto 或包名列表）"
    echo "  2. 检查尚未构建的 dependency 包（构建物包括 Docker 镜像、前端页面包、可执行程序等），若有则调用 build-depends.sh 构建（可选推送镜像）"
    echo "     (若指定 --build <target>，则按指定目标构建：all=全部, auto=自动检测, 或指定包名列表)"
    echo "  3. 调用 gen-backend-spec.sh 生成 backend/system-spec.json"
    echo "  4. 检测 component 包变更并自动递增版本号"
    echo "  5. 调用 gen-manifest.sh 生成系统清单，并更新 costrict-system 版本"
    echo "     (指定 --version 时写入指定版本号，否则自动递增版本号)"
    echo "  6. 检查尚未打包的 component 包，若有则调用 build-components.sh 构建、打包并索引"
    echo "     (若指定 --pack <target>，则按指定目标打包：all=全部, auto=自动检测, 或指定包名列表)"
    echo "  7. (仅 --mirror) 调用 build-mirror.sh 构建离线镜像包 costrict-mirror-{archs}.tar.gz"
    echo "     (默认参数：--no-images --github-first)"
    echo ""
    echo "示例:"
    echo "  $0                                    # 构建镜像（不推送），然后构建包"
    echo "  $0 --update                           # 先检测 dependency 变更并递增版本，再构建镜像和包"
    echo "  $0 --update all                       # 同上（显式指定 all，检测所有 enabled 依赖）"
    echo "  $0 --update casdoor,chat-rag          # 仅检测并递增指定依赖包的版本"
    echo "  $0 --update custom                    # 递增 ${CUSTOM_JSON} update 字段中的依赖包版本"
    echo "  $0 --build all                        # 跳过检查，构建所有依赖"
    echo "  $0 --build casdoor,chat-rag           # 构建指定的依赖包"
    echo "  $0 --build custom,casdoor             # 构建 ${CUSTOM_JSON} build 字段中的依赖包 + casdoor"
    echo "  $0 --build auto --push docker         # 构建镜像并推送到 docker hub"
    echo "  $0 --build auto --push hub            # 构建镜像并推送到 docker hub + DH 环境"
    echo "  $0 --build auto --push nfs            # 构建镜像并推送到 NFS 环境"
    echo "  $0 --build auto --push test,prod      # 构建镜像并推送到 test 和 prod 环境"
    echo "  $0 --build auto --push all            # 构建镜像并推送到所有环境"
    echo "  $0 --pack all                         # 跳过检查，重新打包所有组件"
    echo "  $0 --pack firmware,costrict-system    # 打包指定的组件"
    echo "  $0 --pack custom                      # 打包 ${CUSTOM_JSON} pack 字段中的组件"
    echo "  $0 --pack auto --upload prod          # 构建包并上传到 prod 环境"
    echo "  $0 --version 1.0.300                  # 以指定版本号发布 costrict-system"
    echo "  $0 --mirror                           # 构建离线镜像包 costrict-mirror.tar.gz"
    echo "  $0 --pack auto --mirror               # 构建组件包后构建离线镜像包"
    echo ""
}

# 解析参数
UPLOAD_ENV=""
PUSH_ENV=""
NEED_UPDATE=false
UPDATE_TARGET=""
NEED_LOCAL=false
NEED_MIRROR=false
BUILD_TARGET=""
PACK_TARGET=""
SYSTEM_VERSION=""

while [[ $# -gt 0 ]]; do
    case $1 in
        --push)
            PUSH_ENV="$2"
            shift 2
            ;;
        --upload)
            UPLOAD_ENV="$2"
            shift 2
            ;;
        --update)
            NEED_UPDATE=true
            # --update 支持可选 target 参数（与 --build/--pack 保持一致）：
            #   省略 target，或为 all/auto -> 处理所有 enabled 依赖包
            #   逗号分隔的包名列表           -> 仅处理指定依赖包
            if [ $# -ge 2 ] && [[ "$2" != -* ]]; then
                UPDATE_TARGET="$2"
                shift 2
            else
                UPDATE_TARGET="all"
                shift
            fi
            ;;
        --build)
            BUILD_TARGET="$2"
            shift 2
            ;;
        --pack)
            PACK_TARGET="$2"
            shift 2
            ;;
        --version)
            SYSTEM_VERSION="$2"
            shift 2
            ;;
        --local)
            NEED_LOCAL=true
            shift
            ;;
        --mirror)
            NEED_MIRROR=true
            shift
            ;;
        --help|-h)
            show_help
            exit 0
            ;;
        *)
            shift
            ;;
    esac
done

PUSH_OPT=""
if [ -n "$PUSH_ENV" ]; then
    PUSH_OPT="--push $PUSH_ENV"
fi

LOCAL_OPT=""
if [ "$NEED_LOCAL" = true ]; then
    LOCAL_OPT="--local"
fi

# --update 的包过滤选项（传给 check-update.sh 的 --packages）：
# all/auto（或省略 target）表示处理所有 enabled 依赖包，无需过滤选项；
# custom 展开为 custom.json 的 update 字段；
# 其余情况视为逗号分隔的包名列表，转换为 --packages 参数
UPDATE_OPT=""
if [ -n "$UPDATE_TARGET" ] && [ "$UPDATE_TARGET" != "all" ] && [ "$UPDATE_TARGET" != "auto" ]; then
    UPDATE_TARGET=$(expand_custom_target update "$UPDATE_TARGET") || exit 1
    if [ -z "$UPDATE_TARGET" ]; then
        echo "Error: --update target resolved to an empty package list." >&2
        exit 1
    fi
    UPDATE_OPT="--packages $UPDATE_TARGET"
fi

# --build / --pack 的 custom 标记展开：
# all/auto 保持原样交给后续分支处理；其余 target 中的 custom 替换为
# custom.json 对应字段（build/pack）的包名列表，并与显式包名合并去重
if [ -n "$BUILD_TARGET" ] && [ "$BUILD_TARGET" != "all" ] && [ "$BUILD_TARGET" != "auto" ]; then
    BUILD_TARGET=$(expand_custom_target build "$BUILD_TARGET") || exit 1
fi
if [ -n "$PACK_TARGET" ] && [ "$PACK_TARGET" != "all" ] && [ "$PACK_TARGET" != "auto" ]; then
    PACK_TARGET=$(expand_custom_target pack "$PACK_TARGET") || exit 1
fi

# 当启用 --local 时，从 custom.json 的 local 字段读取需要本地构建的模块列表
# 列表中的模块由下层脚本（check-update.sh / build-depends.sh）使用本地源码构建/检测；
# 列表外的模块从 GitHub 获取版本列表与编译结果
if [ "$NEED_LOCAL" = true ]; then
    LOCAL_PACKAGES=$(custom_packages local || true)
    if [ -z "$LOCAL_PACKAGES" ]; then
        echo "Warning: --local enabled but no 'local' packages found in '$CUSTOM_JSON';"
        echo "         no package will be built locally, all packages use remote(github) mode."
    else
        echo "--local enabled: local build packages from $CUSTOM_JSON (field 'local') = $LOCAL_PACKAGES"
    fi
fi

UPLOAD_OPT=""
if [ -n "$UPLOAD_ENV" ]; then
    UPLOAD_OPT="--upload $UPLOAD_ENV"
fi

# Step 1: 仅当 --update 为 true 时，调用check-update.sh更新dependency包的版本号
# 若 --update 指定了包名列表，则仅处理指定的依赖包；否则处理所有 enabled 依赖包
if [ "$NEED_UPDATE" = true ]; then
    echo "----------------------------------------------------------------"
    echo "Step 1: Detecting dependency changes and auto-incrementing versions..."
    echo "  target: ${UPDATE_TARGET}"
    echo "----------------------------------------------------------------"
    ./check-update.sh --update --build-type dependency $UPDATE_OPT $LOCAL_OPT
else
    echo "----------------------------------------------------------------"
    echo "--update not set, skipping Step 1 (dependency version auto-increment)..."
    echo "----------------------------------------------------------------"
fi

# Step 2: 构建依赖包
# 若 --build 未指定（BUILD_TARGET 为空），跳过依赖包构建
# 若 --build all，跳过 check-build.sh，直接构建所有 enabled 依赖
# 若 --build 指定了包名列表，跳过 check-build.sh，直接构建指定包
# 若 --build auto，先调用 check-build.sh 获取尚未构建的依赖包列表，再按需构建
if [ -z "$BUILD_TARGET" ]; then
    echo "----------------------------------------------------------------"
    echo "--build not set, skipping Step 2 (dependency package build)..."
    echo "----------------------------------------------------------------"
elif [ "$BUILD_TARGET" = "all" ]; then
    echo "----------------------------------------------------------------"
    echo "Step 2: Building all enabled dependency packages (Docker images, frontend pages, executables, etc.)..."
    echo "----------------------------------------------------------------"
    ./build-depends.sh --build --update $PUSH_OPT $LOCAL_OPT
elif [ "$BUILD_TARGET" = "auto" ]; then
    echo "----------------------------------------------------------------"
    echo "Step 2: Checking and building dependency packages (Docker images, frontend pages, executables, etc.)..."
    echo "----------------------------------------------------------------"
    # check-build.sh 以未构建包的数量作为退出码，当存在未构建包时返回非0，
    # 此处使用 '|| true' 防止 set -e 中断脚本执行
    need_build_packages=$(./check-build.sh --build-type dependency --action build || true)
    echo "Need build 'dependency' packages: $need_build_packages"

    if [ -n "$need_build_packages" ]; then
        echo "----------------------------------------------------------------"
        echo "Building depends..."
        echo "----------------------------------------------------------------"
        ./build-depends.sh --build --update $PUSH_OPT $LOCAL_OPT --packages $need_build_packages
    else
        echo "No 'dependency' packages need building, skipping..."
    fi
else
    echo "----------------------------------------------------------------"
    echo "Step 2: Building specified dependency packages: $BUILD_TARGET ..."
    echo "----------------------------------------------------------------"
    ./build-depends.sh --build --update $PUSH_OPT $LOCAL_OPT --packages $BUILD_TARGET
fi

# Step 3: 调用gen-backend-spec.sh，更新backend/system-spec.json
echo "----------------------------------------------------------------"
echo "Step 3: Generating backend system spec (backend/system-spec.json)..."
echo "----------------------------------------------------------------"
./gen-backend-spec.sh

# Step 4: 调用check-update.sh，自动递增component包的版本号
# 注意：需要在build-depends.sh之后执行，因为其--update操作可能修改component包的配置文件
echo "----------------------------------------------------------------"
echo "Step 4: Detecting component changes and auto-incrementing versions..."
echo "----------------------------------------------------------------"
./check-update.sh --update --build-type component

# Step 5: 调用gen-manifest.sh，更新costrict-system/manifest.json，更新costrict-system模块版本
echo "----------------------------------------------------------------"
echo "Step 5: Generating system manifest and re-checking costrict-system version..."
echo "----------------------------------------------------------------"
./gen-manifest.sh
# gen-manifest.sh 可能修改了costrict-system的内容：
# 若指定了 --version，则将指定版本号写入 components/costrict-system.json（构建固定发布版本）；
# 否则调用 check-update.sh 重新检查并自动递增其版本号
if [ -n "$SYSTEM_VERSION" ]; then
    echo "Setting costrict-system version to $SYSTEM_VERSION ..."
    jq --arg version "$SYSTEM_VERSION" '.version = $version' components/costrict-system.json > components/costrict-system.json.tmp
    mv components/costrict-system.json.tmp components/costrict-system.json
else
    ./check-update.sh --update --build-type component -p costrict-system
fi

# Step 6: 打包组件包
# 若 --pack 未指定（PACK_TARGET 为空），跳过组件包打包
# 若 --pack all，跳过 check-build.sh，直接构建所有组件包
# 若 --pack 指定了包名列表，跳过 check-build.sh，直接打包指定组件
# 若 --pack auto，先调用 check-build.sh 获取尚未打包的组件包列表，再按需打包
if [ -z "$PACK_TARGET" ]; then
    echo "----------------------------------------------------------------"
    echo "--pack not set, skipping Step 6 (component package build)..."
    echo "----------------------------------------------------------------"
elif [ "$PACK_TARGET" = "all" ]; then
    echo "----------------------------------------------------------------"
    echo "Step 6: Building all component packages (clean + build/pack/index full pipeline)..."
    echo "----------------------------------------------------------------"
    ./build-components.sh --clean --pack $UPLOAD_OPT
elif [ "$PACK_TARGET" = "auto" ]; then
    echo "----------------------------------------------------------------"
    echo "Step 6: Checking and building component packages (clean + build/pack/index full pipeline)..."
    echo "----------------------------------------------------------------"
    # check-build.sh 以未打包包的数量作为退出码，当存在未打包包时返回非0，
    # 此处使用 '|| true' 防止 set -e 中断脚本执行
    need_pack_packages=$(./check-build.sh --build-type component --action pack || true)
    echo "Need build 'component' packages: $need_pack_packages"

    if [ -n "$need_pack_packages" ]; then
        echo "----------------------------------------------------------------"
        echo "Building packages..."
        echo "----------------------------------------------------------------"
        ./build-components.sh --packages "$need_pack_packages" --clean --pack $UPLOAD_OPT
    else
        echo "No 'component' packages need building, skipping..."
    fi
else
    echo "----------------------------------------------------------------"
    echo "Step 6: Building specified component packages: $PACK_TARGET ..."
    echo "----------------------------------------------------------------"
    ./build-components.sh --packages "$PACK_TARGET" --clean --pack $UPLOAD_OPT
fi

# Step 7: 仅当 --mirror 为 true 时，构建离线镜像包
# 调用 build-mirror.sh 构建 costrict-mirror-{archs}.tar.gz，默认参数为 --no-images --github-first
if [ "$NEED_MIRROR" = true ]; then
    echo "----------------------------------------------------------------"
    echo "Step 7: Building offline mirror package (costrict-mirror-{archs}.tar.gz)..."
    echo "----------------------------------------------------------------"
    ./build-mirror.sh --no-images --github-first
else
    echo "----------------------------------------------------------------"
    echo "--mirror not set, skipping Step 7 (offline mirror package build)..."
    echo "----------------------------------------------------------------"
fi

echo "Build costrict completed!"
