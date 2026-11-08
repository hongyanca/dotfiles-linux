#!/usr/bin/env bash

# This script automates the process of downloading, extracting, and installing
# the latest release of modern Linux utilities from GitHub.

# Define color codes
RED='\033[0;31m'
GREEN='\033[0;32m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Detect Architecture
ARCH=$(uname -m)
case "$ARCH" in
x86_64 | amd64)
  SYS_ARCH="x86_64"
  ;;
aarch64 | arm64)
  SYS_ARCH="aarch64"
  ;;
*)
  echo -e "${RED}Error: Unsupported architecture ($ARCH). Only x86_64 and aarch64 are supported.${NC}"
  exit 1
  ;;
esac

LINUX_DISTRO="unknown"
get_distro() {
  # Declare an associative array for distro mappings
  declare -A distro_map
  distro_map["rhel"]="rhel"
  distro_map["almalinux"]="rhel"
  distro_map["fedora"]="fedora"
  distro_map["debian"]="debian"
  distro_map["ubuntu"]="debian"
  distro_map["arch"]="arch"
  distro_map["cachyos"]="arch"

  # Read ID value
  ID=$(grep ^ID= /etc/os-release | cut -d= -f2 | tr -d '"')

  # Read the first word of ID_LIKE directly
  ID_LIKE=$(grep ^ID_LIKE= /etc/os-release | cut -d= -f2 | tr -d '"' | awk '{print $1}')

  # Check if the ID exists in our map
  if [[ -n "$ID" ]] && [[ -v distro_map["$ID"] ]]; then
    LINUX_DISTRO="${distro_map[$ID]}"
  else
    # If ID is not in the map, check ID_LIKE
    if [[ -n "$ID_LIKE" ]] && [[ -v distro_map["$ID_LIKE"] ]]; then
      LINUX_DISTRO="${distro_map[$ID_LIKE]}"
    fi
    # If no match found, keep unknown
  fi
}
get_distro

# KV Map of Linux Distributions and their packages
declare -A DISTRO_PACKAGES
DISTRO_PACKAGES["rhel"]="bat btop gdu ripgrep"
DISTRO_PACKAGES["fedora"]="bat btop gdu git-delta fzf ripgrep zoxide lsd"
DISTRO_PACKAGES["arch"]="bat btop gdu git-delta fzf ripgrep zoxide lsd fd lazygit fastfetch"
DISTRO_PACKAGES["debian"]="bat btop gdu"

# Function to install packages based on distribution
install_packages() {
  local packages_list_str=("${DISTRO_PACKAGES[$LINUX_DISTRO]}")
  # Ignore the lsp warnings, this is the correct way to convert a string to an array
  read -ra packages <<<"$packages_list_str"

  case "$LINUX_DISTRO" in
  "rhel" | "fedora")
    sudo dnf upgrade --refresh -y
    sudo dnf install -y "${packages[@]}"
    ;;
  "arch")
    sudo pacman -S --needed --noconfirm archlinux-keyring
    sudo pacman -Syu
    sudo pacman -S --needed --noconfirm "${packages[@]}"
    ;;
  "debian")
    sudo apt-get update -y
    sudo apt-get install -y "${packages[@]}"
    sudo rm -f /usr/local/bin/bat
    sudo ln -s /usr/bin/batcat /usr/local/bin/bat
    ;;
  *)
    echo -e "${RED}Error: Unsupported Linux distribution.${NC}"
    return 1
    ;;
  esac

  return 0
}

# Call the install function if distro is defined
if [[ -n "$LINUX_DISTRO" && "$LINUX_DISTRO" != "unknown" ]]; then
  install_packages "$LINUX_DISTRO"
else
  echo -e "${RED}Error: Unsupported Linux distribution.${NC}"
  exit 1
fi

