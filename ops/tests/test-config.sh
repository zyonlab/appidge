#!/bin/sh
# ops/tests/test-config.sh —— 环境矩阵与安全保护的无网络测试。
#
# 两类断言（docs/claude-code-staging-production-free-plan.md Phase 0）：
#   [structure] 仓库结构：staging/prod 拓扑不冲突、脚本无副作用/绝对路径、ops CLI 存在且
#               保护逻辑生效——实现完成后必须全绿。
#   [gate]      真实 production 资源（Polar IDs / D1 ID / live checkout）缺失时，
#               preflight 必须 fail closed 并列出全部缺失项；用户填入真实值后自动转为
#               「preflight 通过」断言。本测试不要求真实值存在。
#
# 无网络、无 secret、不写远端。可在 macOS /bin/sh 与 Ubuntu dash 下运行。
set -u

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
cd "$ROOT"

PASS=0
FAIL=0
FAILED_LIST=""

t_pass() { PASS=$((PASS + 1)); printf 'ok   %s\n' "$1"; }
t_fail() {
  FAIL=$((FAIL + 1))
  FAILED_LIST="${FAILED_LIST}  FAIL $1
"
  printf 'FAIL %s\n' "$1"
}

# expect_ok "描述" cmd...   —— 命令退出 0 则通过
expect_ok() {
  desc=$1; shift
  if "$@" >/dev/null 2>&1; then t_pass "$desc"; else t_fail "$desc"; fi
}

# expect_fail "描述" cmd... —— 命令退出非 0 则通过
expect_fail() {
  desc=$1; shift
  if "$@" >/dev/null 2>&1; then t_fail "${desc}（预期失败但成功了）"; else t_pass "$desc"; fi
}

