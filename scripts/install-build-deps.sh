#!/usr/bin/env bash

#
# Install build dependencies for IMEI.
# - Uses deduplicated direct -dev package lists by default for fast local builds.
# - Retains deb-src / apt-get build-dep when --use-build-dep is passed.
#

set -euo pipefail

if [[ "$(id -u)" -ne 0 ]]; then
  echo "Error: scripts/install-build-deps.sh must run as root." >&2
  exit 1
fi

export DEBIAN_FRONTEND=noninteractive

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
# shellcheck disable=SC1091
. "$SCRIPT_DIR/common.sh"
# shellcheck disable=SC1091
. "$SCRIPT_DIR/delegates.sh"

GENERATED_LIST="/etc/apt/sources.list.d/imei-src.list"
GENERATED_SOURCES="/etc/apt/sources.list.d/imei-src.sources"

BOOTSTRAP_PACKAGES=(
  build-essential
  ca-certificates
  cmake
  curl
  dpkg-dev
  file
  git
  make
  ninja-build
  pkg-config
  xz-utils
)

USE_BUILD_DEP="no"
APT_FILE_READY="no"
SKIP_AOM="no"
SKIP_LIBHEIF="no"
SKIP_JXL="no"
ENABLE_OPENCL="no"
ENABLE_MAGICK_PLUS_PLUS="no"
ENABLE_PERL="no"
DISABLED_DELEGATES=()

declare -A SEEN_PKGS=()
QUEUED_REQUIRED_PKGS=()
QUEUED_OPTIONAL_PKGS=()

queue_pkg() {
  local tier="$1"
  local pkg
  local -a pkgs=()
  read -r -a pkgs <<<"$2"
  for pkg in "${pkgs[@]}"; do
    [[ -n "$pkg" ]] || continue
    if [[ -z "${SEEN_PKGS[$pkg]+x}" ]]; then
      SEEN_PKGS["$pkg"]=1
      if [[ "$tier" == "optional" ]]; then
        QUEUED_OPTIONAL_PKGS+=("$pkg")
      else
        QUEUED_REQUIRED_PKGS+=("$pkg")
      fi
    fi
  done
}

package_exists() {
  apt-cache show "$1" >/dev/null 2>&1
}

apt_install_cmd() {
  if command_exists apt-fast; then
    apt-fast -o Acquire::Retries=3 "$@"
  else
    apt-get -o Acquire::Retries=3 "$@"
  fi
}

refresh_apt_indexes() {
  local no_cache="${1:-no}"
  local force="${2:-no}"
  local options=()

  if [[ "$force" != "yes" && "${IMEI_APT_UPDATED:-no}" == "yes" && "$no_cache" != "yes" ]]; then
    return 0
  fi

  if [[ "$no_cache" == "yes" ]]; then
    options+=(
      -o Acquire::http::No-Cache=true
      -o Acquire::https::No-Cache=true
    )
  fi

  apt-get -o Acquire::Retries=3 "${options[@]}" update -qq
  export IMEI_APT_UPDATED="yes"
}

