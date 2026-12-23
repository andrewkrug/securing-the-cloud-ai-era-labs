#!/bin/bash
# Install a pinned Stratus Red Team under /tmp/stratus, checking the download first.
# Stratus is one large program (about 400 MB), and the Terraform and AWS provider it downloads on
# first use take about 400 MB more. All of it goes in /tmp, so CloudShell's 1 GB home folder stays
# free. CloudShell empties /tmp when the session ends: run this script again in a new session.
# Takes about a minute. Afterwards run:  source /tmp/stratus/env.sh
set -euo pipefail
STRATUS_VERSION=v2.39.0
dir=/tmp/stratus
mkdir -p "$dir/bin"

if [[ -x "$dir/bin/stratus" ]]; then
    echo "Stratus is already installed in $dir."
else
    # The download is about 150 MB and unpacks to about 400 MB; Terraform and its AWS provider add about 400 MB.
    free_mb=$(df -Pm "$dir" | awk 'NR==2 {print $4}')
    if (( free_mb < 1200 )); then
        echo "Only ${free_mb} MB free in $(dirname "$dir"). Stratus needs about 1200 MB." >&2
        echo "Free some space there, or close CloudShell and open a new session, then run ./setup-stratus.sh again." >&2
        exit 1
    fi

    case "$(uname -s)-$(uname -m)" in
        Linux-x86_64)  file=stratus-red-team_Linux_x86_64.tar.gz ;;
        Linux-aarch64) file=stratus-red-team_Linux_arm64.tar.gz ;;
        Darwin-arm64)  file=stratus-red-team_Darwin_arm64.tar.gz ;;
        Darwin-x86_64) file=stratus-red-team_Darwin_x86_64.tar.gz ;;
        *) echo "No Stratus Red Team build for $(uname -s) $(uname -m)" >&2; exit 1 ;;
    esac

    # Download from the project's GitHub release, and refuse it if the checksum doesn't match.
    cd "$dir"
    url=https://github.com/DataDog/stratus-red-team/releases/download/$STRATUS_VERSION
    curl -fsSLO "$url/$file"
    curl -fsSL "$url/checksums.txt" | grep " $file\$" > "$file.sha256"
    if command -v sha256sum >/dev/null; then sha256sum -c "$file.sha256"; else shasum -a 256 -c "$file.sha256"; fi
    tar -xzf "$file" -C bin stratus
    rm -f "$file" "$file.sha256"
fi

# Stratus keeps Terraform and the AWS provider in ~/.stratus-red-team unless told otherwise.
# These settings put both in /tmp. Only each technique's small state stays in your home folder.
cat > "$dir/env.sh" <<ENV
export PATH="$dir/bin:\$PATH"
export STRATUS_TERRAFORM_BINARY_PATH="$dir/bin/terraform"
export TF_PLUGIN_CACHE_DIR="$dir/plugin-cache"
ENV
mkdir -p "$dir/plugin-cache"
"$dir/bin/stratus" version || true
echo "Installed. Next: source $dir/env.sh"