# 从 wrangler jsonc/toml 中提取某 env 的第一个 route pattern
jsonc_env_pattern() { # $1=file $2=envname
  awk -v env="\"$2\"" '
    index($0, env ":") { f = 1 }
    f && /"pattern"/ {
      line = $0
      sub(/.*"pattern"[^"]*"/, "", line)
      sub(/".*/, "", line)
      print line
      exit
    }' "$1"
}

toml_prod_section() { awk '/^\[env\.production/ { f = 1 } f' apps/api/wrangler.toml; }

echo "== ops/tests/test-config.sh =="
echo "repo: $ROOT"
echo

# ---------------------------------------------------------------------------
# 1. [structure] updates 拓扑：staging/prod 不得共用同一 hostname
# ---------------------------------------------------------------------------
UPD=infra/updates/wrangler.jsonc
UPD_STG=$(jsonc_env_pattern "$UPD" staging)
UPD_PRD=$(jsonc_env_pattern "$UPD" production)

[ "$UPD_STG" = "updates-staging.appidge.com" ] \
  && t_pass "updates staging route = updates-staging.appidge.com" \
  || t_fail "updates staging route = updates-staging.appidge.com（实际：${UPD_STG:-空}）"
[ "$UPD_PRD" = "updates.appidge.com" ] \
  && t_pass "updates production route = updates.appidge.com" \
  || t_fail "updates production route = updates.appidge.com（实际：${UPD_PRD:-空}）"
[ -n "$UPD_STG" ] && [ "$UPD_STG" != "$UPD_PRD" ] \
  && t_pass "updates staging/production hostname 不重复" \
  || t_fail "updates staging/production hostname 不重复"

# ---------------------------------------------------------------------------
# 2. [structure] API production route 与 D1 名称
# ---------------------------------------------------------------------------
toml_prod_section | grep -q 'pattern *= *"api\.appidge\.com"' \
  && t_pass "api wrangler.toml 有 production route api.appidge.com" \
  || t_fail "api wrangler.toml 有 production route api.appidge.com"
toml_prod_section | grep -q 'custom_domain *= *true' \
  && t_pass "api production route 是 custom_domain" \
  || t_fail "api production route 是 custom_domain"
toml_prod_section | grep -q 'database_name *= *"appidge-licensing-production"' \
  && t_pass "api production D1 名称 = appidge-licensing-production" \
  || t_fail "api production D1 名称 = appidge-licensing-production"

# web routes（不改域名，只固化现状防回归）
WEB_STG=$(jsonc_env_pattern apps/web/wrangler.jsonc staging)
[ "$WEB_STG" = "staging.appidge.com" ] \
  && t_pass "web staging route = staging.appidge.com" \
  || t_fail "web staging route = staging.appidge.com（实际：${WEB_STG:-空}）"

# ---------------------------------------------------------------------------
# 3. [structure] 发布脚本卫生：无个人绝对路径、无 AppConfig 重写、无 pbxproj 自增
# ---------------------------------------------------------------------------
REL_SCRIPTS="scripts/release-staging.sh scripts/finish-release-staging.sh scripts/verify-staging-update.sh scripts/archive-and-notarize.sh scripts/reset-local-state.sh"

# 本机状态清空脚本：破坏性，必须默认 dry-run（只有显式 --apply 才真删），且语法可解析。
expect_ok "reset-local-state.sh 语法可解析" \
  sh -n scripts/reset-local-state.sh
expect_ok "reset-local-state.sh 默认 dry-run（无 --apply 时不删任何东西）" \
  sh -c 'out=$(sh scripts/reset-local-state.sh 2>&1) || exit 1
         printf "%s" "$out" | grep -q "dry-run" || exit 1
         printf "%s" "$out" | grep -q "^  删除" && exit 1
         exit 0'
# 清空必须覆盖试用**双**锚点：只删一处仍会判定「已开始试用」，全新安装测试就是假的。
expect_ok "reset-local-state.sh 覆盖试用双锚点（文件 + 钥匙串）" \
  sh -c 'grep -q "trial-anchor.json" scripts/reset-local-state.sh &&
         grep -q "com.appidge.trial" scripts/reset-local-state.sh'
# 绝不允许整文件删系统级 NE 配置——那会连带毁掉其它 app（如 Proxifier）的 VPN 配置。
expect_fail "reset-local-state.sh 不整文件删系统级 networkextension 配置" \
  grep -E '^[^#]*rm .*com\.apple\.networkextension' scripts/reset-local-state.sh
expect_fail "发布脚本不含 /Users/admin 个人绝对路径" \
  grep -l '/Users/admin' $REL_SCRIPTS
expect_fail "release 脚本不再重写 Config/AppConfig.xcconfig" \
  grep -E 'cat > .*AppConfig\.xcconfig' scripts/release-staging.sh scripts/finish-release-staging.sh
expect_fail "archive 脚本不再 sed -i 自增 CURRENT_PROJECT_VERSION" \
  grep -E 'sed -i.*CURRENT_PROJECT_VERSION' scripts/archive-and-notarize.sh
expect_ok "archive 脚本要求 APPIDGE_BUILD_NUMBER" \
  grep -q 'APPIDGE_BUILD_NUMBER' scripts/archive-and-notarize.sh
expect_ok "archive 脚本显式传 CURRENT_PROJECT_VERSION 给 xcodebuild" \
  grep -q 'CURRENT_PROJECT_VERSION=' scripts/archive-and-notarize.sh

# 回归：仅「文件里出现过这个变量名」不足以证明它真被注入进 xcodebuild——
# SITE_BASE_URL / TRIAL_DURATION_DAYS 曾被 ops 导出并断言，却从未传给 xcodebuild，
# 导致 staging 包静默拿到 AppConfig.xcconfig 里的 production 默认值。断言注入本身。
archive_xcodebuild_block() {
  awk '/^xcodebuild -scheme App .*archive/ {inb=1} inb {print} inb && !/\\$/ {inb=0}' \
    scripts/archive-and-notarize.sh
}
for k in LICENSE_API_BASE_URL LICENSE_CHECKOUT_URL SPARKLE_FEED_URL SITE_BASE_URL TRIAL_DURATION_DAYS; do
  archive_xcodebuild_block | grep -q "^  *$k=" \
    && t_pass "archive 脚本把 $k 传给 xcodebuild archive" \
    || t_fail "archive 脚本把 $k 传给 xcodebuild archive"
done

# 回归：appcast build 号检查必须兼容 generate_appcast 实际产出的元素形式
# <sparkle:version>N</sparkle:version>；只认属性形式会让发布链在自己刚生成的 feed 上误报
# （882b02d 已为 feed_max_build 修过同一处，check_appcast_consistency / smoke 当时漏改）。
expect_fail "appcast build 检查不再只认属性形式 sparkle:version=\"N\"" \
  grep -nE 'grep -q "sparkle:version=\\\\"\$BUILD_NUMBER' ops/bin/appidge-ops
expect_ok "appcast build 检查兼容元素形式 <sparkle:version>N</>" \
  grep -q '<sparkle:version>\$2</sparkle:version>' ops/bin/appidge-ops

# 回归：prepare-updates 必须可重复执行（CLAUDE.md §5.6）。上一次留下的 appidge-latest.dmg
# 会让 generate_appcast 报 "Duplicate update archives" —— 生成前必须先清掉。
expect_ok "prepare-updates 生成 appcast 前清理上一次的 appidge-latest.dmg" \
  grep -q 'rm -f "\$RELEASE_DIR/appidge-latest.dmg"' ops/bin/appidge-ops

# 回归：App 内购买入口默认值不得指向已撤的 /pricing 独立页（会 404）。
expect_fail "archive 脚本默认 LICENSE_CHECKOUT_URL 不是会 404 的 /pricing" \
  grep -E 'LICENSE_CHECKOUT_URL="\$\{LICENSE_CHECKOUT_URL:-https://appidge\.com/pricing\}"' \
    scripts/archive-and-notarize.sh
expect_fail "AppConfig.xcconfig 默认 LICENSE_CHECKOUT_URL 不是会 404 的 /pricing" \
  grep -E '^LICENSE_CHECKOUT_URL *=.*/pricing$' Config/AppConfig.xcconfig
expect_fail "verify-staging-update.sh 默认 feed 不再是 production updates 域" \
  grep -E 'FEED="?https://updates\.appidge\.com' scripts/verify-staging-update.sh

# 兼容 wrapper：必须已改造为指向 ops/bin/appidge-ops 的 wrapper，且无参数运行只显示
# 用法并退出非零（防误发布）。⚠️ 安全约束：旧版脚本是全量发布脚本（写配置/签名/部署），
# 绝不能在测试里执行——只有确认是 wrapper（含 appidge-ops 引用）后才实际运行。
for w in scripts/release-staging.sh scripts/finish-release-staging.sh; do
  if grep -q 'appidge-ops' "$w" 2>/dev/null; then
    t_pass "$w 已是 appidge-ops 兼容 wrapper"
    expect_fail "$w 无参数运行退出非零（wrapper 用法提示）" sh "$w"
  else
    t_fail "$w 已是 appidge-ops 兼容 wrapper（未改造，跳过执行以防误发布）"
  fi
done

# ---------------------------------------------------------------------------
# 4. [structure] ops 目录：conf / lib / CLI 存在且语法正确
# ---------------------------------------------------------------------------
for f in ops/environments/staging.conf ops/environments/production.conf \
         ops/lib/common.sh ops/bin/appidge-ops; do
  [ -f "$f" ] && t_pass "存在 $f" || t_fail "存在 $f"
done
for f in ops/lib/common.sh ops/bin/appidge-ops $REL_SCRIPTS; do
  [ -f "$f" ] || continue
  expect_ok "sh -n $f" sh -n "$f"
done

# ---------------------------------------------------------------------------
# 5. [structure] 环境配置契约：allowlist keys、环境匹配、URL 规则
# ---------------------------------------------------------------------------
ALLOW_KEYS='APPIDGE_ENVIRONMENT PUBLIC_SITE_URL PUBLIC_POLAR_CHECKOUT_URL PUBLIC_API_BASE_URL PUBLIC_DOWNLOAD_URL LICENSE_API_BASE_URL LICENSE_CHECKOUT_URL SPARKLE_FEED_URL SITE_BASE_URL TRIAL_DURATION_DAYS API_D1_DATABASE_NAME LEGACY_DMG_NAME LEGACY_DMG_SHA256'

conf_keys() { grep -E '^[A-Z_]+=' "$1" | cut -d= -f1; }
conf_get() { # $1=file $2=key —— 在纯净子 shell 里 source 后取值
  sh -c "set -eu; . '$1'; printf '%s' \"\${$2:-}\"" 2>/dev/null
}

for env in staging production; do
  conf="ops/environments/$env.conf"
  [ -f "$conf" ] || continue

  expect_ok "$conf 可被 POSIX sh source" sh -c ". '$conf'"

  extra=""
  for k in $(conf_keys "$conf"); do
    case " $ALLOW_KEYS " in
      *" $k "*) ;;
      *) extra="$extra $k" ;;
    esac
  done
  [ -z "$extra" ] && t_pass "$conf 只含 allowlist keys" \
    || t_fail "$conf 只含 allowlist keys（多出：${extra}）"

  missing=""
  for k in $ALLOW_KEYS; do
    grep -q "^$k=" "$conf" || missing="$missing $k"
  done
  [ -z "$missing" ] && t_pass "$conf 含全部 allowlist keys" \
    || t_fail "$conf 含全部 allowlist keys（缺：${missing}）"

  [ "$(conf_get "$conf" APPIDGE_ENVIRONMENT)" = "$env" ] \
    && t_pass "$conf APPIDGE_ENVIRONMENT=$env" \
    || t_fail "$conf APPIDGE_ENVIRONMENT=$env"

  # 所有 URL 必须 HTTPS（REQUIRED_* 占位除外——由 preflight 拦截）
  bad_url=""
  for k in PUBLIC_SITE_URL PUBLIC_POLAR_CHECKOUT_URL PUBLIC_API_BASE_URL \
           PUBLIC_DOWNLOAD_URL LICENSE_API_BASE_URL LICENSE_CHECKOUT_URL SPARKLE_FEED_URL; do
    v=$(conf_get "$conf" "$k")
    case "$v" in
      REQUIRED_*|'') ;;               # 占位/缺失交给 preflight 处理
      https://*) ;;
      *) bad_url="$bad_url $k" ;;
    esac
  done
  [ -z "$bad_url" ] && t_pass "$conf 所有 URL 均为 HTTPS 或 REQUIRED_ 占位" \
    || t_fail "$conf 所有 URL 均为 HTTPS 或 REQUIRED_ 占位（违规：${bad_url}）"
