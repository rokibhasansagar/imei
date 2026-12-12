#!/usr/bin/env bash

#
# Generate the one-step IMEI bootstrap launcher.
# Fetches the release runtime bundle from GitHub releases, falling back to
# the main branch source archive when no release bundle is available.
#

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
OUTPUT_PATH="${1:-$REPO_ROOT/dist/imei-bootstrap.sh}"

mkdir -p "$(dirname "$OUTPUT_PATH")"

cat >"$OUTPUT_PATH" <<'EOF'
#!/usr/bin/env bash

set -euo pipefail

GITHUB_REPOSITORY="${GITHUB_REPOSITORY:-rokibhasansagar/imei}"
RELEASE_TAG=""
DOWNLOAD_DIR=""
FORWARDED_ARGS=("$@")
WORK_DIR=""

die() {
  echo "Error: $*" >&2
  exit 1
}

command_exists() {
  command -v "$1" >/dev/null 2>&1
}

github_token() {
  if [[ -n "${GH_TOKEN:-}" ]]; then
    printf '%s\n' "$GH_TOKEN"
    return 0
  fi

  if [[ -n "${GITHUB_TOKEN:-}" ]]; then
    printf '%s\n' "$GITHUB_TOKEN"
    return 0
  fi

  return 1
}

fetch_file() {
  local url="$1"
  local output_path="$2"
  local token=""

  if token="$(github_token)"; then
    if command_exists curl; then
      curl -fsSL --retry 3 --retry-delay 1 \
        -H "Authorization: Bearer $token" \
        "$url" \
        -o "$output_path" \
        2>/dev/null
      return $?
    fi

    if command_exists wget; then
      wget -q --header="Authorization: Bearer $token" -O "$output_path" "$url" 2>/dev/null
      return $?
    fi

    die "Neither curl nor wget is available."
  fi

  if command_exists curl; then
    curl -fsSL --retry 3 --retry-delay 1 "$url" -o "$output_path" 2>/dev/null
    return $?
  fi

  if command_exists wget; then
    wget -qO "$output_path" "$url" 2>/dev/null
    return $?
  fi

  die "Neither curl nor wget is available."
}

fetch_release_asset() {
  local base_url="$1"
  local asset_name="$2"
  local output_path="$3"

  fetch_file "$base_url/$asset_name" "$output_path"
}

release_download_base() {
  if [[ -n "$RELEASE_TAG" ]]; then
    printf 'https://github.com/%s/releases/download/%s\n' "$GITHUB_REPOSITORY" "$RELEASE_TAG"
  else
    printf 'https://github.com/%s/releases/latest/download\n' "$GITHUB_REPOSITORY"
  fi
}

download_repository_checkout() {
  local archive_path="$WORK_DIR/repository.tar.gz"
  local extract_dir="$WORK_DIR/repository"
  local source_root

  echo "Release runtime bundle unavailable. Falling back to repository checkout from $GITHUB_REPOSITORY/main." >&2
  fetch_file "https://github.com/$GITHUB_REPOSITORY/archive/refs/heads/main.tar.gz" "$archive_path" || die "failed to download repository source archive"

  rm -rf "$extract_dir"
  mkdir -p "$extract_dir"
  tar -xzf "$archive_path" -C "$extract_dir"

  source_root="$(find "$extract_dir" -mindepth 1 -maxdepth 1 -type d -print -quit)"
  [[ -n "$source_root" ]] || die "repository source archive did not extract correctly"

  bash "$source_root/imei.sh" "${FORWARDED_ARGS[@]}"
  exit $?
}

cleanup() {
  if [[ -n "$WORK_DIR" && -d "$WORK_DIR" && -z "$DOWNLOAD_DIR" ]]; then
    rm -rf "$WORK_DIR"
  fi
}

while [[ $# -gt 0 ]]; do
  case "$1" in
  --github-repository)
    GITHUB_REPOSITORY="$2"
    shift 2
    ;;
  --release-tag)
    RELEASE_TAG="$2"
    shift 2
    ;;
  --download-dir)
    DOWNLOAD_DIR="$2"
    shift 2
    ;;
  *)
    shift
    ;;
  esac
done

if [[ -n "$DOWNLOAD_DIR" ]]; then
  mkdir -p "$DOWNLOAD_DIR"
  WORK_DIR="$DOWNLOAD_DIR"
else
  WORK_DIR="$(mktemp -d)"
fi

trap cleanup EXIT

BUNDLE_PATH="$WORK_DIR/imei-update.tar.gz"
BUNDLE_EXTRACT_DIR="$WORK_DIR/imei-update"
BASE_URL="$(release_download_base)"

if ! fetch_release_asset "$BASE_URL" "imei-update.tar.gz" "$BUNDLE_PATH" 2>/dev/null; then
  download_repository_checkout
fi

rm -rf "$BUNDLE_EXTRACT_DIR"
mkdir -p "$BUNDLE_EXTRACT_DIR"
tar -xzf "$BUNDLE_PATH" -C "$BUNDLE_EXTRACT_DIR"

bash "$BUNDLE_EXTRACT_DIR/imei.sh" "${FORWARDED_ARGS[@]}"
EOF

chmod 0755 "$OUTPUT_PATH"