# Function to install the latest release of a GitHub repository
# Usage: install_latest_release "repo" "cmd_local_ver" "asset_suffix" ["alt_util_name"] ["symlink_name"]
install_latest_release_from_gh() {
  local repo=$1 cmd_local_ver=$2 asset_suffix=$3 alt_util_name=$4 symlink_name=$5
  local installed_ver latest_ver latest_release asset_filename asset_url decomp_dir
  local util_bin_fn util_name util_path

  installed_ver=$(eval "$cmd_local_ver" 2>/dev/null)
  latest_release=$(curl -s "https://api.github.com/repos/$repo/releases/latest")
  latest_ver=$(echo "$latest_release" | jq -r '.tag_name // empty')

  # Remove 'v' prefix from latest_ver if it exists
  if [[ $latest_ver == v* ]]; then
    latest_ver=${latest_ver#v}
  fi

  # Compare versions
  if [[ -n "$installed_ver" && "$installed_ver" == "$latest_ver" ]]; then
    echo -e "${GREEN}✔ ${BLUE}$repo is already up to date ($installed_ver).${NC}"
    sleep 2
    return 0
  else
    echo
    echo "Installing $repo ${latest_ver:+v$latest_ver}..."
  fi

  util_name=$(echo "$repo" | awk -F'/' '{print $2}')
  asset_filename=$(echo "$latest_release" | jq -r --arg suffix "$asset_suffix" '.assets[]? | select(.name | endswith($suffix)) | .name' | head -n 1)
  asset_url=$(echo "$latest_release" | jq -r --arg suffix "$asset_suffix" '.assets[]? | select(.name | endswith($suffix)) | .browser_download_url' | head -n 1)

  if [[ -z "$asset_url" || "$asset_url" == "null" ]]; then
    echo -e "${RED}Error: Could not find asset matching suffix '$asset_suffix' for $repo (${SYS_ARCH}).${NC}"
    return 1
  fi

  echo "Downloading $util_name from $asset_url"
  cd /tmp || exit 1
  wget -q -O "$asset_filename" "$asset_url"

  decomp_dir="tmp-$util_name-install"
  echo "Extracting $asset_filename to $decomp_dir"
  rm -rf "$decomp_dir"
  mkdir -p "$decomp_dir"

  if [[ "$asset_filename" == *.zip ]]; then
    unzip -q -o "$asset_filename" -d "$decomp_dir"
  else
    tar -xf "$asset_filename" -C "$decomp_dir"
  fi

  if [ -n "$alt_util_name" ]; then
    util_bin_fn=$alt_util_name
  else
    util_bin_fn=$util_name
  fi

  # Find executable binary
  util_path=$(find "$decomp_dir" -type f -name "$util_bin_fn" -executable 2>/dev/null | head -n 1)
  if [ -z "$util_path" ]; then
    # Fallback in case archive stripped executable permissions
    util_path=$(find "$decomp_dir" -type f -name "$util_bin_fn" 2>/dev/null | head -n 1)
    [[ -n "$util_path" ]] && chmod +x "$util_path"
  fi

  if [ -n "$util_path" ]; then
    sudo install "$util_path" /usr/local/bin
  else
    echo -e "${RED}Error: Executable $util_bin_fn not found in archive.${NC}"
    rm -rf "$asset_filename" "$decomp_dir"
    return 1
  fi

  util_bin_fn=$(basename "$util_bin_fn")

  if [ -f "/usr/local/bin/$util_bin_fn" ]; then
    file_creation_time=$(stat -c %Y "/usr/local/bin/$util_bin_fn")
    current_time=$(date +%s)
    time_diff=$((current_time - file_creation_time))

    if [ $time_diff -le 60 ]; then
      echo -e "${GREEN}✔ ${BLUE}$util_name${NC} has been installed successfully."
    else
      echo "$util_name has already been installed previously."
    fi
  else
    echo -e "${RED}Failed to install $util_name.${NC}"
  fi

  if [ -n "$symlink_name" ]; then
    sudo ln -sf "/usr/local/bin/$util_bin_fn" "/usr/local/bin/$symlink_name"
    ls -lh "/usr/local/bin/$symlink_name"
  fi
  ls -lh "/usr/local/bin/$util_bin_fn"
  "/usr/local/bin/$util_bin_fn" --version 2>/dev/null || true

  printf "Cleaning up...\n"
  rm -rf "$asset_filename" "$decomp_dir"
  return 0
}

# --- Architecture-aware installer functions ---

function install_git-delta() {
  local suffix
  [[ "$SYS_ARCH" == "aarch64" ]] && suffix="aarch64-unknown-linux-gnu.tar.gz" || suffix="x86_64-unknown-linux-musl.tar.gz"
  install_latest_release_from_gh "dandavison/delta" \
    "delta --version | grep -Eo '[0-9]+\.[0-9]+\.[0-9]+'" \
    "$suffix"
}

function install_fzf() {
  local suffix
  [[ "$SYS_ARCH" == "aarch64" ]] && suffix="linux_arm64.tar.gz" || suffix="linux_amd64.tar.gz"
  install_latest_release_from_gh "junegunn/fzf" \
    "fzf --version | grep -Eo '[0-9]+\.[0-9]+\.[0-9]+'" \
    "$suffix"
}

function install_fd() {
  local suffix
  [[ "$SYS_ARCH" == "aarch64" ]] && suffix="aarch64-unknown-linux-gnu.tar.gz" || suffix="x86_64-unknown-linux-gnu.tar.gz"
  install_latest_release_from_gh "sharkdp/fd" \
    "fd --version | grep -Eo '[0-9]+\.[0-9]+\.[0-9]+'" \
    "$suffix"
}

function install_lazygit() {
  local suffix
  [[ "$SYS_ARCH" == "aarch64" ]] && suffix="linux_arm64.tar.gz" || suffix="linux_x86_64.tar.gz"
  install_latest_release_from_gh "jesseduffield/lazygit" \
    "lazygit --version | grep -Eo '[0-9]+\.[0-9]+\.[0-9]+' | head -1" \
    "$suffix"
}

function install_lsd() {
  local suffix
  [[ "$SYS_ARCH" == "aarch64" ]] && suffix="aarch64-unknown-linux-gnu.tar.gz" || suffix="x86_64-unknown-linux-gnu.tar.gz"
  install_latest_release_from_gh "lsd-rs/lsd" \
    "lsd --version | grep -Eo '[0-9]+\.[0-9]+\.[0-9]+'" \
    "$suffix"
}

function install_ripgrep() {
  local suffix
  [[ "$SYS_ARCH" == "aarch64" ]] && suffix="aarch64-unknown-linux-musl.tar.gz" || suffix="x86_64-unknown-linux-musl.tar.gz"
  install_latest_release_from_gh "BurntSushi/ripgrep" \
    "rg --version | head -1 | grep -Eo '[0-9]+\.[0-9]+\.[0-9]+'" \
    "$suffix" "rg"
}

function install_zoxide() {
  local suffix
  [[ "$SYS_ARCH" == "aarch64" ]] && suffix="aarch64-unknown-linux-musl.tar.gz" || suffix="x86_64-unknown-linux-musl.tar.gz"
  install_latest_release_from_gh "ajeetdsouza/zoxide" \
    "zoxide --version | grep -Eo '[0-9]+\.[0-9]+\.[0-9]+'" \
    "$suffix"
}

function install_fastfetch() {
  local suffix
  [[ "$SYS_ARCH" == "aarch64" ]] && suffix="linux-aarch64.tar.gz" || suffix="linux-amd64.tar.gz"
  install_latest_release_from_gh "fastfetch-cli/fastfetch" \
    "fastfetch --version | grep -Eo '[0-9]+\.[0-9]+\.[0-9]+'" \
    "$suffix"
}

case "$LINUX_DISTRO" in
"rhel")
  install_git-delta
  install_fzf
  install_lsd
  install_zoxide
  install_fd
  install_lazygit
  install_fastfetch
  ;;
"fedora")
  install_fd
  install_lazygit
  install_fastfetch
  ;;
"arch")
  :
  ;;
"debian")
  install_git-delta
  install_fzf
  install_lsd
  install_ripgrep
  install_zoxide
  install_fd
  install_lazygit
  install_fastfetch
  ;;
*)
  echo -e "${RED}Error: Unsupported Linux distribution.${NC}"
  exit 1
  ;;
esac

print_post_install_info() {
  echo
  echo "If you see an error like:"
  echo -e "${RED}jq: error (at <stdin>:1): Cannot iterate over null (null)${NC}"
  echo "You have reached the GitHub API rate limit."
  echo "Please wait a while and try again."
  echo
  echo "Examples of shell rc files to integrate these modern utilities:"
  echo -e "${BLUE}https://github.com/hongyanca/dotfiles-linux${NC}"
  echo
}

print_post_install_info
