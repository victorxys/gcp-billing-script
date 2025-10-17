#!/bin/bash

# ====================================================================================
# Google Cloud 交互式智能结算设置脚本 v2.1
#
# 功能:
# 1. 交互式获取信息，并自动保存项目配置以便下次使用。
# 2. 验证当前登录账号，并引导用户为项目授予结算管理员权限。
# 3. 【优化】当需要切换账号时，直接在脚本内启动登录流程，无需新开终端。
# 4. 自动为新结算账号添加原项目所有者为“结算账号管理员”。
# 5. 自动将项目关联到新的结算账号。
#
# 使用方法:
# 1. 确保已安装 gcloud 和 jq。
# 2. 将此脚本保存为 setup_billing_interactive.sh。
# 3. 授予执行权限: chmod +x setup_billing_interactive.sh
# 4. 运行脚本: ./setup_billing_interactive.sh
# ====================================================================================

# --- 脚本主体 ---

# 脚本出错时立即退出
set -eo pipefail
set -u

# --- 依赖检查 ---
if ! command -v gcloud &> /dev/null; then
    echo "❌ 错误: 'gcloud' 命令未找到。请先安装 Google Cloud SDK。"
    exit 1
fi
if ! command -v jq &> /dev/null; then
    echo "❌ 错误: 'jq' 命令未找到。请先安装 jq (例如: sudo apt-get install jq)。"
    exit 1
fi

# --- 配置加载与交互式输入 ---
CONFIG_FILE="billing_script.conf"
DEFAULT_PROJECT_OWNER_EMAIL=""
DEFAULT_PROJECT_ID=""

if [ -f "$CONFIG_FILE" ]; then
    source "$CONFIG_FILE"
    DEFAULT_PROJECT_OWNER_EMAIL=${PROJECT_OWNER_EMAIL_SAVED}
    DEFAULT_PROJECT_ID=${PROJECT_ID_SAVED}
fi

echo "======================================================"
echo "          欢迎使用 Google Cloud 智能结算设置"
echo "======================================================"
echo "请根据提示输入信息。对于带 [默认值] 的问题，可直接按回车使用默认值。"
echo

# 1. 获取新结算账号信息
read -p "➡️ 1. 请输入拥有【新结算账号】的 GCP 邮箱: " NEW_BILLING_ACCOUNT_HOLDER

# 2. 获取原项目所有者信息
read -p "➡️ 2. 请输入拥有【待迁移项目】的 GCP 邮箱 [${DEFAULT_PROJECT_OWNER_EMAIL}]: " input_owner
PROJECT_OWNER_EMAIL=${input_owner:-$DEFAULT_PROJECT_OWNER_EMAIL}

# 3. 获取项目ID
echo "➡️ 3. 请输入要关联到新账单的【项目ID】"
echo "   (如何查找? 在GCP控制台顶部项目选择器旁，或访问: https://console.cloud.google.com/projectselector2/home/dashboard )"
read -p "   [${DEFAULT_PROJECT_ID}]: " input_project
PROJECT_ID=${input_project:-$DEFAULT_PROJECT_ID}

# 校验输入是否为空
if [ -z "$NEW_BILLING_ACCOUNT_HOLDER" ] || [ -z "$PROJECT_OWNER_EMAIL" ] || [ -z "$PROJECT_ID" ]; then
    echo "❌ 错误：所有信息均为必填项，不能为空。"
    exit 1
fi

# 保存配置供下次使用
echo "PROJECT_OWNER_EMAIL_SAVED=\"$PROJECT_OWNER_EMAIL\"" > "$CONFIG_FILE"
echo "PROJECT_ID_SAVED=\"$PROJECT_ID\"" >> "$CONFIG_FILE"
echo "✅ 配置已保存到 $CONFIG_FILE 中，下次将作为默认值。"
echo "------------------------------------------------------"


# --- 步骤一: 验证身份并为项目授权 ---
echo
echo "▶️ 第一阶段：为项目授权"
echo "   需要以【项目所有者: $PROJECT_OWNER_EMAIL】的身份执行。"
echo "------------------------------------------------------"

CURRENT_USER=$(gcloud config get-value account 2>/dev/null)

if [ "$CURRENT_USER" != "$PROJECT_OWNER_EMAIL" ]; then
    echo "⚠️  警告: 当前 gcloud 登录账号是 '$CURRENT_USER'。"
    echo "   您需要登录为项目所有者 '$PROJECT_OWNER_EMAIL' 才能继续。"
    echo "   请运行以下命令登录后，再重新执行本脚本："
    echo
    echo "   gcloud auth login $PROJECT_OWNER_EMAIL"
    echo
    exit 1