done

# staging conf 专项：appidge 域 URL 必须落在 staging hostname
SC=ops/environments/staging.conf
if [ -f "$SC" ]; then
  case "$(conf_get "$SC" PUBLIC_SITE_URL)" in
    https://staging.appidge.com*) t_pass "staging PUBLIC_SITE_URL 用 staging.appidge.com" ;;
    *) t_fail "staging PUBLIC_SITE_URL 用 staging.appidge.com" ;;
  esac
  case "$(conf_get "$SC" LICENSE_API_BASE_URL)" in
    https://api-staging.appidge.com*) t_pass "staging LICENSE_API_BASE_URL 用 api-staging" ;;
    *) t_fail "staging LICENSE_API_BASE_URL 用 api-staging" ;;
  esac
  case "$(conf_get "$SC" SPARKLE_FEED_URL)" in
    https://updates-staging.appidge.com/*) t_pass "staging SPARKLE_FEED_URL 用 updates-staging" ;;
    *) t_fail "staging SPARKLE_FEED_URL 用 updates-staging" ;;
  esac
  [ "$(conf_get "$SC" API_D1_DATABASE_NAME)" = "appidge-licensing-staging" ] \
    && t_pass "staging D1 名称 = appidge-licensing-staging" \
    || t_fail "staging D1 名称 = appidge-licensing-staging"
  case "$(conf_get "$SC" PUBLIC_POLAR_CHECKOUT_URL)" in
    https://www.creem.io/test/*|https://creem.io/test/*)
      t_pass "staging checkout 是 Creem test 支付链接" ;;
    *) t_fail "staging checkout 是 Creem test 支付链接" ;;
  esac
  # App 内「购买」走官网锚点（保留 App→官网间接层：换支付链接不必重发 App）。
  # 单页信息架构下 /pricing 已撤（aef5a5d），落地页是首页 #pricing 锚点。
  [ "$(conf_get "$SC" LICENSE_CHECKOUT_URL)" = 'https://staging.appidge.com/#pricing' ] \
    && t_pass "staging LICENSE_CHECKOUT_URL = staging.appidge.com/#pricing" \
    || t_fail "staging LICENSE_CHECKOUT_URL = staging.appidge.com/#pricing"
