#!/usr/bin/env bash
# Compila e instala o desktop Cutefish inteiro (compositor, sessão, apps) num
# Fedora "Minimal Install". Baseado em cutefish/docs/building.md (escrito para
# Debian 13), com as dependências traduzidas para o dnf via pkgconfig().
#
# Uso:
#   ./cutefish-fedora-build.sh prep        # configs da pasta fedora-reinstall + codecs (sudo)
#   ./cutefish-fedora-build.sh codecs      # só RPM Fusion e FFmpeg completo, sem as configs pessoais (sudo)
#   ./cutefish-fedora-build.sh deps        # instala dependências (sudo)
#   ./cutefish-fedora-build.sh clone       # clona/atualiza os repositórios (forks de repos.conf)
#   ./cutefish-fedora-build.sh sync        # atualiza tudo e faz rebase dos forks no main do upstream
#                                          # (PUSH=1 também envia as branches dos forks)
#   ./cutefish-fedora-build.sh build       # compila e instala em /usr (sudo)
#   ./cutefish-fedora-build.sh pam         # repara apenas o PAM do Cutefish
#   ./cutefish-fedora-build.sh check       # verifica PAM e arquivos da sessão, sem sudo
#   ./cutefish-fedora-build.sh session     # serviços de runtime + login
#   ./cutefish-fedora-build.sh reef        # RPM do Reef a partir do .deb oficial (reef-fedora.sh),
#                                          # só se o nightly for mais novo que o instalado (FORCE=1 refaz)
#   ./cutefish-fedora-build.sh all         # tudo acima, em ordem
#
# Variáveis:
#   SRC=~/cutefish        onde clonar
#   WITH_DM=1             usa cutefish-dm (0 = SDDM)
#   WITH_QT=0             1 = compila qt-plugins (tema para apps Qt)
#   WITH_TERMINAL=1       compila o terminal (padrão). A libghostty-vt vem do nightly
#                         do Debian como RPM (reef-fedora.sh ghostty-vt), sem Zig
#   JOBS=$(nproc)
#   FORKS=1               usa os forks de repos.conf (0 = tudo de github.com/cutefishos)
#   FORK_BASE=https://github.com/USUARIO   sobrepõe o FORK_BASE do repos.conf
#   REINSTALL_DIR=../fedora-reinstall           pasta com comum.sh e configs/
#   HIBERNATE=0|1         prep: ativa a hibernação com o configure_hibernation do comum.sh
#   WITH_REEF=1           fixa o cutefish-toolkit no commit do nightly e instala o Reef
#                         (os outros repositórios seguem o upstream; PIN_REPOS=all fixa todos)
#                         (precisa de reef-fedora.sh e keys/ ao lado deste script)
set -euo pipefail

SRC=${SRC:-$HOME/cutefish}
JOBS=${JOBS:-$(nproc)}
WITH_DM=${WITH_DM:-1}
WITH_QT=${WITH_QT:-0}
WITH_TERMINAL=${WITH_TERMINAL:-1}
WITH_REEF=${WITH_REEF:-1}
FORKS=${FORKS:-1}
HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
GH=https://github.com/cutefishos

# Ordem de build de docs/building.md. Cada projeto é instalado antes do próximo.
REQUIRED=(cutefish-toolkit cutefish-framework icons cutefish-core filemanager cutefish-compositor wallpapers)
ORDER=(cutefish-toolkit cutefish-framework qt-plugins icons cutefish-core cutefish-dm
       filemanager terminal xdg-desktop-portal-cutefish settings system-monitor
       text-editor video-player calendar calculator preview cutefish-compositor wallpapers)
# Repositórios que existem na org mas não estão na lista do guia; compilados no fim se existirem.
EXTRA=(clock disk-utility cutefish-computer-use)

log() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }

# Edições locais não commitadas nunca são descartadas: ficam no stash durante a
# troca de commit e são reaplicadas. Se conflitarem, o repositório fica limpo e
# elas continuam em 'git stash list'.
stash_local() {
  [[ -n $(git -C "$1" status --porcelain --untracked-files=no) ]] || return 1
  git -C "$1" stash push -q -m "cutefish-fedora: edições locais $(date +%F_%T)"
}
unstash_local() {
  if git -C "$1" stash pop -q >/dev/null 2>&1; then
    echo "  $(basename "$1"): edições locais reaplicadas"
  else
    git -C "$1" reset -q --hard
    echo "  AVISO $(basename "$1"): edições locais conflitam; ficaram em 'git -C $1 stash list'" >&2
  fi
}
checkout_keep() {  # DIR REF: checkout destacado sem perder edições
  local s=0; stash_local "$1" && s=1
  git -C "$1" checkout -q --detach "$2"
  ((s)) && unstash_local "$1"; return 0
}