install_apt_packages() {
  ((${#@} > 0)) || return 0
  if apt_install_cmd install -y --no-install-recommends "$@"; then
    return 0
  fi

  echo "Warning: APT package installation failed; refreshing package indexes and retrying." >&2
  refresh_apt_indexes yes yes
  apt_install_cmd install -y --no-install-recommends "$@"
}

install_apt_build_deps() {
  ((${#@} > 0)) || return 0
  if DEB_BUILD_PROFILES="nocheck nodoc" apt-get -o Acquire::Retries=3 build-dep --arch-only -y --no-install-recommends "$@"; then
    return 0
  fi

  echo "Warning: APT build-dependency installation failed; refreshing package indexes and retrying." >&2
  refresh_apt_indexes yes yes
  DEB_BUILD_PROFILES="nocheck nodoc" apt-get -o Acquire::Retries=3 build-dep --arch-only -y --no-install-recommends "$@"
}

detect_debian_signed_by() {
  local sources_files=()
  local signed_by=""

  shopt -s nullglob
  sources_files=(/etc/apt/sources.list.d/*.sources)
  shopt -u nullglob

  if ((${#sources_files[@]} > 0)); then
    signed_by="$(
      awk '
        BEGIN { IGNORECASE = 1 }
        /^Signed-By:[[:space:]]+/ {
          sub(/^Signed-By:[[:space:]]+/, "")
          print
          exit
        }
      ' "${sources_files[@]}"
    )"
  fi

  if [[ -n "$signed_by" ]]; then
    printf '%s\n' "$signed_by"
    return 0
  fi

  if [[ -f /usr/share/keyrings/debian-archive-keyring.pgp ]]; then
    printf '%s\n' "/usr/share/keyrings/debian-archive-keyring.pgp"
  else
    printf '%s\n' "/usr/share/keyrings/debian-archive-keyring.gpg"
  fi
}

disable_delegate() {
  local delegate_name

  delegate_name="$(delegate_normalize_name "$1")"
  if ! delegate_is_known "$delegate_name"; then
    echo "Error: Unknown delegate: $1" >&2
    exit 1
  fi

  DISABLED_DELEGATES+=("$delegate_name")
}

delegate_is_disabled() {
  local delegate_name

  delegate_name="$(delegate_normalize_name "$1")"
  case " ${DISABLED_DELEGATES[*]:-} " in
  *" $delegate_name "*) return 0 ;;
  *) return 1 ;;
  esac
}

while [[ $# -gt 0 ]]; do
  case "$1" in
  --use-build-dep)
    USE_BUILD_DEP="yes"
    shift
    ;;
  --skip-aom)
    SKIP_AOM="yes"
    shift
    ;;
  --skip-libheif | --skip-heif)
    SKIP_LIBHEIF="yes"
    shift
    ;;
  --skip-jpeg-xl | --skip-jxl)
    SKIP_JXL="yes"
    shift
    ;;
  --imagemagick-opencl | --im-ocl)
    ENABLE_OPENCL="yes"
    shift
    ;;
  --imagemagick-with-magick-plus-plus)
    ENABLE_MAGICK_PLUS_PLUS="yes"
    shift
    ;;
  --imagemagick-with-perl)
    ENABLE_PERL="yes"
    shift
    ;;
  --disable-delegate)
    disable_delegate "$2"
    shift 2
    ;;
  --target | --work-dir | --output-dir | --prefix | --imagemagick-version | --im-version | \
  --aom-version | --libheif-version | --heif-version | --jpeg-xl-version | --jxl-version | \
  --imagemagick-quantum-depth | --im-q)
    shift 2
    ;;
  --imagemagick-build-static | --im-build-static | --no-install | --keep-work-dir | --skip-hash-check)
    shift
    ;;
  *)
    shift
    ;;
  esac
done

if delegate_is_disabled heic; then
  SKIP_LIBHEIF="yes"
  SKIP_AOM="yes"
fi

if delegate_is_disabled jxl; then
  SKIP_JXL="yes"
fi

ensure_source_repositories() {
  local list_input
  local sources_input
  local ubuntu_codename
  local debian_codename
  local archive_base="http://archive.ubuntu.com/ubuntu"
  local security_base="http://security.ubuntu.com/ubuntu"
  local debian_signed_by

  rm -f "$GENERATED_LIST" "$GENERATED_SOURCES"

  if [[ -r /etc/os-release ]]; then
    # shellcheck disable=SC1091
    . /etc/os-release
  fi

  if [[ "${ID:-}" == "ubuntu" ]]; then
    ubuntu_codename="${UBUNTU_CODENAME:-${VERSION_CODENAME:-}}"
    [[ -n "$ubuntu_codename" ]] || {
      echo "Error: unable to determine Ubuntu codename for temporary source repositories." >&2
      exit 1
    }

    cat >"$GENERATED_LIST" <<EOF
deb-src $archive_base $ubuntu_codename main restricted universe multiverse
deb-src $archive_base ${ubuntu_codename}-updates main restricted universe multiverse
deb-src $archive_base ${ubuntu_codename}-backports main restricted universe multiverse
deb-src $security_base ${ubuntu_codename}-security main restricted universe multiverse
EOF
    return 0
  fi

  if [[ "${ID:-}" == "debian" ]]; then
    debian_codename="${VERSION_CODENAME:-}"
    [[ -n "$debian_codename" ]] || {
      echo "Error: unable to determine Debian codename for temporary source repositories." >&2
      exit 1
    }

    archive_base="http://deb.debian.org/debian"
    security_base="http://security.debian.org/debian-security"
    debian_signed_by="$(detect_debian_signed_by)"

    cat >"$GENERATED_SOURCES" <<EOF
Types: deb-src
URIs: $archive_base
Suites: $debian_codename ${debian_codename}-updates
Components: main
Signed-By: $debian_signed_by

Types: deb-src
URIs: $security_base
Suites: ${debian_codename}-security
Components: main
Signed-By: $debian_signed_by

Types: deb-src
URIs: $archive_base
Suites: ${debian_codename}-backports
Components: main
Signed-By: $debian_signed_by
EOF
    return 0
  fi

  for list_input in /etc/apt/sources.list /etc/apt/sources.list.d/*.list; do
    [[ -f "$list_input" ]] || continue

    awk '
      /^[[:space:]]*deb[[:space:]]/ && $0 !~ /^[[:space:]]*deb-src[[:space:]]/ {
        sub(/^[[:space:]]*deb[[:space:]]+/, "deb-src ")
        print
      }
    ' "$list_input" >>"$GENERATED_LIST"
  done

  for sources_input in /etc/apt/sources.list.d/*.sources; do
    [[ -f "$sources_input" ]] || continue

    awk '
      BEGIN {
        stanza = ""
      }
      {
        if ($0 ~ /^[[:space:]]*$/) {
          if (stanza != "") {
            print stanza
            print ""
            stanza = ""
          }
          next
        }

        line = $0
        if (line ~ /^Types:[[:space:]]+/) {
          line = "Types: deb-src"
        }

        if (stanza == "") {
          stanza = line
        } else {
          stanza = stanza "\n" line
        }
      }
      END {
        if (stanza != "") {
          print stanza
        }
      }
    ' "$sources_input" >>"$GENERATED_SOURCES"
  done
}

cleanup_source_repositories() {
  local had_temp_repos="no"
  if [[ -e "$GENERATED_LIST" || -e "$GENERATED_SOURCES" ]]; then
    had_temp_repos="yes"
  fi

  rm -f "$GENERATED_LIST" "$GENERATED_SOURCES"

  if [[ "$had_temp_repos" == "yes" ]]; then
    refresh_apt_indexes no yes
  fi
}

resolve_source_from_binary() {
  local binary_package
  local source_name

  for binary_package in "$@"; do
    if ! package_exists "$binary_package"; then
      continue
    fi

    source_name="$(
      apt-cache show "$binary_package" \
        | awk '
            /^Source:/ { print $2; found = 1; exit }
            /^Package:/ && !found { print $2; exit }
          '
    )"

    if [[ -n "$source_name" ]]; then
      printf '%s\n' "$source_name"
      return 0
    fi
  done

  return 1
}

resolve_component_source() {
  local fallback_source="$1"
  shift
  local source_name=""

  if source_name="$(resolve_source_from_binary "$@")"; then
    printf '%s\n' "$source_name"
    return 0
  fi

  printf '%s\n' "$fallback_source"
}

install_bootstrap_packages() {
  refresh_apt_indexes
  install_apt_packages "${BOOTSTRAP_PACKAGES[@]}"
}

install_component_build_deps() {
  local label="$1"
  local source_name="$2"

  if ! apt-cache showsrc "$source_name" >/dev/null 2>&1; then
    echo "Warning: source package '$source_name' is unavailable on this target; skipping distro build-dep for $label." >&2
    return 1
  fi

  echo "Installing build dependencies for $label via source package: $source_name"
  install_apt_build_deps "$source_name"
}

install_imagemagick_fallback_build_deps() {
  queue_pkg "optional" "build-essential cmake libbz2-dev libltdl-dev zlib1g-dev"
}

install_libjxl_fallback_build_deps() {
  queue_pkg "optional" "cmake pkg-config libbrotli-dev libgif-dev libhwy-dev libjpeg-dev liblcms2-dev libopenexr-dev libpng-dev libwebp-dev"
}

ensure_apt_file_index() {
  if [[ "$APT_FILE_READY" == "yes" ]]; then
    return 0
  fi

  queue_pkg "required" "apt-file"
  flush_queued_packages
  apt-file update >/dev/null 2>&1
  APT_FILE_READY="yes"
}

resolve_file_provider() {
  local pattern="$1"
  local provider

  ensure_apt_file_index

  provider="$(
    apt-file search -x "$pattern" 2>/dev/null \
      | cut -d: -f1 \
      | sort -u \
      | awk '
          /-dev$/ { print; found = 1; exit }
          !found { first = $0 }
          END {
            if (!found && first != "") {
              print first
            }
          }
        '
  )"

  if [[ -n "$provider" ]]; then
    printf '%s\n' "$provider"
    return 0
  fi

  return 1
}

ensure_pkgconfig_module() {
  local module_name="$1"
  local provider
  local escaped_module

  if pkg-config --exists "$module_name"; then
    return 0
  fi

  escaped_module="$(printf '%s' "$module_name" | sed -E 's/[][(){}.^$+*?|\\]/\\&/g')"
  provider="$(resolve_file_provider "/(pkgconfig|pkg-config)/${escaped_module}\\.pc$")" || return 1
  queue_pkg "optional" "$provider"
}

ensure_delegate_support() {
  local delegate_name="$1"
  local module_name
  local fallback_packages

  delegate_is_disabled "$delegate_name" && return 0

  module_name="$(delegate_pkgconfig_module "$delegate_name")"
  if [[ -n "$module_name" ]]; then
    ensure_pkgconfig_module "$module_name" || true
  fi

  fallback_packages="$(delegate_package_fallbacks "$delegate_name")"
  if [[ -n "$fallback_packages" ]]; then
    queue_pkg "optional" "$fallback_packages"
  fi
}

queue_direct_build_packages() {
  local delegate_name

  if [[ "$SKIP_AOM" != "yes" ]]; then
    queue_pkg "required" "yasm nasm"
  fi

  if [[ "$SKIP_LIBHEIF" != "yes" ]]; then
    queue_pkg "required" "libde265-dev libx265-dev libdav1d-dev"
    queue_pkg "optional" "libsharpyuv-dev"
  fi

  if [[ "$SKIP_JXL" != "yes" ]]; then
    queue_pkg "required" "libbrotli-dev libhwy-dev libgif-dev liblcms2-dev libopenexr-dev libpng-dev libwebp-dev"
  fi

  for delegate_name in "${IMEI_DEFAULT_DELEGATES[@]}"; do
    if [[ "$delegate_name" == "heic" && "$SKIP_LIBHEIF" == "yes" ]]; then
      continue
    fi
    if [[ "$delegate_name" == "jxl" && "$SKIP_JXL" == "yes" ]]; then
      continue
    fi
    if [[ "$USE_BUILD_DEP" == "yes" ]]; then
      ensure_delegate_support "$delegate_name"
    else
      delegate_is_disabled "$delegate_name" && continue
      local fb
      fb="$(delegate_package_fallbacks "$delegate_name")"
      [[ -n "$fb" ]] && queue_pkg "optional" "$fb"
    fi
  done

  queue_pkg "optional" \
    "ffmpeg ghostscript gsfonts libbz2-dev libcrypt-dev libde265-dev libgraphviz-dev libgs-dev libhwy-dev libjbig-dev libjpeg-dev liblcms2-dev libltdl-dev liblzma-dev libraw-dev libwmf-dev libx11-dev libxext-dev zlib1g-dev"

  if [[ "$ENABLE_OPENCL" == "yes" ]]; then
    queue_pkg "optional" "ocl-icd-opencl-dev opencl-headers"
  fi

  if [[ "$ENABLE_MAGICK_PLUS_PLUS" == "yes" ]]; then
    queue_pkg "optional" "g++"
  fi

  if [[ "$ENABLE_PERL" == "yes" ]]; then
    queue_pkg "optional" "perl libperl-dev"
  fi
}

flush_queued_packages() {
  local pkg
  local available_req=()
  local available_opt=()

  for pkg in "${QUEUED_REQUIRED_PKGS[@]}"; do
    if ! dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null | grep -q "install ok installed"; then
      available_req+=("$pkg")
    fi
  done
  QUEUED_REQUIRED_PKGS=()

  if ((${#available_req[@]} > 0)); then
    install_apt_packages "${available_req[@]}"
  fi

  for pkg in "${QUEUED_OPTIONAL_PKGS[@]}"; do
    if dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null | grep -q "install ok installed"; then
      continue
    fi
    if package_exists "$pkg"; then
      available_opt+=("$pkg")
    fi
  done
  QUEUED_OPTIONAL_PKGS=()

  if ((${#available_opt[@]} > 0)); then
    install_apt_packages "${available_opt[@]}" || true
  fi
}

trap cleanup_source_repositories EXIT

install_bootstrap_packages

if [[ "$USE_BUILD_DEP" == "yes" ]]; then
  ensure_source_repositories
  refresh_apt_indexes no yes

  if [[ "$SKIP_AOM" != "yes" ]]; then
    install_component_build_deps "aom" "$(resolve_component_source aom libaom-dev aom-tools)" || true
  fi
  if [[ "$SKIP_LIBHEIF" != "yes" ]]; then
    install_component_build_deps "libheif" "$(resolve_component_source libheif libheif-dev libheif1)" || true
  fi
  if [[ "$SKIP_JXL" != "yes" ]]; then
    if ! install_component_build_deps "libjxl" "$(resolve_component_source jpeg-xl libjxl-dev)"; then
      install_libjxl_fallback_build_deps
    fi
  fi
  if ! install_component_build_deps "imagemagick" "$(resolve_component_source imagemagick libmagickwand-dev imagemagick)"; then
    install_imagemagick_fallback_build_deps
  fi
fi

queue_direct_build_packages
flush_queued_packages