fi

# production conf 专项：不得包含 staging/sandbox/localhost/.invalid/PLACEHOLDER
PC=ops/environments/production.conf
if [ -f "$PC" ]; then
  bad=""
  for k in PUBLIC_SITE_URL PUBLIC_API_BASE_URL PUBLIC_DOWNLOAD_URL \
           LICENSE_API_BASE_URL LICENSE_CHECKOUT_URL SPARKLE_FEED_URL; do
    v=$(conf_get "$PC" "$k")
    case "$v" in
      *staging*|*sandbox*|*localhost*|*.invalid*|*PLACEHOLDER*) bad="$bad $k" ;;
    esac
  done
  [ -z "$bad" ] && t_pass "production conf 无 staging/sandbox/localhost/.invalid/PLACEHOLDER" \
    || t_fail "production conf 无 staging/sandbox/localhost/.invalid/PLACEHOLDER（违规：${bad}）"
  [ "$(conf_get "$PC" API_D1_DATABASE_NAME)" = "appidge-licensing-production" ] \
    && t_pass "production D1 名称 = appidge-licensing-production" \
    || t_fail "production D1 名称 = appidge-licensing-production"
fi

# ---------------------------------------------------------------------------
# 5b. [structure] SITE_BASE_URL / TRIAL_DURATION_DAYS 注入键契约
#     （构建期注入 App Info.plist；键名 App UI 依赖，值必须按环境正确且不交叉）
# ---------------------------------------------------------------------------
url_host() { printf '%s' "$1" | sed -e 's|^[a-z]*://||' -e 's|[/:].*$||'; }

for env in staging production; do
  conf="ops/environments/$env.conf"
  [ -f "$conf" ] || continue

  # 两键必须声明
  grep -q '^SITE_BASE_URL=' "$conf" \
    && t_pass "$conf 声明 SITE_BASE_URL" || t_fail "$conf 声明 SITE_BASE_URL"
  grep -q '^TRIAL_DURATION_DAYS=' "$conf" \
    && t_pass "$conf 声明 TRIAL_DURATION_DAYS" || t_fail "$conf 声明 TRIAL_DURATION_DAYS"

  sbu=$(conf_get "$conf" SITE_BASE_URL)
  psu=$(conf_get "$conf" PUBLIC_SITE_URL)
  tdd=$(conf_get "$conf" TRIAL_DURATION_DAYS)

  # SITE_BASE_URL 必须 HTTPS
  case "$sbu" in
    https://*) t_pass "$conf SITE_BASE_URL 是 HTTPS" ;;
    *) t_fail "$conf SITE_BASE_URL 是 HTTPS（实际：${sbu:-空}）" ;;
  esac

  # SITE_BASE_URL 必须与 PUBLIC_SITE_URL 同源（防环境交叉）
  [ "$(url_host "$sbu")" = "$(url_host "$psu")" ] \
    && t_pass "$conf SITE_BASE_URL 与 PUBLIC_SITE_URL 同源" \
    || t_fail "$conf SITE_BASE_URL 与 PUBLIC_SITE_URL 同源（$(url_host "$sbu") ≠ $(url_host "$psu")）"

  # TRIAL_DURATION_DAYS 必须是正整数
  case "$tdd" in
    ''|*[!0-9]*|0) t_fail "$conf TRIAL_DURATION_DAYS 是正整数（实际：${tdd:-空}）" ;;
    *) t_pass "$conf TRIAL_DURATION_DAYS 是正整数" ;;
  esac
