#!/bin/bash
# Install the open source IaC scanners for the agent-iac lab into /tmp, so CloudShell's 1 GB home folder stays free.
#   cfn-lint and Checkov: a Python virtual environment in /tmp/iac (about 370 MB)
#   Trivy: one pinned, checksum-checked release binary in /tmp/iac/bin (about 150 MB)
# CloudShell empties /tmp when the session ends. Run this script again after a restart.
set -euo pipefail

TRIVY_VERSION=0.77.0
# SHA-256 of the release tarballs, copied from trivy_0.77.0_checksums.txt on the v0.77.0 release (an immutable
# GitHub release, published 2026-12-01). The hash is pinned here, not downloaded next to the binary, so a
# tampered release cannot also hand us a matching checksum. Change both lines together when you move versions.
TRIVY_SHA256_X86_64=c9504e6ff8184b91e8e7266c84ad8538f76347f1e5488e07cb083855883cd9a6
TRIVY_SHA256_ARM64=fd74c0251b136a68532f1cdbe38c3a52c2da1b4f11b0b81f643babfbc36ca595

free_mb=$(df -Pm /tmp | awk 'NR==2 {print $4}')
echo "Free space in /tmp: ${free_mb} MB (need about 600 MB)"
if [ "$free_mb" -lt 600 ]; then
  echo "Not enough space in /tmp. Remove old tool folders in /tmp, or restart CloudShell (Actions > Restart)." >&2
  exit 1
fi

echo "Installing cfn-lint and Checkov into /tmp/iac ..."
python3 -m venv /tmp/iac
/tmp/iac/bin/pip install --no-cache-dir --quiet --disable-pip-version-check cfn-lint checkov

case "$(uname -m)" in
  x86_64)  asset=Linux-64bit; sum=$TRIVY_SHA256_X86_64 ;;
  aarch64) asset=Linux-ARM64; sum=$TRIVY_SHA256_ARM64 ;;
  *) echo "Unsupported processor: $(uname -m)" >&2; exit 1 ;;
esac
tgz=/tmp/trivy_${TRIVY_VERSION}_${asset}.tar.gz
echo "Downloading Trivy ${TRIVY_VERSION} (${asset}) ..."
curl -sSfL -o "$tgz" "https://github.com/aquasecurity/trivy/releases/download/v${TRIVY_VERSION}/trivy_${TRIVY_VERSION}_${asset}.tar.gz"
echo "${sum}  ${tgz}" | sha256sum -c -
tar -xzf "$tgz" -C /tmp/iac/bin trivy
rm -f "$tgz"

# Keep Trivy's downloaded checks in /tmp too: activating the environment sets TRIVY_CACHE_DIR.
mkdir -p /tmp/iac/trivy-cache
echo 'export TRIVY_CACHE_DIR=/tmp/iac/trivy-cache' >> /tmp/iac/bin/activate

echo
/tmp/iac/bin/cfn-lint --version
echo "checkov $(/tmp/iac/bin/checkov --version)"
/tmp/iac/bin/trivy --version | head -1
du -sh /tmp/iac
echo
echo "Done. Now run:  source /tmp/iac/bin/activate"