fi

echo "✅ 身份验证成功！当前登录账号为: $PROJECT_OWNER_EMAIL"
echo "--> 正在为项目 '$PROJECT_ID' 添加 '$NEW_BILLING_ACCOUNT_HOLDER' 作为【项目结算管理员】..."

# 为新账号授予项目结算管理员角色
gcloud projects add-iam-policy-binding "$PROJECT_ID" \
    --member="user:$NEW_BILLING_ACCOUNT_HOLDER" \
    --role="roles/billing.projectManager" > /dev/null

echo "✅ 授权成功！"


# --- 步骤二: 切换账号并执行结算操作 ---
echo
echo "▶️ 第二阶段：设置新的结算信息"
echo "   需要切换到【新结算账号: $NEW_BILLING_ACCOUNT_HOLDER】的身份执行。"
echo "------------------------------------------------------"

# 【优化部分】循环检测，直到用户切换成功。如果账号不符，则直接启动登录流程。
while [ "$(gcloud config get-value account 2>/dev/null)" != "$NEW_BILLING_ACCOUNT_HOLDER" ]; do
    CURRENT_USER_CHECK=$(gcloud config get-value account 2>/dev/null)
    echo "⚠️  检测到当前登录账号为 [${CURRENT_USER_CHECK}]，与目标不符。"
    echo "   现在将为您自动启动 '$NEW_BILLING_ACCOUNT_HOLDER' 的登录流程..."
    echo "   请按照浏览器和终端的提示完成登录。"
    echo "------------------------------------------------------"
    
    # 直接在脚本中启动登录命令，该命令会接管终端直到登录完成
    if ! gcloud auth login "$NEW_BILLING_ACCOUNT_HOLDER"; then
        echo "❌ 登录失败，请检查账号或重试。脚本将退出。"
        exit 1
    fi

    echo "------------------------------------------------------"
    echo "🔄 登录流程已完成，正在重新验证身份..."
    # 循环会在这里自动进行下一次检查
done

echo "✅ 账号切换成功！当前登录账号为: $NEW_BILLING_ACCOUNT_HOLDER"
echo "--> 正在自动检测 '$NEW_BILLING_ACCOUNT_HOLDER' 名下唯一的结算账号..."

# 自动检测结算账号ID
BILLING_ACCOUNT_IDS=$(gcloud billing accounts list --format="value(ACCOUNT_ID)")
if [ -z "$BILLING_ACCOUNT_IDS" ] || [ "$(echo "$BILLING_ACCOUNT_IDS" | wc -l)" -ne 1 ]; then
    echo "❌ 错误: 在 '$NEW_BILLING_ACCOUNT_HOLDER' 名下未检测到或检测到多于一个结算账号。"
    echo "   请确保该账号下有且仅有一个结算账号。"
    exit 1
fi
BILLING_ACCOUNT_ID=$BILLING_ACCOUNT_IDS
echo "✅ 成功! 自动检测到唯一的结算账号 ID: $BILLING_ACCOUNT_ID"

# 为结算账号添加原项目所有者为管理员
echo "--> 正在为新结算账号添加 '$PROJECT_OWNER_EMAIL' 作为【结算账号管理员】..."
POLICY_FILE=$(mktemp)
MODIFIED_POLICY_FILE=$(mktemp)
gcloud billing accounts get-iam-policy "$BILLING_ACCOUNT_ID" --format=json > "$POLICY_FILE"
jq --arg new_member "user:$PROJECT_OWNER_EMAIL" \
   '.bindings |= map(if .role == "roles/billing.admin" then .members |= (. + [$new_member] | unique) else . end)' \
   "$POLICY_FILE" > "$MODIFIED_POLICY_FILE"
gcloud billing accounts set-iam-policy "$BILLING_ACCOUNT_ID" "$MODIFIED_POLICY_FILE"
rm -f "$POLICY_FILE" "$MODIFIED_POLICY_FILE"
echo "✅ 添加管理员成功！"

# 链接项目到新结算账号
echo "--> 正在将项目 '$PROJECT_ID' 关联到结算账号 '$BILLING_ACCOUNT_ID'..."
gcloud beta billing projects link "$PROJECT_ID" --billing-account "$BILLING_ACCOUNT_ID"

echo "✅ 成功! 项目 '$PROJECT_ID' 已关联到新的结算账号。"
echo
echo "======================================================"
echo "🎉 全部操作已成功完成！"
echo "======================================================"