done

# staging 专项：site 用 staging 域
case "$(conf_get "$SC" SITE_BASE_URL)" in
  https://staging.appidge.com*) t_pass "staging SITE_BASE_URL 用 staging.appidge.com" ;;
  *) t_fail "staging SITE_BASE_URL 用 staging.appidge.com" ;;
esac
# production 专项：site 用裸域、trial 固定 7
[ "$(url_host "$(conf_get "$PC" SITE_BASE_URL)")" = "appidge.com" ] \
  && t_pass "production SITE_BASE_URL 用裸域 appidge.com" \
  || t_fail "production SITE_BASE_URL 用裸域 appidge.com"
[ "$(conf_get "$PC" TRIAL_DURATION_DAYS)" = "7" ] \
  && t_pass "production TRIAL_DURATION_DAYS = 7" \
  || t_fail "production TRIAL_DURATION_DAYS = 7"

# conf 不得包含 secret 形态的值（token/secret/pepper 关键字）
expect_fail "ops/environments 不含 secret 形态键值" \
  grep -riE '(access_token|webhook_secret|hmac_pepper|api_key|polar_oat_|whsec_)' ops/environments
# Creem API key 形态（小写前缀 creem_test_/creem_live_；大小写敏感，避免误伤
# REQUIRED_CREEM_LIVE_CHECKOUT_URL 这类大写占位名）
expect_fail "ops/environments 不含 creem_test_/creem_live_ key 形态" \
  grep -rE '(creem_test_|creem_live_)[A-Za-z0-9]' ops/environments