# repos.conf: repositórios que vêm de um fork seu, numa branch com os patches
# para o Fedora. Os outros vêm de $GH, na branch padrão.
declare -A FORK_BRANCH=()
load_manifest() {
  local f=$HERE/repos.conf name branch base=
  [[ $FORKS == 1 && -f $f ]] || return 0
  while read -r name branch _; do
    [[ -z $name || $name == \#* ]] && continue
    if [[ $name == FORK_BASE=* ]]; then base=${name#FORK_BASE=}; continue; fi
    FORK_BRANCH[$name]=${branch:-fedora}
  done < "$f"
  FORK_BASE=${FORK_BASE:-$base}
  [[ $FORK_BASE == *SEU_USUARIO* ]] && FORK_BASE=
  return 0
}
fork_url() { [[ -z ${FORK_BASE:-} ]] || echo "$FORK_BASE/$1"; }
reachable() { [[ -n $1 ]] && git ls-remote --exit-code "$1" HEAD >/dev/null 2>&1; }

# A branch local e a do fork divergem sempre que uma delas foi rebaseada sobre um
# upstream mais novo e a outra não (um 'sync' sem PUSH=1, ou um sync em outra
# máquina). Compara os patches, não os hashes: se um lado já tem todos os patches
# do outro, fica esse lado, sem aviso. Só avisa quando cada lado tem patch próprio.
reconcile_fork() {
  local r=$1 b=$2 d=$3 only_fork only_local
  read -r only_fork only_local < <(git -C "$d" rev-list --left-right --count --cherry-pick "origin/$b...$b")
  if ((only_fork == 0)); then
    echo "  $r: a branch $b local já tem os patches do fork, rebaseados sobre um upstream mais novo; mantive a local"
  elif ((only_local == 0)); then
    git -C "$d" reset -q --keep "origin/$b"
    echo "  $r: o fork já tem os patches da branch $b local, rebaseados sobre um upstream mais novo; atualizei a local"
  else
    echo "  AVISO $r: a branch $b local e a do fork têm patches diferentes; mantive a local. Compare com:" >&2
    echo "    git -C $d log --oneline --left-right --cherry-pick origin/$b...$b" >&2
  fi
}

# Repositório com fork: origin = seu fork, upstream = cutefishos, e o checkout fica
# na branch local (não destacado), para você commitar nela.
update_fork() {
  local r=$1 b=$2 d=$SRC/$1 url up=$GH/$1 s=0
  url=$(fork_url "$r")
  git -C "$d" remote get-url upstream >/dev/null 2>&1 || git -C "$d" remote add upstream "$up"
  git -C "$d" remote set-url upstream "$up"
  if reachable "$url"; then
    git -C "$d" remote set-url origin "$url"
    git -C "$d" fetch -q origin
  else
    echo "  $r: fork não acessível (${url:-FORK_BASE não definido em repos.conf}); uso a branch local $b"
  fi
  git -C "$d" fetch -q upstream
  git -C "$d" remote set-head upstream -a >/dev/null
  stash_local "$d" && s=1
  if git -C "$d" show-ref -q --verify "refs/heads/$b"; then
    git -C "$d" checkout -q "$b"
    if [[ $(git -C "$d" remote get-url origin) != "$up" ]] &&
       git -C "$d" show-ref -q --verify "refs/remotes/origin/$b"; then
      git -C "$d" merge -q --ff-only "origin/$b" 2>/dev/null || reconcile_fork "$r" "$b" "$d"
    fi
  elif git -C "$d" show-ref -q --verify "refs/remotes/origin/$b"; then
    git -C "$d" checkout -q -b "$b" --track "origin/$b"
  else
    git -C "$d" checkout -q -b "$b" upstream/HEAD
    echo "  AVISO $r: não achei a branch $b; criei a partir do upstream, sem seus patches" >&2
  fi
  ((s)) && unstash_local "$d"; return 0
}


REINSTALL_DIR=${REINSTALL_DIR:-$(dirname -- "$HERE")/fedora-reinstall}
HIBERNATE=${HIBERNATE:-0}

# Partes da sua pasta fedora-reinstall que independem do KDE e devem vir antes do
# build: o dnf.conf e o RPM Fusion fazem o Cutefish ser compilado já contra o
# FFmpeg completo. As funções vêm do próprio comum.sh (sem copiar código); as
# partes do KDE (kdeglobals, plasmakeyboardrc, portal KDE, PowerDevil, apps KDE)
# ficam de fora porque o Cutefish tem compositor, portal e configurações próprios.
prep() {
  [[ -r $REINSTALL_DIR/comum.sh && -d $REINSTALL_DIR/configs ]] ||
    { echo "Não achei $REINSTALL_DIR/comum.sh e configs/. Ajuste REINSTALL_DIR."; exit 1; }
  local ourlog; ourlog=$(declare -f log)
  # shellcheck disable=SC2034 # lido por comum.sh
  SCRIPT_DIR=$REINSTALL_DIR
  # shellcheck source=/dev/null
  . "$REINSTALL_DIR/comum.sh"
  eval "$ourlog"
  # A hibernação do comum.sh termina configurando o PowerDevil (KDE). No Cutefish não existe.
  configure_kde_hibernation() { echo "  (PowerDevil/KDE ignorado no Cutefish)"; }
  [[ $EUID -ne 0 ]] || { echo "Rode como usuário normal; o script chama o sudo."; exit 1; }
  sudo -v

  log "dnf.conf (downloads paralelos, defaultyes)"
  sudo install -m 0644 "$CONFIG_DIR/system/dnf.conf" /etc/dnf/dnf.conf

  codecs

  log "keyd v2.6.0 + Caps Lock (configs/system/capslock.conf)"
  sudo dnf install -y gcc make git
  local kt; kt=$(mktemp -d -t keyd.XXXXXXXX)
  git clone --depth 1 --branch v2.6.0 https://github.com/rvaiya/keyd.git "$kt"
  make -C "$kt"; sudo make -C "$kt" install; rm -rf -- "$kt"
  sudo systemctl daemon-reload
  configure_keyd

  log "Fn Lock ASUS (só em hardware ASUS)"
  configure_asus_fnlock

  log "Fontes: SF Pro / SF Mono da Apple + JetBrainsMono Nerd Font"
  sudo dnf install -y 7zip cpio gzip tar xz fontconfig
  install_apple_font SF-Pro
  install_apple_font SF-Mono
  install -d "$DATA_HOME/fonts/JetBrainsMono"
  curl -fsSL https://github.com/ryanoasis/nerd-fonts/releases/latest/download/JetBrainsMono.tar.xz |
    tar -xJ -C "$DATA_HOME/fonts/JetBrainsMono"
  fc-cache -f "$DATA_HOME/fonts/JetBrainsMono"
  verify_fonts
  # O Cutefish grava ~/.config/fontconfig/conf.d/99-cutefish.conf (rgb + hintfull).
  # Arquivos são lidos em ordem alfabética e o último vence: com o nome original,
  # 99-apple-rendering.conf perderia para 99-cutefish.conf.
  install -d "$CONFIG_HOME/fontconfig/conf.d"
  install -m 0644 "$CONFIG_DIR/fonts/99-apple-rendering.conf" \
    "$CONFIG_HOME/fontconfig/conf.d/99-zz-apple-rendering.conf"

  log "Config do Ghostty e PATH"
  install -d "$CONFIG_HOME/ghostty"
  install -m 0644 "$CONFIG_DIR/ghostty/config" "$CONFIG_HOME/ghostty/config"
  ensure_local_bin_in_path

  if [[ $HIBERNATE == 1 ]]; then
    log "Hibernação (swapfile, resume=, dracut, SELinux swapfile_t)"
    sudo dnf install -y btrfs-progs policycoreutils-python-utils
    configure_hibernation
  fi
}

# RPM Fusion e FFmpeg completo antes do build: sem eles o video-player (mpv) não
# compila e o Cutefish linka contra o ffmpeg-free. Não depende da fedora-reinstall.
codecs() {
  [[ $EUID -ne 0 ]] || { echo "Rode como usuário normal; o script chama o sudo."; exit 1; }
  sudo dnf install -y dnf5-plugins curl

  log "RPM Fusion + OpenH264, antes do build"
  local rel; rel=$(rpm -E %fedora)
  sudo dnf install -y \
    "https://mirrors.rpmfusion.org/free/fedora/rpmfusion-free-release-${rel}.noarch.rpm" \
    "https://mirrors.rpmfusion.org/nonfree/fedora/rpmfusion-nonfree-release-${rel}.noarch.rpm"
  sudo dnf config-manager setopt fedora-cisco-openh264.enabled=1
  sudo dnf upgrade --refresh -y

  log "FFmpeg completo e VA-API (o Cutefish vai linkar contra ele)"
  sudo dnf swap -y ffmpeg-free ffmpeg --allowerasing || sudo dnf install -y ffmpeg
  sudo dnf install -y ffmpeg-libs ffmpeg-devel libva libva-utils
  if grep -qs 0x8086 /sys/class/drm/card*/device/vendor; then
    sudo dnf swap -y libva-intel-media-driver intel-media-driver --allowerasing ||
      sudo dnf install -y intel-media-driver
    sudo dnf install -y libva-intel-driver
  fi
}

deps() {
  log "Ferramentas de build"
  sudo dnf install -y git cmake ninja-build pkgconf-pkg-config clang gcc-c++ \
    python3 gettext curl minisign gtk-update-icon-cache cargo rust

  log "Bibliotecas (por módulo pkg-config, como o guia sugere para Fedora)"
  local pcs=(
    # Wayland e gráficos
    wayland-client wayland-server wayland-egl wayland-scanner wayland-protocols
    egl glesv2 gbm libdrm
    # Entrada, seat, sistema
    xkbcommon libinput libseat libudev libsystemd pam
    # Fontes e texto
    fontconfig freetype2 harfbuzz icu-uc icu-i18n expat
    # Imagens
    libpng libjpeg zlib libwebp libtiff-4 libheif libjxl lcms2 libopenjp2 libhwy absl_base
    # Áudio e mídia (ffmpeg-free do Fedora; codecs completos vêm do RPM Fusion)
    libpipewire-0.3 libspa-0.2 libavcodec libavformat libavutil libswscale libva
    # XWayland
    xcb xcb-composite xcb-xfixes xcb-shape xcb-sync xcursor
    # Outros
    libarchive fuse3 libmtp smbclient libssh libzip libxcrypt libpcre2-8
    # Apps opcionais
    mpv libcurl libical
  )
  local args=(); for p in "${pcs[@]}"; do args+=("pkgconfig($p)"); done
  sudo dnf install -y --skip-unavailable "${args[@]}"
  # Alguns são encontrados pelo nome e não por pkg-config
  sudo dnf install -y --skip-unavailable libxcrypt-devel gtest-devel
  # filemanager (imagens de disco, commit 3887a85 de 2026-11-23): zlib, bzip2, LZMA e LZFSE.
  # O docs/building.md ainda não lista bzip2, LZMA e LZFSE. Sem --skip-unavailable: se faltar, falha já aqui.
  sudo dnf install -y bzip2-devel xz-devel lzfse-devel

  # --skip-unavailable esconde o que faltou; mostra agora em vez de no meio do build.
  local miss=()
  for p in "${pcs[@]}" bzip2 liblzma libwebpdemux harfbuzz-subset libjxl_threads \
           absl_flat_hash_set absl_inlined_vector absl_cleanup; do
    pkg-config --exists "$p" || miss+=("$p")
  done
  [[ -f /usr/include/lzfse.h ]] || miss+=(lzfse.h)
  if ((${#miss[@]})); then
    echo "AVISO: módulos ainda ausentes: ${miss[*]}"
    echo "  (mpv e ffmpeg completos vêm do RPM Fusion: rode '$0 prep' antes)"
  fi

  if [[ $WITH_QT == 1 ]]; then
    sudo dnf install -y qt6-qtbase-devel qt6-qtbase-private-devel \
      qt6-qtdeclarative-devel 'pkgconfig(librsvg-2.0)'
  fi

  log "Serviços de runtime (equivalentes Fedora da lista do guia)"
  sudo dnf install -y accountsservice polkit gsettings-desktop-schemas xdg-user-dirs \
    glibc-langpack-pt glibc-langpack-en NetworkManager NetworkManager-wifi bluez upower \
    power-profiles-daemon udisks2 fuse3 pipewire pipewire-pulseaudio wireplumber \
    gnome-keyring gnome-keyring-pam xdg-desktop-portal xorg-x11-server-Xwayland \
    adwaita-icon-theme policycoreutils-python-utils mesa-dri-drivers mesa-vulkan-drivers PackageKit \
    google-noto-sans-fonts google-noto-emoji-fonts liberation-fonts \
    glibc-locale-source libxcrypt dbus-tools authselect fprintd-pam tar
  # glibc-locale-source = "locales" do Debian: o serviço cutefish-locales gera com
  # localedef os idiomas escolhidos em Ajustes (lê /usr/share/i18n/locales).
  # dbus-tools = dbus-send (o "dbus-bin" do Debian): o AppRuntime chama para o atalho de captura de tela.
}

update_repos() {
  load_manifest
  mkdir -p "$SRC"; cd "$SRC"
  local r url
  for r in "${ORDER[@]}" "${EXTRA[@]}"; do
    if [[ -n ${FORK_BRANCH[$r]:-} ]]; then
      if [[ ! -d $r/.git ]]; then
        url=$(fork_url "$r")
        if reachable "$url"; then log "Clonando $r do seu fork"; git clone -q "$url" "$r"
        else log "Clonando $r do upstream (fork não acessível)"; git clone -q "$GH/$r" "$r"; fi
      else
        log "Atualizando $r (fork, branch ${FORK_BRANCH[$r]})"
      fi
      update_fork "$r" "${FORK_BRANCH[$r]}"
    elif [[ -d $r/.git ]]; then
      # Pode estar fixado num commit (pin do Reef): volta para a ponta e o pin refaz.
      # Com FORKS=0, um clone que já foi de fork (tem "upstream") segue o cutefishos;
      # a branch do fork fica intacta.
      local rem=origin
      if git -C "$r" remote get-url upstream >/dev/null 2>&1; then
        rem=upstream; git -C "$r" remote set-url upstream "$GH/$r"
      fi
      log "Atualizando $r"; git -C "$r" fetch -q "$rem"
      git -C "$r" remote set-head "$rem" -a >/dev/null
      checkout_keep "$SRC/$r" "$rem/HEAD"
    elif git ls-remote --exit-code "$GH/$r" HEAD >/dev/null 2>&1; then
      log "Clonando $r"; git clone -q "$GH/$r"
    else
      echo "  (pulando $r: repositório não encontrado)"
    fi
  done
}

# Rebase da branch de cada fork sobre o main do upstream. Com PUSH=1, envia
# para o fork (--force-with-lease, porque o rebase reescreve a branch).
sync_forks() {
  local r b d n s
  for r in "${!FORK_BRANCH[@]}"; do
    b=${FORK_BRANCH[$r]}; d=$SRC/$r; s=0
    [[ -d $d/.git ]] || continue
    [[ $(git -C "$d" symbolic-ref -q --short HEAD) == "$b" ]] ||
      { echo "  AVISO $r: não está na branch $b; pulei" >&2; continue; }
    stash_local "$d" && s=1
    if git -C "$d" rebase -q upstream/HEAD >/dev/null 2>&1; then
      n=$(git -C "$d" rev-list --count upstream/HEAD..HEAD)
      echo "  $r: $b com $n patch(es) sobre o upstream $(git -C "$d" rev-parse --short upstream/HEAD)"
      if [[ ${PUSH:-0} == 1 ]]; then
        if [[ $(git -C "$d" remote get-url origin) == "$GH/$r" ]]; then
          echo "  $r: origin ainda é o upstream; defina FORK_BASE em repos.conf para enviar" >&2
        elif git -C "$d" show-ref -q --verify "refs/remotes/origin/$b" &&
             [[ $(git -C "$d" rev-list --count --cherry-pick --left-only "origin/$b...$b") != 0 ]]; then
          # O push reescreve a branch do fork: não envia se ela tem patch que a local não tem.
          echo "  AVISO $r: o fork tem patches que a branch $b local não tem; não enviei" >&2
        else
          git -C "$d" push -q -u --force-with-lease origin "$b" && echo "  $r: enviado para o fork"
        fi
      fi
    else
      git -C "$d" rebase --abort
      echo "  AVISO $r: conflito no rebase; nada mudou. Resolva com: git -C $d rebase upstream/HEAD" >&2
    fi
    ((s)) && unstash_local "$d"
  done
  return 0
}

sync() {
  update_repos
  log "Rebase dos forks sobre o upstream"
  sync_forks
  fetch_dependencies
}

clone() {
  update_repos
  if [[ $WITH_REEF == 1 ]]; then
    # O Reef é binário e liga no libcutefish-toolkit do nightly do Debian (ABI C++
    # interno): o toolkit fica no mesmo commit. Os outros repositórios seguem o upstream.
    SRC=$SRC "$HERE/reef-fedora.sh" pin
  fi
  fetch_dependencies
}

fetch_dependencies() {
  log "Baixando Skia e PDFium nas revisões fixadas"
  (cd cutefish-toolkit && ./scripts/fetch-skia.sh)
  (cd cutefish-framework && ./scripts/fetch-pdfium.sh)
}

skip() {
  local r=$1
  [[ ! -d $SRC/$r ]] && return 0
  [[ $r == qt-plugins && $WITH_QT != 1 ]] && return 0
  [[ $r == cutefish-dm && $WITH_DM != 1 ]] && return 0
  if [[ $r == terminal ]]; then
    [[ $WITH_TERMINAL != 1 ]] && return 0
    pkg-config --exists cutefish-ghostty-vt || SRC=$SRC "$HERE/reef-fedora.sh" ghostty-vt ||
      { echo "  terminal: não consegui a libghostty-vt (rode '$HERE/reef-fedora.sh ghostty-vt')"; return 0; }
  fi
  # Opcionais com dependências fora do repositório base: pula em vez de derrubar o build.
  if [[ $r == video-player ]] && ! pkg-config --exists 'mpv >= 2.0'; then
    echo "  video-player: falta mpv-devel (RPM Fusion; rode '$0 prep')"; return 0
  fi
  if [[ $r == calendar ]] && ! pkg-config --exists libcurl libical; then
    echo "  calendar: falta libcurl-devel/libical-devel"; return 0
  fi
  return 1
}

# Servidor MCP do computer-use (Rust). O .cargo/config.toml do repositório compila
# offline com os crates do Debian; o Fedora não tem as mesmas versões (jpeg-encoder
# 0.6), então o cargo roda fora da pasta, para não ler esse arquivo, e usa o crates.io.
# O compositor só confia no binário em /usr/bin/cutefish-computer-use.
build_computer_use() {
  local r=cutefish-computer-use
  log "Compilando $r"
  (cd "$SRC/build" && cargo build --release --manifest-path "$SRC/$r/Cargo.toml" --target-dir "$SRC/build/$r")
  rm -f "$SRC/$r/Cargo.lock"
  sudo install -m 0755 "$SRC/build/$r/release/$r" /usr/bin/$r
  sudo restorecon /usr/bin/cutefish-computer-use
  register_computer_use
}

# Registra o servidor no Claude Code (escopo do usuário), se ele estiver instalado.
register_computer_use() {
  command -v claude >/dev/null 2>&1 || { echo "  Claude Code não encontrado; depois rode: claude mcp add -s user cutefish -- /usr/bin/cutefish-computer-use"; return 0; }
  claude mcp get cutefish >/dev/null 2>&1 ||
    claude mcp add -s user cutefish -- /usr/bin/cutefish-computer-use
}

fail() { echo "ERRO: $*" >&2; exit 1; }

check_pam_base() {
  local stack
  # shellcheck disable=SC1091
  . /etc/os-release
  [[ $ID == fedora ]] || fail "Este instalador exige Fedora."
  [[ $WITH_DM == 0 || $WITH_DM == 1 ]] || fail "Use WITH_DM=0 ou 1."
  if ! rpm -q fprintd-pam >/dev/null; then
    echo "AVISO: falta fprintd-pam para desbloqueio por digital. Instale com sudo dnf install fprintd-pam." >&2
  fi
  authselect check || fail "Revise a configuração do authselect antes de continuar."
  for stack in system-auth password-auth postlogin; do
    [[ -s /etc/pam.d/$stack ]] || fail "Falta /etc/pam.d/$stack."
  done
}

check_session() {
  local file
  local -a programs=(/usr/bin/cutefish-{wayland-session,session,compositor} /usr/libexec/cutefish-auth-helper)
  if [[ $WITH_DM == 1 ]]; then
    programs+=(/usr/bin/cutefish-dm /usr/libexec/cutefish-dm-{helper,session})
    [[ -s /usr/lib/systemd/system/cutefish-dm.service ]] || fail "Falta a unidade cutefish-dm.service."
  fi
  for file in "${programs[@]}"; do
    [[ -x $file ]] || fail "Executável ausente: $file. Rode o build."
  done
  [[ -s /usr/share/wayland-sessions/cutefish-wayland.desktop ]] || fail "Falta a sessão Wayland."
}

# A troca por rename mantém cada serviço legível mesmo se a instalação parar.
install_pam_file() (
  local src=$1 dest=$2 tmp
  tmp=$(sudo mktemp /etc/pam.d/.cutefish.XXXXXXXX)
  trap 'sudo rm -f -- "$tmp"' EXIT
  sudo install -Z -m 0644 -o root -g root "$src" "$tmp"
  sudo mv -fT "$tmp" "$dest"
  trap - EXIT
  sudo restorecon "$dest"
)

pam_files() {
  local action=$1 name src dest
  local -a names=(cutefish-auth cutefish-auth-fingerprint)
  if [[ $WITH_DM == 1 ]]; then names+=(cutefish-dm cutefish-dm-greeter); fi
  for name in "${names[@]}"; do
    src=$HERE/pam.d/$name
    [[ -s $src ]] || fail "Falta $src."
    if grep -Eq '^[^#]*(common-|@include|/etc/default/locale)' "$src"; then
      fail "Regra do Debian em $src."
    fi
  done
  for name in "${names[@]}"; do
    src=$HERE/pam.d/$name
    dest=/etc/pam.d/$name
    if [[ $action == install ]]; then install_pam_file "$src" "$dest"; fi
    cmp -s "$src" "$dest" || fail "$dest difere da configuração Fedora. Rode '$0 pam'."
  done
}

repair_pam() {
  check_pam_base
  log "PAM do Cutefish para Fedora"
  pam_files install
}

# O upstream instala regras de Debian. Só a árvore /usr sai do diretório
# temporário. Uma falha nos próximos projetos não deixa o login quebrado.
install_with_fedora_pam() (
  local stage
  stage=$(mktemp -d)
  trap 'sudo rm -rf -- "$stage"' EXIT
  sudo env DESTDIR="$stage" cmake --install "$SRC/build/$1"
  [[ -d $stage/usr && ! -e $stage/usr/lib/pam.d && ! -e $stage/usr/etc ]] ||
    fail "Layout inesperado no install de $1."
  if [[ $1 == cutefish-dm ]]; then
    sudo sed -i 's|^EnvironmentFile=-/etc/default/locale$|EnvironmentFile=-/etc/locale.conf|' \
      "$stage/usr/lib/systemd/system/cutefish-dm.service"
  fi
  # Instala o PAM antes dos executáveis, inclusive numa atualização parcial.
  pam_files install
  sudo tar -C "$stage/usr" -cf - . | sudo tar -C /usr --no-overwrite-dir -xf -
)

build_one() {
  local r=$1
  if [[ $r == cutefish-computer-use ]]; then build_computer_use; return; fi
  log "Compilando $r"
  if [[ $r == cutefish-core ]]; then
    # A pasta /Applications pertence ao grupo de administradores, que no código é o
    # "sudo" do Debian. No Fedora é "wheel" (sem isso: "No group sudo" ao instalar apps).
    sed -i 's/std::string group = "sudo";/std::string group = "wheel";/' \
      "$SRC/$r/applicationsfolder/applicationsfolderservice.h"
    grep -q 'group = "wheel"' "$SRC/$r/applicationsfolder/applicationsfolderservice.h" ||
      echo "AVISO: não consegui trocar o grupo sudo -> wheel no cutefish-core (código mudou?)"
  fi
  cmake -S "$SRC/$r" -B "$SRC/build/$r" -G Ninja \
    -DCMAKE_INSTALL_PREFIX=/usr -DCMAKE_BUILD_TYPE=Release -DBUILD_TESTING=OFF
  cmake --build "$SRC/build/$r" --parallel "$JOBS"
  case $r in
    cutefish-dm|cutefish-compositor) install_with_fedora_pam "$r" ;;
    *) sudo cmake --install "$SRC/build/$r" ;;
  esac
  sudo ldconfig
  # Limita a correção aos arquivos deste projeto, inclusive se o próximo falhar.
  local manifest=$SRC/build/$r/install_manifest.txt
  if [[ -s $manifest ]]; then
    awk '/^\/(usr|etc)\// {print}' "$manifest" | sudo restorecon -i -f -
  fi
}

build() {
  check_pam_base
  if [[ $WITH_DM == 1 ]]; then REQUIRED+=(cutefish-dm); fi
  for r in "${REQUIRED[@]}"; do
    [[ -d $SRC/$r ]] || { echo "Falta o repositório obrigatório $r. Rode: $0 clone"; exit 1; }
  done
  for r in "${ORDER[@]}" "${EXTRA[@]}"; do
    skip "$r" || build_one "$r"
  done
  pam_files verify
}

session() {
  check_session
  repair_pam
  log "Serviços"
  sudo systemctl enable --now NetworkManager bluetooth accounts-daemon upower udisks2 power-profiles-daemon || true
  # /Applications para apps Mac (Reef). No Fedora o grupo administrativo é wheel.
  sudo install -d -m 2775 -o root -g wheel /Applications
  sudo semanage fcontext -a -t usr_t '/Applications(/.*)?' 2>/dev/null || true
  sudo restorecon -R /Applications || true

  # O xdg-desktop-portal do Fedora tem Requisite=graphical-session.target, e o
  # cutefish-session não ativa esse target. Sem ele o portal não sobe, e os apps
  # (Helium, Edge, Electron) caem no seletor de arquivos do GTK em vez do Files.
  # Um target da sessão que se prende a graphical-session.target, iniciado pelo autostart.
  log "graphical-session.target para os portais (seletor de arquivos do Files)"
  sudo tee /usr/lib/systemd/user/cutefish-session.target >/dev/null <<'UNIT'
[Unit]
Description=Cutefish session
BindsTo=graphical-session.target
Wants=graphical-session-pre.target
After=graphical-session-pre.target
UNIT
  sudo tee /usr/libexec/cutefish-fedora-session-target >/dev/null <<'SH'
#!/bin/sh
# Leva o ambiente da sessão ao systemd (redundante com dbus-update-activation-environment,
# mas não depende do dbus-tools) e ativa graphical-session.target.
systemctl --user import-environment WAYLAND_DISPLAY DISPLAY XDG_CURRENT_DESKTOP \
  XDG_SESSION_TYPE XDG_SESSION_DESKTOP DESKTOP_SESSION
exec systemctl --user start cutefish-session.target
SH
  sudo chmod 0755 /usr/libexec/cutefish-fedora-session-target
  sudo tee /etc/xdg/autostart/cutefish-fedora-session-target.desktop >/dev/null <<'DESK'
[Desktop Entry]
Type=Application
Name=Cutefish systemd session target
Exec=/usr/libexec/cutefish-fedora-session-target
OnlyShowIn=Cutefish;
NoDisplay=true
DESK
  sudo restorecon /usr/libexec/cutefish-fedora-session-target /usr/lib/systemd/user/cutefish-session.target || true

  if [[ $WITH_DM == 1 ]]; then
    log "Login: cutefish-dm"
    # Como no docs/building.md: o greeter precisa da home (config e cache do toolkit).
    id cutefish-greeter >/dev/null 2>&1 || sudo useradd --system --user-group --create-home \
      --home-dir /var/lib/cutefish-greeter --shell /usr/sbin/nologin cutefish-greeter
    local home
    home=$(getent passwd cutefish-greeter | cut -d: -f6)
    [[ $home == /var/lib/cutefish-greeter ]] || fail "Home inesperada do cutefish-greeter: $home"
    sudo install -d -m 0700 -o cutefish-greeter -g "$(id -gn cutefish-greeter)" "$home"
    sudo restorecon "$home"
    # A unit lê /etc/default/locale (Debian); no Fedora o idioma está em /etc/locale.conf.
    sudo install -d /etc/systemd/system/cutefish-dm.service.d
    printf '[Service]\nEnvironmentFile=\nEnvironmentFile=-/etc/locale.conf\n' |
      sudo tee /etc/systemd/system/cutefish-dm.service.d/fedora-locale.conf >/dev/null
    # O Fedora usa o kmscon no tty1 (o Debian usa getty). Em segundo plano ele ainda lê o
    # teclado e trava no zoom (Ctrl+- / Ctrl+=); o OnFailure sobe getty@tty1, que conflita
    # com o DM e derruba a sessão. O DM assume o tty1, como faz com o getty.
    printf '[Unit]\nConflicts=kmsconvt@tty1.service\nAfter=kmsconvt@tty1.service\n' |
      sudo tee /etc/systemd/system/cutefish-dm.service.d/fedora-kmscon.conf >/dev/null
    sudo systemctl daemon-reload
    sudo systemctl enable --force cutefish-dm.service
  else
    log "Login: SDDM (sessão 'Cutefish (Wayland)')"
    sudo dnf install -y sddm
    sudo systemctl enable --force sddm.service
  fi
  sudo systemctl set-default graphical.target
  echo "Pronto. Reinicie para entrar no Cutefish."
}

case ${1:-} in
  pam) repair_pam ;;
  check)
    check_pam_base
    pam_files verify
    check_session
    if [[ $WITH_DM == 1 ]]; then
      id cutefish-greeter >/dev/null 2>&1 && [[ -d /var/lib/cutefish-greeter ]] ||
        fail "Falta o usuário ou a pasta do greeter. Rode '$0 session'."
    fi
    echo "PAM e arquivos da sessão Cutefish conferidos."
    ;;
  prep) prep ;; codecs) codecs ;; deps) deps ;; clone) clone ;; sync) sync ;; build) build ;; session) session ;;
  reef) SRC=$SRC "$HERE/reef-fedora.sh" update ;;
  all) prep; deps; clone; build
       if [[ $WITH_REEF == 1 ]]; then SRC=$SRC "$HERE/reef-fedora.sh" update; fi
       session ;;
  *) sed -n '2,34p' "$0"; exit 1 ;;
esac
