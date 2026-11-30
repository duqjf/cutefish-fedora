#!/usr/bin/env bash
# Instala o Cutefish (e o Reef) num Fedora recém-instalado, e opcionalmente os
# programas e configurações da pasta fedora-reinstall. Pergunta tudo no início;
# depois roda sem esperar respostas.
#
# Uso (como usuário normal; o script chama o sudo):
#   ./instalar.sh [--original | --modificado] [--reinstall | --sem-reinstall]
#
#   --original        tudo de github.com/cutefishos, como o CutefishOS
#   --modificado      original + minhas modificações (os forks de cutefish-fedora/repos.conf)
#   --reinstall       instala também a fedora-reinstall (programas e configurações pessoais)
#   --sem-reinstall   só o Cutefish
#
# Com a fedora-reinstall, a hibernação e o Ardia são sempre perguntados aqui.
#
# Variáveis do cutefish-fedora-build.sh (SRC, WITH_DM, WITH_QT, WITH_REEF...) continuam valendo.
set -euo pipefail

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
BUILD=$HERE/cutefish-fedora/cutefish-fedora-build.sh
REINSTALL=$HERE/fedora-reinstall/reinstalar-fedora.sh

log() { printf '\n\033[1;34m==> %s\033[0m\n' "$*"; }
die() { printf 'ERRO: %s\n' "$*" >&2; exit 1; }
usage() { sed -n '2,16p' "$0"; exit "${1:-0}"; }

MODE='' WITH_REINSTALL='' HIBER=0 ARDIA=0
while (($#)); do
  case $1 in
    --original) MODE=original ;;
    --modificado) MODE=modificado ;;
    --reinstall) WITH_REINSTALL=1 ;;
    --sem-reinstall) WITH_REINSTALL=0 ;;
    -h|--help) usage ;;
    *) echo "Opção desconhecida: $1" >&2; usage 1 ;;
  esac
  shift
done

[[ $EUID -ne 0 ]] || die 'Execute como usuário normal, sem sudo; o script chama o sudo.'
# shellcheck disable=SC1091
. /etc/os-release
[[ ${ID:-} == fedora ]] || die "Este script é para o Fedora, não para ${ID:-desconhecido}."
[[ -x $BUILD ]] || die "Não achei $BUILD."

# yes_no PERGUNTA PADRÃO(s|n): imprime 1 ou 0.
yes_no() {
  local answer='' hint='[s/N]'
  [[ $2 == s ]] && hint='[S/n]'
  read -rp "$1 $hint " answer || true
  answer=${answer:-$2}
  [[ ${answer,,} == s* ]] && echo 1 || echo 0
}

if [[ -z $MODE ]]; then
  echo 'Qual Cutefish instalar?'
  echo '  1) Original: tudo de github.com/cutefishos, como no CutefishOS'
  echo '  2) Original + minhas modificações (forks de cutefish-fedora/repos.conf)'
  while [[ -z $MODE ]]; do
    read -rp 'Escolha [1/2] (padrão 2): ' answer || true
    case ${answer:-2} in
      1) MODE=original ;;
      2) MODE=modificado ;;
      *) echo 'Responda 1 ou 2.' ;;
    esac
  done
fi
if [[ -z $WITH_REINSTALL ]]; then
  WITH_REINSTALL=$(yes_no 'Instalar também a fedora-reinstall (programas e configurações pessoais)?' s)
fi
if ((WITH_REINSTALL)); then
  [[ -r $REINSTALL ]] || die "Não achei $REINSTALL."
  # Perguntadas aqui, e não pela fedora-reinstall, para não esperar resposta depois do build.
  HIBER=$(yes_no 'Ativar a hibernação (swapfile e suspender, depois hibernar)?' n)
  ARDIA=$(yes_no 'Instalar a nightly mais recente do navegador Ardia?' n)
fi

export FORKS=1
[[ $MODE == original ]] && FORKS=0
export WITH_REEF=${WITH_REEF:-1}
# A hibernação fica com a fedora-reinstall (antes da troca do GRUB pelo systemd-boot).
export HIBERNATE=0

echo
echo 'Resumo:'
if [[ $MODE == original ]]; then
  echo '  Cutefish: original (github.com/cutefishos)'
else
  echo '  Cutefish: original + minhas modificações (repos.conf)'
fi
[[ $WITH_REEF == 1 ]] && echo '  Reef: sim'
if ((WITH_REINSTALL)); then
  echo "  fedora-reinstall: sim (hibernação: $( ((HIBER)) && echo sim || echo não), Ardia: $( ((ARDIA)) && echo sim || echo não))"
else
  echo '  fedora-reinstall: não'
fi
echo "  Código em: ${SRC:-$HOME/cutefish}"
(($(yes_no 'Continuar?' s))) || exit 0

sudo -v
# Mantém o sudo válido durante o build, que demora mais que o timeout padrão.
while sleep 60; do kill -0 $$ 2>/dev/null || exit; sudo -n true 2>/dev/null || true; done </dev/null >/dev/null 2>&1 &
keepalive=$!
trap 'kill "$keepalive" 2>/dev/null || true' EXIT

if ((WITH_REINSTALL)); then
  # prep: dnf.conf, codecs, keyd, fontes e Ghostty da fedora-reinstall, antes do build.
  "$BUILD" prep
else
  "$BUILD" codecs
fi
"$BUILD" deps
"$BUILD" clone
"$BUILD" build
"$BUILD" session
if [[ $WITH_REEF == 1 ]]; then
  "$BUILD" reef
fi

if ((WITH_REINSTALL)); then
  log 'fedora-reinstall'
  opts=(--cutefish)
  if ((HIBER)); then opts+=(--hibernacao); else opts+=(--sem-hibernacao); fi
  if ((ARDIA)); then opts+=(--ardia); else opts+=(--sem-ardia); fi
  bash "$REINSTALL" "${opts[@]}"
fi

log 'Instalação concluída. Reinicie para entrar no Cutefish.'