# ---------------------------------------------------------------------------
# 6. [structure] CLI 行为与安全保护（存在 CLI 才测）
# ---------------------------------------------------------------------------
CLI=ops/bin/appidge-ops
if [ -x "$CLI" ]; then
  expect_fail "appidge-ops 无参数退出非零" "$CLI"
  expect_fail "appidge-ops 未知环境退出非零" "$CLI" show-config nosuchenv
  expect_ok  "appidge-ops show-config staging" "$CLI" show-config staging

  # production 三重保护：guard 必须在任何远端/耗时操作之前 fail closed
  out=$("$CLI" deploy-api production --apply 2>&1); rc=$?
  if [ $rc -ne 0 ] && printf '%s' "$out" | grep -q 'confirm-production'; then
    t_pass "production --apply 缺 --confirm-production 被拒"
  else
    t_fail "production --apply 缺 --confirm-production 被拒"
  fi
  out=$("$CLI" deploy-api production --apply --confirm-production 2>&1); rc=$?
  if [ $rc -ne 0 ] && printf '%s' "$out" | grep -q 'APPIDGE_PRODUCTION_APPROVED'; then
    t_pass "production 缺 APPIDGE_PRODUCTION_APPROVED=YES 被拒"
  else
    t_fail "production 缺 APPIDGE_PRODUCTION_APPROVED=YES 被拒"
  fi
  out=$(APPIDGE_PRODUCTION_APPROVED=NO "$CLI" migrate-api production --apply --confirm-production 2>&1); rc=$?
  if [ $rc -ne 0 ]; then
    t_pass "APPIDGE_PRODUCTION_APPROVED=NO 仍被拒（必须精确 =YES）"
  else
    t_fail "APPIDGE_PRODUCTION_APPROVED=NO 仍被拒（必须精确 =YES）"
  fi

  # plan 是只读的：不得改动 tracked 文件
  before=$(git status --porcelain)
  "$CLI" plan staging >/dev/null 2>&1
  after=$(git status --porcelain)
  [ "$before" = "$after" ] && t_pass "plan staging 不改动工作区" || t_fail "plan staging 不改动工作区"

  # ------------------------------------------------------------------
  # [gate] production preflight：占位存在 ⇒ 必须 fail closed 且逐项列出；
  #        真实值填入后 ⇒ 本地 preflight 必须通过（结构不阻塞）。
  # ------------------------------------------------------------------
  # 只看「赋值行的值」，不看注释：两个文件都保留着解释 REQUIRED_ 闸门语义的注释，
  # 用全文 grep 会在真实值回填后仍误判成占位，把本该转入「已填必须通过」的分支钉死在失败上。
  has_placeholder=0
  toml_prod_section | grep -E '^[A-Za-z_]+ *= *"' \
    | grep -qE 'PLACEHOLDER|REQUIRED_|00000000-0000-0000-0000-000000000000' && has_placeholder=1
  grep -E '^[A-Za-z_][A-Za-z0-9_]*=' "$PC" 2>/dev/null | grep -q 'REQUIRED_' && has_placeholder=1

  pf_out=$("$CLI" preflight production 2>&1); pf_rc=$?
  if [ "$has_placeholder" = 1 ]; then
    if [ $pf_rc -ne 0 ]; then
      t_pass "production preflight 因占位 fail closed"
    else
      t_fail "production preflight 因占位 fail closed（占位存在却通过了）"
    fi
    n=$(printf '%s\n' "$pf_out" | grep -c 'PREFLIGHT-FAIL:')
    [ "$n" -ge 1 ] && t_pass "production preflight 逐项列出全部缺失（$n 项 ≥ 1）" \
      || t_fail "production preflight 逐项列出全部缺失（只有 $n 项）"
    # 只断言「仍是占位」的项被列出——真实值已回填的项（如 2026-07-24 起的 D1 id）不得再被要求缺失。
    for item in CREEM_PRODUCT_ID; do
      if toml_prod_section | grep -qE "${item}.*(PLACEHOLDER|REQUIRED_)"; then
        printf '%s\n' "$pf_out" | grep -q "$item" \
          && t_pass "production preflight 缺失项含 $item" \
          || t_fail "production preflight 缺失项含 $item"
      fi
    done
    if toml_prod_section | grep -q '00000000-0000-0000-0000-000000000000'; then
      printf '%s\n' "$pf_out" | grep -q 'database_id' \
        && t_pass "production preflight 缺失项含 database_id" \
        || t_fail "production preflight 缺失项含 database_id"
    fi
    if grep -q 'REQUIRED_' "$PC" 2>/dev/null; then
      printf '%s\n' "$pf_out" | grep -q 'PUBLIC_POLAR_CHECKOUT_URL' \
        && t_pass "production preflight 缺失项含 PUBLIC_POLAR_CHECKOUT_URL" \
        || t_fail "production preflight 缺失项含 PUBLIC_POLAR_CHECKOUT_URL"
    fi
  else
    [ $pf_rc -eq 0 ] && t_pass "production preflight（真实值已填）通过" \
      || t_fail "production preflight（真实值已填）通过：$pf_out"
  fi

  # staging preflight：结构必须通过；只允许因真实人工输入（checkout/远端）失败
  sf_out=$("$CLI" preflight staging 2>&1); sf_rc=$?
  if [ $sf_rc -eq 0 ]; then
    t_pass "staging preflight 本地通过"
  elif printf '%s\n' "$sf_out" | grep -q 'PREFLIGHT-FAIL:.*CHECKOUT'; then
    t_pass "staging preflight 仅因 checkout 人工输入失败（允许）"
  else
    t_fail "staging preflight 本地通过（异常失败：$(printf '%s' "$sf_out" | grep 'PREFLIGHT-FAIL:' | head -3)）"
  fi

  # ------------------------------------------------------------------
  # fixture：环境交叉/占位/.invalid 必须被拒（用临时配置目录，不碰真实 conf）
  # ------------------------------------------------------------------
  FIX=$(mktemp -d)
  mkdir -p "$FIX"
  # a) APPIDGE_ENVIRONMENT 与文件名不一致
  sed 's/^APPIDGE_ENVIRONMENT=.*/APPIDGE_ENVIRONMENT='\''production'\''/' \
    "$SC" > "$FIX/staging.conf"
  cp "$PC" "$FIX/production.conf"
  expect_fail "环境参数与 conf 内 APPIDGE_ENVIRONMENT 不一致被拒" \
    env APPIDGE_OPS_CONFIG_DIR="$FIX" "$CLI" show-config staging
  # b) .invalid checkout 在 preflight 被拒
  sed 's|^PUBLIC_POLAR_CHECKOUT_URL=.*|PUBLIC_POLAR_CHECKOUT_URL='\''https://checkout.example.invalid/x'\''|' \
    "$SC" > "$FIX/staging.conf"
  expect_fail "staging preflight 拒绝 .invalid checkout" \
    env APPIDGE_OPS_CONFIG_DIR="$FIX" "$CLI" preflight staging
  # c) staging feed 指向 production updates 域被拒（环境交叉）
  sed 's|^SPARKLE_FEED_URL=.*|SPARKLE_FEED_URL='\''https://updates.appidge.com/appcast.xml'\''|' \
    "$SC" > "$FIX/staging.conf"
  expect_fail "staging preflight 拒绝 production updates 域（环境交叉）" \
    env APPIDGE_OPS_CONFIG_DIR="$FIX" "$CLI" preflight staging
  # d) 非 allowlist key 被拒
  { cat "$SC"; echo "EVIL_KEY='x'"; } > "$FIX/staging.conf"
  expect_fail "非 allowlist key 被拒" \
    env APPIDGE_OPS_CONFIG_DIR="$FIX" "$CLI" show-config staging
  # e) REQUIRED_ 占位仍必须让 production preflight fail closed。
  #    真实值回填后（2026-07-26 起）真实 conf 已无占位，这条 fixture 是该闸门的长期回归覆盖。
  cp "$SC" "$FIX/staging.conf"
  sed 's|^PUBLIC_POLAR_CHECKOUT_URL=.*|PUBLIC_POLAR_CHECKOUT_URL='\''REQUIRED_CREEM_LIVE_CHECKOUT_URL'\''|' \
    "$PC" > "$FIX/production.conf"
  expect_fail "production preflight 对 REQUIRED_ 占位 fail closed（fixture）" \
    env APPIDGE_OPS_CONFIG_DIR="$FIX" "$CLI" preflight production
  fx_out=$(env APPIDGE_OPS_CONFIG_DIR="$FIX" "$CLI" preflight production 2>&1 || true)
  printf '%s\n' "$fx_out" | grep -q 'PREFLIGHT-FAIL:.*PUBLIC_POLAR_CHECKOUT_URL' \
    && t_pass "production preflight 逐项列出占位的 PUBLIC_POLAR_CHECKOUT_URL（fixture）" \
    || t_fail "production preflight 逐项列出占位的 PUBLIC_POLAR_CHECKOUT_URL（fixture）"
  rm -rf "$FIX"

  # ------------------------------------------------------------------
  # wrangler_run 目录正确性（回归：pnpm --dir 曾把 cwd 拉回 apps/api，
  # 导致 deploy-web/updates 实际部署或 dry-run 的是 api Worker）
  # 用假 OPS_ROOT + 打印 $PWD 的 wrangler stub 验证每个目标在自己的目录执行。
  # ------------------------------------------------------------------
  WRTMP=$(mktemp -d)
  mkdir -p "$WRTMP/apps/api/node_modules/.bin" "$WRTMP/apps/web" "$WRTMP/infra/updates"
  printf '#!/bin/sh\npwd\n' > "$WRTMP/apps/api/node_modules/.bin/wrangler"
  chmod +x "$WRTMP/apps/api/node_modules/.bin/wrangler"
  wr_cwd() { # $1=target $2=期望后缀
    out=$(sh -c "OPS_ROOT='$WRTMP'; . ops/lib/common.sh; OPS_ROOT='$WRTMP'; wrangler_run $1 whoami" 2>/dev/null | tail -1)
    case "$out" in *"$2") return 0 ;; *) return 1 ;; esac
  }
  expect_ok "wrangler_run api 在 apps/api 执行"          wr_cwd api /apps/api
  expect_ok "wrangler_run web 在 apps/web 执行"          wr_cwd web /apps/web
  expect_ok "wrangler_run updates 在 infra/updates 执行" wr_cwd updates /infra/updates
  rm -rf "$WRTMP"

  # ------------------------------------------------------------------
  # 25 MiB 静态文件限制（common.sh 函数级测试）
  # ------------------------------------------------------------------
  if grep -q 'assert_static_assets_within_limit' ops/lib/common.sh 2>/dev/null; then
    TMPD=$(mktemp -d)
    dd if=/dev/zero of="$TMPD/small.bin" bs=1024 count=8 2>/dev/null
    expect_ok "25MiB 检查：8KiB 文件通过" \
      sh -c ". ops/lib/common.sh; assert_static_assets_within_limit '$TMPD'"
    dd if=/dev/zero of="$TMPD/big.bin" bs=1048576 count=26 2>/dev/null
    expect_fail "25MiB 检查：26MiB 文件被拒" \
      sh -c ". ops/lib/common.sh; assert_static_assets_within_limit '$TMPD'"
    rm -rf "$TMPD"
  else
    t_fail "common.sh 提供 assert_static_assets_within_limit（25MiB 保护）"
  fi
