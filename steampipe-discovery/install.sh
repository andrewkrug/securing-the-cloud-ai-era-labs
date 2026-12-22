#!/bin/bash
# Install a pinned Steampipe and its AWS plugin under /tmp/steampipe, checking the download first.
# Nothing goes in your home folder, so CloudShell's 1 GB home stays free. Takes about a minute.
set -euo pipefail
STEAMPIPE_VERSION=v2.6.0
AWS_PLUGIN_VERSION=1.38.2
dir=/tmp/steampipe
mkdir -p "$dir/bin"
# The AWS plugin unpacks to about 400 MB, and the database needs room too.
free_mb=$(df -Pm "$dir" | awk 'NR==2 {print $4}')
if (( free_mb < 700 )); then
    echo "Only ${free_mb} MB free in $(dirname "$dir"). Steampipe needs about 700 MB." >&2
    echo "Free some space there, or close CloudShell and open a new session, then run ./install.sh again." >&2
    exit 1
fi
cd "$dir"

case "$(uname -s)-$(uname -m)" in
    Linux-x86_64)  file=steampipe_linux_amd64.tar.gz ;;
    Linux-aarch64) file=steampipe_linux_arm64.tar.gz ;;
    Darwin-arm64)  file=steampipe_darwin_arm64.zip ;;
    Darwin-x86_64) file=steampipe_darwin_amd64.zip ;;
    *) echo "No Steampipe build for $(uname -s) $(uname -m)"; exit 1 ;;
esac

# Download from the project's GitHub release, and refuse it if the checksum doesn't match.
url=https://github.com/turbot/steampipe/releases/download/$STEAMPIPE_VERSION
curl -fsSLO "$url/$file"
curl -fsSL "$url/checksums.txt" | grep " $file\$" > "$file.sha256"
if command -v sha256sum >/dev/null; then sha256sum -c "$file.sha256"; else shasum -a 256 -c "$file.sha256"; fi
case "$file" in
    *.zip) unzip -oq "$file" -d bin ;;
    *)     tar -xzf "$file" -C bin ;;
esac
rm -f "$file" "$file.sha256"

export STEAMPIPE_INSTALL_DIR=$dir
bin/steampipe plugin install "aws@$AWS_PLUGIN_VERSION"
# Look only at the lab's Region.
cat > "$dir/config/aws.spc" <<SPC
connection "aws" {
  plugin  = "aws@$AWS_PLUGIN_VERSION"
  regions = ["us-west-2"]
}
SPC
bin/steampipe --version
echo "Installed. Next: ./query.sh"
