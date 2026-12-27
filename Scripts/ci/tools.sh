#!/bin/sh
# Installs the Linux check tools the CI uses, each at one version and one SHA-256.
#
#   Scripts/ci/tools.sh <directory> <tool>...
#
# A download whose hash differs is refused, so a replaced release file can't run here.
# To update a tool: change its version, URL and hash in one commit.
set -eu

DEST="$1"
shift
mkdir -p "$DEST"
WORK="$(mktemp -d)"
mkdir "$WORK/downloads"
trap 'rm -rf "$WORK"' EXIT

fetch() { # <url> <sha256> <file>
  curl --fail --silent --show-error --location --retry 3 --output "$WORK/downloads/$3" "$1"
  echo "$2  $WORK/downloads/$3" | sha256sum --check --quiet
}

GH=https://github.com
for tool in "$@"; do
  mkdir -p "$WORK/$tool"
  case "$tool" in
    swiftlint) # 0.65.1, the version Homebrew installs; the baseline was written with it
      fetch "$GH/realm/SwiftLint/releases/download/0.65.1/swiftlint_linux_amd64.zip" \
        caeed6f4a679c35539ffaf124f6c4ab4a8416917f7d8796279dc52b74026059d swiftlint.zip
      unzip -q "$WORK/downloads/swiftlint.zip" -d "$WORK/$tool"
      mv "$WORK/$tool/swiftlint-static" "$DEST/swiftlint" ;;
    actionlint)
      fetch "$GH/rhysd/actionlint/releases/download/v1.7.12/actionlint_1.7.12_linux_amd64.tar.gz" \
        8aca8db96f1b94770f1b0d72b6dddcb1ebb8123cb3712530b08cc387b349a3d8 actionlint.tgz
      tar -xzf "$WORK/downloads/actionlint.tgz" -C "$WORK/$tool"
      mv "$WORK/$tool/actionlint" "$DEST/" ;;
    zizmor)
      fetch "$GH/zizmorcore/zizmor/releases/download/v1.33.1/zizmor-x86_64-unknown-linux-gnu.tar.gz" \
        3e6a301c7a820a2501915f5a9de8c0486da82bdec7965f068477538a98743d43 zizmor.tgz
      tar -xzf "$WORK/downloads/zizmor.tgz" -C "$WORK/$tool"
      mv "$WORK/$tool/zizmor" "$DEST/" ;;
    gitleaks)
      fetch "$GH/gitleaks/gitleaks/releases/download/v8.30.1/gitleaks_8.30.1_linux_x64.tar.gz" \
        551f6fc83ea457d62a0d98237cbad105af8d557003051f41f3e7ca7b3f2470eb gitleaks.tgz
      tar -xzf "$WORK/downloads/gitleaks.tgz" -C "$WORK/$tool"
      mv "$WORK/$tool/gitleaks" "$DEST/" ;;
    cargo-deny)
      fetch "$GH/EmbarkStudios/cargo-deny/releases/download/0.22.3/cargo-deny-0.22.3-x86_64-unknown-linux-musl.tar.gz" \
        f035cdae94653ba549241b4ef9e442b35649e9f7f5c1ee462381571763a9ff8c cargo-deny.tgz
      tar -xzf "$WORK/downloads/cargo-deny.tgz" -C "$WORK/$tool"
      mv "$WORK/$tool/cargo-deny-0.22.3-x86_64-unknown-linux-musl/cargo-deny" "$DEST/" ;;
    osv-scanner)
      fetch "$GH/google/osv-scanner/releases/download/v2.8.1/osv-scanner_linux_amd64" \
        57f5f728d1d2e5fe74c38e9e900d3ce707316b206360cfc3a798eb997d183b1f osv-scanner
      mv "$WORK/downloads/osv-scanner" "$DEST/" ;;
    shellcheck)
      fetch "$GH/koalaman/shellcheck/releases/download/v0.12.0/shellcheck-v0.12.0.linux.x86_64.tar.xz" \
        28827970d4166f58329182a0593f506ea54b40e34f18414ff43392baff9dc754 shellcheck.txz
      tar -xJf "$WORK/downloads/shellcheck.txz" -C "$WORK/$tool"
      mv "$WORK/$tool/shellcheck-v0.12.0/shellcheck" "$DEST/" ;;
    *) echo "tools.sh: no such tool: $tool" >&2; exit 64 ;;
  esac
  chmod +x "$DEST/$tool"
done