else
  t_fail "ops/bin/appidge-ops 存在且可执行（CLI 行为与保护测试被跳过）"
fi

# ---------------------------------------------------------------------------
# [gate] 无花括号的 $VAR 后面紧跟多字节字符（中文全角括号等）→ sh 把多字节字节并进变量名，
# set -u 下直接 "unbound variable" 崩在一句 ops_note 上。2026-07-26 实测 cmd_test 因此
# 每次都在 2/4 步炸掉，pnpm check / check:swift / dry-run 全被跳过而无人察觉。
# ---------------------------------------------------------------------------
badvars=$(LC_ALL=C grep -rnE '\$[A-Za-z_][A-Za-z0-9_]*[^ -~]' \
  "$ROOT/ops/bin/appidge-ops" "$ROOT/ops/lib/common.sh" "$ROOT/ops/tests/test-config.sh" || true)
if [ -z "$badvars" ]; then
  t_pass "ops 脚本无「\$VAR 紧跟多字节字符」（set -u 下会误判变量名）"
else
  t_fail "ops 脚本存在 \$VAR 紧跟多字节字符（改用 \${VAR}）：$(printf '%s' "$badvars" | head -3)"
fi

# ---------------------------------------------------------------------------
# [gate] deploy-web 的环境交叉检查里 "-staging.appidge.com" 以 '-' 开头：grep 没有 -e 时
# 会把它当选项解析，打 usage 并返回非零 ⇒ 那条检查静默失效（2026-07-26 production 首发
# 部署日志里就打出了 grep usage）。这里先证明 grep 语义确实如此，再断言源码用了 -e。
# ---------------------------------------------------------------------------
TMPG=$(mktemp -d)
printf 'href="https://updates-staging.appidge.com/x.dmg"\n' > "$TMPG/page.html"
if grep -RFq -e "-staging.appidge.com" "$TMPG" 2>/dev/null; then
  t_pass "grep -RFq -e 能匹配以 '-' 开头的字面模式"
