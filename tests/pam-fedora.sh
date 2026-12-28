#!/usr/bin/env bash
# Teste sem privilégios. Com --local, usa os binários já compilados em $SRC.
set -euo pipefail
base=$(cd "$(dirname "$0")/../cutefish-fedora" && pwd)
root=$(mktemp -d)
trap 'rm -rf -- "$root"' EXIT
mkdir -p "$root"/{usr,etc/pam.d,build}
cp -r "$base/pam.d" "$root"
# Redireciona apenas os destinos do instalador. Nenhuma chamada ao sudo real.
sed -e '/^case ${1:-} in/,$d' \
    -e "s|/etc/pam.d/|$root/etc/pam.d/|g" \
    -e "s|tar -C /usr |tar -C $root/usr |" \
    "$base/cutefish-fedora-build.sh" > "$root/functions.sh"
# shellcheck source=/dev/null
. "$root/functions.sh"
sudo() {
  case $1 in
    install) shift; install -m 0644 "${@: -2}" ;;
    restorecon) : ;;
    env|tar|sed|mktemp|mv|rm) command "$@" ;;
    *) echo "Comando inesperado: $*" >&2; exit 1 ;;
  esac
}

for project in cutefish-dm cutefish-compositor; do
  out=$root/build/$project
  mkdir -p "$out"
  if [[ ${1:-} == --local ]]; then
    # O CMake grava o manifesto no build. Redirecione essa escrita também.
    sed "s|file(WRITE \"$SRC/build/$project/|file(WRITE \"$out/|g" \
      "$SRC/build/$project/cmake_install.cmake" > "$out/cmake_install.cmake"
  else
    printf '@include common-session\n' > "$out/cutefish-dm"
    printf 'EnvironmentFile=-/etc/default/locale\n' > "$out/cutefish-dm.service"
    cat > "$out/cmake_install.cmake" <<CMAKE
file(INSTALL DESTINATION "/etc/pam.d" TYPE FILE FILES "$out/cutefish-dm")
file(INSTALL DESTINATION "/usr/lib/systemd/system" TYPE FILE FILES "$out/cutefish-dm.service")
CMAKE
    if [[ $project == cutefish-compositor ]]; then
      sed -i '/systemd/d' "$out/cmake_install.cmake"
      echo "file(MAKE_DIRECTORY \"\$ENV{DESTDIR}/usr\")" >> "$out/cmake_install.cmake"
    fi
  fi
done
SRC=$root
export WITH_DM=1
for project in cutefish-dm cutefish-compositor; do
  install_with_fedora_pam "$project" >/dev/null
  pam_files verify
done
grep -Fxq 'EnvironmentFile=-/etc/locale.conf' "$root/usr/lib/systemd/system/cutefish-dm.service"
if grep -ER '^[^#]*(common-|@include|/etc/default/locale)' "$root/etc/pam.d"; then exit 1; fi

# O subprocesso precisa de errexit ativo, inclusive no teste de falha.
echo 'message(FATAL_ERROR "interrompido")' >> "$root/build/cutefish-dm/cmake_install.cmake"
set +e
( set -e; install_with_fedora_pam cutefish-dm ) >"$root/log" 2>&1
status=$?
set -e
[[ $status != 0 ]]
grep -q interrompido "$root/log"
pam_files verify
printf '@include common-account\n' > "$root/etc/pam.d/cutefish-dm"
if (pam_files verify) 2>/dev/null; then exit 1; fi
WITH_DM=0 pam_files install
grep -q common-account "$root/etc/pam.d/cutefish-dm"
pam_files install
pam_files verify
echo 'PAM do Fedora OK'
