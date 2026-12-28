# cutefish-fedora

Compilador **não oficial** do [Cutefish](https://github.com/cutefishos) para o Fedora. Compila o desktop a partir do código-fonte, reempacota o Reef (a camada que roda apps do Mac) como RPM e, se você quiser, instala também os meus programas e configurações. Não tem ligação com o projeto Cutefish.

## Instalação

Num Fedora recém-instalado (o Minimal Install basta), como usuário normal:

```bash
git clone https://github.com/duqjf/cutefish-fedora
cd cutefish-fedora
./instalar.sh
```

O script pergunta tudo no começo, mostra um resumo e depois roda sem esperar respostas. O sudo é pedido uma vez e fica válido até o fim. Ao terminar, reinicie.

### Opções do `instalar.sh`

As duas primeiras perguntas têm opções de linha de comando que as pulam:

| Opção | O que faz |
| --- | --- |
| `--original` | Instala o Cutefish com tudo de `github.com/cutefishos`, como no CutefishOS. |
| `--modificado` | Instala o original mais as minhas modificações, que são os forks listados em [`repos.conf`](cutefish-fedora/repos.conf). É o padrão. |
| `--reinstall` | Instala também a [`fedora-reinstall`](fedora-reinstall/README.md), com os programas e as configurações pessoais. É o padrão. |
| `--sem-reinstall` | Instala só o Cutefish e o Reef. |

Mesmo no modo original, o build aplica os ajustes sem os quais o Cutefish não funciona no Fedora: o grupo `wheel` no lugar do `sudo`, o PAM do login no formato do Fedora, os rótulos do SELinux e o `graphical-session.target` para os portais.

Sem a fedora-reinstall, antes do build entram só o RPM Fusion e o FFmpeg completo, de que o player de vídeo precisa. Com ela, entram também as configurações pessoais que não dependem do KDE. No fim, a fedora-reinstall roda com `--cutefish`.

## `cutefish-fedora/cutefish-fedora-build.sh`

É o script que faz o trabalho. O `instalar.sh` só chama as etapas dele em ordem. Cada etapa também pode ser rodada sozinha:

| Etapa | O que faz |
| --- | --- |
| `prep` | Grava o `dnf.conf` da fedora-reinstall e roda o `codecs`. Depois instala o keyd com a regra do Caps Lock, o Fn Lock da ASUS (só em hardware ASUS), as fontes SF Pro, SF Mono e JetBrainsMono Nerd Font, a suavização de fontes, a configuração do Ghostty e `~/.local/bin` no `PATH`. Com `HIBERNATE=1`, ativa a hibernação. |
| `codecs` | Ativa o RPM Fusion e o OpenH264, atualiza o sistema e troca o `ffmpeg-free` pelo FFmpeg completo, com VA-API e os drivers Intel quando há GPU Intel. |
| `deps` | Instala as ferramentas de build, as bibliotecas (por módulo pkg-config) e os serviços de que a sessão precisa: NetworkManager, Bluetooth, PipeWire, portais, polkit etc. |
| `clone` | Clona ou atualiza os repositórios em `$SRC`. Com o Reef, fixa o `cutefish-toolkit` no commit do nightly do Debian. Baixa o Skia e o PDFium nas revisões fixadas. |
| `sync` | Atualiza os repositórios, faz rebase da branch de cada fork sobre o upstream e atualiza o Skia e o PDFium nas revisões fixadas pelo toolkit e pelo framework. Com `PUSH=1`, envia as branches para os forks. |
| `build` | Compila e instala em `/usr` na ordem do `docs/building.md`, mais o clock, o disk-utility e o computer-use. O computer-use é registrado no Claude Code, se ele estiver instalado. Grava o PAM do login e restaura os rótulos do SELinux. |
| `computer-use` | Compila e instala apenas o servidor MCP em C++ com CMake e o registra no Claude Code, se disponível. Requer o Cutefish Toolkit instalado. |
| `check` | Confere o authselect, os quatro arquivos PAM do Cutefish e os executáveis da sessão, sem alterar o sistema. |
| `pam` | Reinstala os modelos locais de login e desbloqueio, sem recompilar nem reiniciar a sessão. Com `WITH_DM=0`, só modifica o desbloqueio. |
| `session` | Ativa os serviços, cria `/Applications` (grupo `wheel`) e o target de sessão dos portais. Configura o login (`cutefish-dm` ou SDDM) e põe o boot em modo gráfico. |
| `reef` | Gera e instala o RPM do Reef (`reef-fedora.sh package` e `install`). |
| `all` | `prep`, `deps`, `clone`, `build`, `session` e `reef`, nessa ordem. |

Variáveis:

| Variável | Padrão | O que faz |
| --- | --- | --- |
| `SRC` | `~/cutefish` | Onde o código é clonado e compilado. |
| `FORKS` | `1` | Com `0`, ignora o `repos.conf` e usa tudo do cutefishos. Um clone que já era de fork passa a seguir o upstream, e a branch do fork fica intacta. |
| `FORK_BASE` | do `repos.conf` | Usuário ou organização dos forks (`https://github.com/USUARIO`). |
| `PUSH` | `0` | Com `1`, o `sync` envia as branches para os forks. |
| `WITH_REEF` | `1` | Fixa o toolkit e instala o Reef. Com `0`, tudo segue o upstream e o Reef fica de fora. |
| `WITH_DM` | `1` | Usa o `cutefish-dm` no login. Com `0`, usa o SDDM. |
| `WITH_QT` | `0` | Com `1`, compila o `qt-plugins` (tema do Cutefish para apps Qt). |
| `WITH_TERMINAL` | `1` | Compila o terminal. A libghostty-vt vem do nightly do Debian como RPM, sem precisar do Zig. |
| `JOBS` | `nproc` | Compilações em paralelo. |
| `HIBERNATE` | `0` | Com `1`, o `prep` ativa a hibernação. |
| `REINSTALL_DIR` | `../fedora-reinstall` | Pasta com o `comum.sh` e as `configs/` que o `prep` usa. |

## Recuperar o login no Fedora

Se a tela de login ficar reiniciando, entre em outro terminal com **Ctrl+Alt+F3** e faça login. Na raiz deste repositório, rode:

```bash
./cutefish-fedora/cutefish-fedora-build.sh pam
./cutefish-fedora/cutefish-fedora-build.sh check
```

Se a verificação passar e não houver sessão gráfica com trabalho aberto, use `sudo systemctl restart cutefish-dm.service`. Isso encerra as sessões do gerenciador. Se o authselect falhar, o reparo para sem trocar a política global.

Use o comando `build` deste projeto para atualizar o compositor e o gerenciador de login. Um `sudo cmake --install` direto pode reinstalar o PAM do Debian. O script instala esses componentes em uma pasta temporária e usa os [modelos do Fedora](cutefish-fedora/pam.d/) para substituir somente os arquivos PAM do Cutefish. Guarde uma cópia de eventuais personalizações antes de rodar `build`, `session` ou `pam`.

A reinstalação de programas no Fedora preserva o bootloader por padrão. A migração opcional está descrita no [guia de reinstalação](fedora-reinstall/README.md).

## `cutefish-fedora/reef-fedora.sh`

O Reef não tem código-fonte publicado. O script baixa os `.deb` oficiais, confere as assinaturas com as chaves em `keys/` e os transforma em RPM. Para isso compila um ICU 76 privado e usa o LLVM 19 do Fedora. Um repositório local chamado `cutefish-reef` faz o Files instalar o Reef sozinho quando você abre um app do Mac. Os detalhes do porte estão em [`reef-fedora-porte.md`](cutefish-fedora/reef-fedora-porte.md).

| Comando | O que faz |
| --- | --- |
| `pin` | Fixa os repositórios de `PIN_REPOS` (padrão: `cutefish-toolkit`; `all` fixa todos) no commit do nightly do Debian, que é o ABI que o Reef espera. |
| `package` | Baixa, verifica e gera os RPMs do Reef e do WebKit. |
| `install` | Cria o repositório local e instala o `cutefish-reef`. Atualiza o Reef quando sai um nightly novo. |
| `check` | Lista as bibliotecas que o Reef pede e o Fedora não tem. |
| `ghostty-vt` | Gera e instala a libghostty-vt do nightly como RPM, para o terminal. |
| `fetch` | Só baixa e verifica os pacotes, sem dnf. Serve para testar fora do Fedora. |

Os arquivos de trabalho ficam em `WORK` (padrão: `$SRC/reef-rpm`).

## Forks e modificações

O [`repos.conf`](cutefish-fedora/repos.conf) lista os repositórios que vêm de um fork meu, cada um com a branch dos patches (`fedora`) e um comentário dizendo o que muda. Os outros vêm de `github.com/cutefishos`, na branch padrão. Num repositório com fork, `origin` é o fork e `upstream` é o cutefishos.

Para mexer no código:

1. Edite em `$SRC/<repo>` e commite na branch `fedora`. Se o repositório ainda não tiver fork, crie o fork no GitHub e acrescente uma linha ao `repos.conf`.
2. Traga o upstream com `./cutefish-fedora-build.sh sync` (ou `PUSH=1 ./cutefish-fedora-build.sh sync` para enviar aos forks). Se o rebase der conflito, nada muda e o script mostra o comando para resolver à mão. Um `sync` sem `PUSH=1` deixa a branch local rebaseada e a do fork para trás. Na próxima atualização o script compara os patches, não os hashes, e fica com o lado que tem todos eles. Só avisa, e não envia, quando cada lado tem um patch que o outro não tem.
3. Recompile com `./cutefish-fedora-build.sh build`.

Edições não commitadas nunca se perdem no `clone`, no `sync` ou no `pin`. Elas ficam no stash durante a troca de commit e depois são reaplicadas. Se conflitarem, continuam no `git stash list`.

## `fedora-reinstall/`

Os meus programas e configurações, para o Fedora (KDE ou Cutefish) e o Arch. Dá para rodar sem o Cutefish (`bash reinstalar-fedora.sh` ou `bash reinstalar-arch.sh`). As opções e o que é instalado estão no [README da pasta](fedora-reinstall/README.md).