else
  t_fail "grep -RFq -e 能匹配以 '-' 开头的字面模式"
fi
if grep -RFq "-staging.appidge.com" "$TMPG" 2>/dev/null; then
  t_fail "grep 无 -e 时把 '-staging…' 当选项（本机 grep 行为与预期不符，检查是否仍需 -e）"
else
  t_pass "grep 无 -e 时以 '-' 开头的模式失效（故 deploy-web 必须带 -e）"
fi
rm -rf "$TMPG"
if LC_ALL=C grep -nE 'grep [^|;)]*-e "\$bad"' "$ROOT/ops/bin/appidge-ops" >/dev/null 2>&1 \
   && ! LC_ALL=C grep -nE 'grep [^|;)]*[^e] "\$bad"' "$ROOT/ops/bin/appidge-ops" >/dev/null 2>&1; then
  t_pass "deploy-web 环境交叉检查用 grep -e \"\$bad\"（模式可能以 '-' 开头）"
else
  t_fail "deploy-web 环境交叉检查缺 -e，'-staging.appidge.com' 那条会静默失效"
fi

# ---------------------------------------------------------------------------
# [gate] build 号单调性 + 首发缺 feed 的一次性放行（APPIDGE_ALLOW_MISSING_FEED）。
# feed_max_build 在测试里被 stub 掉，全程不联网。
#   S/P = staging/production feed 的最高 build（空串 = 该 feed 查不到）
# 核心不变量：放行开关只免除「查不到的那个 feed」，另一个 feed 的单调性照旧强制；
#             两个都查不到时开关也不放行（没有任何证据就不许出包）。
# ---------------------------------------------------------------------------
mono() { # $1=env $2=build $3=staging_max $4=prod_max [$5=ALLOW]
  E=$1 B=$2 S=$3 P=$4 APPIDGE_ALLOW_MISSING_FEED=${5:-} sh -c '
    . ops/lib/common.sh
    feed_max_build() { case "$1" in *updates-staging*) printf "%s" "$S" ;; *) printf "%s" "$P" ;; esac; }
    assert_build_monotonic "$E" "$B" \
      "https://updates-staging.appidge.com/appcast.xml" "https://updates.appidge.com/appcast.xml"
  '
}

expect_ok   "两 feed 都可查且 build 更高 → 通过"                 mono production 79 78 70
expect_fail "build 未高于 staging feed 最高 build → 拒绝"        mono production 78 78 70
expect_fail "build 未高于 production feed 最高 build → 拒绝"     mono production 79 70 79
expect_fail "production 缺 feed 且无放行开关 → fail closed"      mono production 79 78 ""
expect_ok   "production 缺 feed + ALLOW=YES + 另一 feed 单调 → 放行" \
            mono production 79 78 "" YES
expect_fail "ALLOW=YES 不免除另一个可查 feed 的单调性" \
            mono production 78 78 "" YES
expect_fail "两 feed 都查不到时 ALLOW=YES 也不放行（无任何单调性证据）" \
            mono production 79 "" "" YES
expect_fail "ALLOW 值必须精确 =YES" \
            mono production 79 78 "" 1
expect_ok   "staging 缺 feed 仍按原行为放行（只 warn）"           mono staging 79 78 ""

# ---------------------------------------------------------------------------
# 汇总
# ---------------------------------------------------------------------------
echo
echo "== 结果：PASS=$PASS FAIL=$FAIL =="
if [ "$FAIL" -gt 0 ]; then
  printf '%s' "$FAILED_LIST"
  exit 1
fi
exit 0
