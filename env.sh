# source env.sh : everything stays inside this folder
P="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
export PATH="$P/.tools:$P/.venv/bin:$PATH"
export AWS_CONFIG_FILE="$P/.aws/config"
export AWS_SHARED_CREDENTIALS_FILE="$P/.aws/credentials"
export AWS_PROFILE=cicd-sandbox
export AWS_REGION=ap-south-1
export AWS_DEFAULT_REGION=ap-south-1
export GH_CONFIG_DIR="$P/.gh"
export TF_PLUGIN_CACHE_DIR="$P/.tools/plugin-cache"
