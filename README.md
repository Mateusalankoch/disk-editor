# Disk Editor

Editor de setores para discos físicos, volumes, arquivos-imagem e
arquivos comuns, no estilo dos editores hexadecimais de disco. Mostra o
conteúdo cru em hex, ASCII e Unicode e interpreta as estruturas por cima
dele com templates (MBR, GPT, NTFS, FAT32, exFAT). Em volumes e arquivos,
a coluna da esquerda mostra a posição de cada byte no disco físico.
Também navega pelas partições e sistemas de arquivos, detecta os discos
conectados e grava com backup e conferência.

Feito em **Object Pascal** (modo Delphi), compilado com **Lazarus 4.8 /
Free Pascal 3.2.2** (LCL, Win64). Não usa componentes de terceiros.

## Requisitos

- **Windows 10 ou 11, 64 bits.** O programa usa a API de discos do Windows e não roda em Linux nem macOS.
- **Para só executar:** nada a instalar. Use o `.zip` da [Release](https://github.com/Mateusalankoch/disk-editor/releases/tag/v1.0).
- **Para compilar:** Lazarus 4.8 com Free Pascal 3.2.2 (Win64). Não há pacotes nem componentes extras.
- **Administrador:** só para abrir discos físicos e volumes reais. Discos de demonstração, arquivos-imagem e arquivos comuns abrem como usuário comum.

## Executar sem compilar

1. Baixe o [`DiskEditor-win64.zip`](https://github.com/Mateusalankoch/disk-editor/releases/download/v1.0/DiskEditor-win64.zip) (ou abra a [página da Release v1.0](https://github.com/Mateusalankoch/disk-editor/releases/tag/v1.0)).
2. Extraia o `.zip` numa pasta. Mantenha a pasta `languages` junto do `.exe`.
3. Rode `DiskEditor.exe`. Se o Windows SmartScreen avisar que o programa é desconhecido (ele não é assinado digitalmente), clique em **Mais informações > Executar assim mesmo**.
4. Para testar sem tocar em nenhum disco real, abra `DEMO-MBR`, `DEMO-GPT` ou `DEMO-VOL` na tela inicial. Esses discos existem só na memória.
5. Para abrir um pendrive ou disco real, clique em **Reiniciar como administrador** na tela inicial.

## Como compilar e rodar

Instale o Lazarus (`winget install -e --id Lazarus.Lazarus`, ou o instalador de https://www.lazarus-ide.org) e então:

- **Linha de comando**: `C:\lazarus\lazbuild.exe DiskEditor.lpi`, depois rode `bin\DiskEditor.exe`.
- **IDE**: abra `DiskEditor.lpi` no Lazarus e tecle F9.

A pasta `languages\` traz a tradução pt_BR dos textos padrão do LCL
(Sim/Não, Informação...). Ao distribuir, copie essa pasta para junto do
`.exe`.

### Administrador

O programa abre como usuário comum (manifesto `asInvoker`):

- **Sem administrador**: os discos de demonstração, os arquivos-imagem e os arquivos comuns abrem, e a posição de um arquivo no disco físico também é calculada. A lista mostra os discos e volumes reais, porque as consultas de modelo, tamanho e partições funcionam sem privilégio.
- **Com administrador**: dá para ler `\\.\PhysicalDriveN` e `\\.\C:`. O botão **Reiniciar como administrador** na tela inicial reabre o programa pelo UAC. Ele também é oferecido quando o Windows nega acesso a um disco.

### Linha de comando

```
DiskEditor.exe [origem] [--offset=N] [--template="Nome"]
```

`origem` pode ser:

- um arquivo-imagem: `.img`, `.dd`, `.bin`, `.raw`, `.vhd`, `.ima`, `.iso` ou `.dsk` (também funciona arrastar o arquivo sobre o `.exe`);
- qualquer outro arquivo (foto, documento...): abre mostrando onde ele está no disco físico;
- `\\.\PhysicalDrive0`;
- `\\.\C:`;
- `DEMO-MBR`, `DEMO-GPT` ou `DEMO-VOL`.

Exemplo, abrindo o registro da MFT do arquivo `foto.jpg` no disco de
demonstração:

```
DiskEditor.exe DEMO-MBR --offset=17867776 --template="NTFS MFT File Record"
```

## Funcionalidades

- **Detecção de discos**: a tela inicial varre `PhysicalDrive0` a `31` e os volumes com letra, sem precisar de administrador.
  - Mostra modelo, barramento (NVMe, USB, SD...), tamanho, setor, esquema e partições.
  - Leitor de cartão conectado sem cartão aparece como "sem mídia".
  - **Detectar discos** (F5) varre de novo.
  - Ao conectar ou remover um pendrive, cartão SD ou disco, a lista se atualiza sozinha (`WM_DEVICECHANGE`).
- **Origens**:
  - discos físicos;
  - volumes com letra;
  - arquivos-imagem (`.img`, `.dd`, `.bin`, `.raw`, `.vhd` fixo, `.iso`, `.dsk`; o rodapé do VHD fica fora da área editável);
  - arquivos comuns (**Abrir arquivo do disco**, Ctrl+Shift+O). Uma foto (`.png`, `.jpg`...) escolhida em **Abrir arquivo-imagem** também abre como arquivo comum;
  - 3 discos de demonstração gerados na memória.
- **Posição no disco**:
  - Disco físico: o offset já é a posição no disco.
  - Volume (`\\.\E:`): a coluna começa em 0, a posição dentro do volume. A posição no disco físico (início da partição, tirado de `IOCTL_VOLUME_GET_VOLUME_DISK_EXTENTS`, + offset) aparece na barra de status.
  - Arquivo-imagem: a coluna mostra onde o arquivo `.img` está gravado no disco físico, calculada como no arquivo comum (abaixo). Os templates e a navegação continuam usando a posição dentro da imagem. Com **Offset = posição no disco físico** desmarcado, a coluna volta a mostrar a posição dentro da imagem.
  - Arquivo comum:
    - o sistema de arquivos informa os clusters do arquivo (`FSCTL_GET_RETRIEVAL_POINTERS`);
    - o programa converte cluster → offset no volume → offset no disco físico;
    - um arquivo fragmentado mostra o salto de endereço entre os fragmentos;
    - no FAT32/exFAT, o início da área de dados vem de `FSCTL_GET_RETRIEVAL_POINTER_BASE`.
  - Arquivo muito pequeno no NTFS fica dentro do registro da MFT. O programa avisa o número do registro, que se abre com Ctrl+M no volume.
  - A barra de status mostra o LBA e o offset no disco sob o cursor e em quantos fragmentos o arquivo está.
  - Exibir > **Offset = posição no disco físico** alterna, em arquivos e imagens, para o offset dentro do arquivo.
- **Setor de 4 KB**: o tamanho do setor vem do disco. Numa imagem GPT, é detectado pelo "EFI PART" em 4096.
- **Hex view**:
  - desenha só as linhas visíveis, então funciona com discos de TB;
  - colunas hex, ASCII e Unicode;
  - linha separando os setores;
  - bytes alterados em vermelho;
  - `??` onde o setor é ilegível;
  - copia como hex, texto ou array Pascal/C.
- **Templates**: cada campo da árvore seleciona os bytes no hex view, campos inválidos ficam em vermelho e valores sublinhados são links.
  - **Master Boot Record**: as 4 entradas, tipo, CHS, LBA, tamanho e partição além do fim do disco.
  - **GPT Header**: confere o CRC32 do cabeçalho e o da tabela de entradas, lista as partições usadas e tem link para o cabeçalho de backup.
  - **GPT Partition Entry**: tipo (nome conhecido), GUID, LBAs, atributos e nome.
  - **NTFS Boot Sector**: links para `$MFT`, `$MFTMirr` e a cópia do boot sector.
  - **NTFS MFT File Record**: aplica o fixup (update sequence) e acusa setor gravado pela metade.
    - Mostra `$STANDARD_INFORMATION` (datas), `$FILE_NAME` (nome, pasta pai) e `$DATA`.
    - O `$DATA` pode ser residente (conteúdo) ou não residente, com os **data runs** decodificados (offsets relativos negativos e trechos esparsos).
    - Cada run é um link para o cluster no disco: é assim que se acha **onde o arquivo está gravado**.
  - **FAT32 Boot Sector** e **exFAT Boot Sector**.
  - **FAT Directory Entry**: nome 8.3, nome longo (LFN), entrada apagada (`0xE5`), datas e link para o primeiro cluster.
- **Navegar**: o menu monta a lista a partir do disco aberto.
  - MBR (com partições lógicas na cadeia de EBRs).
  - GPT: cabeçalho, entradas e backup.
  - Por partição:
    - boot sector;
    - entrada na tabela;
    - NTFS: `$MFT`, diretório raiz e `$MFTMirr`;
    - FAT32: FSInfo, FAT 1, FAT 2 e diretório raiz;
    - boot sector de backup.
  - Ao saltar, o template certo já é aplicado.
- **Ir para**:
  - offset, setor (LBA) ou cluster (do volume em que o cursor está);
  - **registro da MFT** por número, seguindo os data runs do próprio `$MFT` (funciona com a MFT fragmentada).
  - Voltar e Avançar guardam o histórico.
- **Barra de status**: setor, cluster e sistema de arquivos sob o cursor, e a posição no disco físico (LBA e offset) em volumes e arquivos.
- **Data Inspector**: o valor sob o cursor como binário, inteiros de 8 a 64 bits, float, double, GUID, data DOS, FILETIME e UNIX, em little ou big-endian.
- **Busca**: hex, ANSI ou UTF-16, para frente ou para trás, num intervalo de setores.
  - Roda numa thread, com Cancelar.
  - Acha o padrão que atravessa a fronteira entre blocos.
  - Setor ilegível nunca casa.

## Gravação segura

A edição já vem ativada ao abrir; no disco do Windows ela só é ligada com F2,
depois do aviso. As alterações ficam na memória até Salvar. Ao gravar, a ordem é:

1. **Revisão**: os setores alterados aparecem com antes e depois. No disco do Windows é preciso marcar "Entendo o risco".
2. **Backup** dos setores originais num arquivo `.dbk`. Se o backup falhar, nada é gravado.
3. **Trava**: os volumes que contêm os setores alterados são travados (`FSCTL_LOCK_VOLUME`).
   - Se houver arquivos abertos, o programa pergunta antes de desmontar.
   - O volume do Windows não pode ser travado, então a gravação é recusada com explicação.
4. **Gravação** de setores inteiros, num handle sem cache (`FILE_FLAG_NO_BUFFERING | WRITE_THROUGH`), seguida de flush.
5. **Conferência**: cada setor é relido do disco e comparado byte a byte.
6. **Destrava**: os volumes são destravados sempre, mesmo com erro. Se a tabela de partições mudou, o Windows é avisado (`IOCTL_DISK_UPDATE_PROPERTIES`).
7. **Registro** em `%APPDATA%\DiskEditor\gravacoes.log`.

"Restaurar backup" carrega um `.dbk` como alterações pendentes, que passam
pela mesma revisão. Desfazer e Refazer tratam preencher, colar e restaurar
como um passo só.

Em arquivo-imagem e arquivo comum, Salvar grava direto no arquivo, sem
precisar de administrador e sem travar volume. O arquivo nunca muda de
tamanho: no último setor de um arquivo que não termina em múltiplo de 512,
só os bytes que existem são gravados.

### Somente visualização

A constante `SOMENTE_VISUALIZACAO`, no topo de `src/MainForm.pas`,
controla a edição. Hoje ela está em `False`:

- `False`: a edição e a gravação segura ficam disponíveis.
- `True`: o programa só visualiza. Somem Editar (F2), Salvar, Desfazer/Refazer, Colar hex, Preencher seleção e Restaurar backup, e o modo Edição não pode ser ligado.

Depois de trocar, recompile.

## Discos de demonstração

São gerados na memória. Gravar neles altera só a memória do programa.

| Disco | Conteúdo |
|---|---|
| `DEMO-MBR` (2 TB) | MBR com NTFS de 100 MB (LBA 2048), FAT32 de 512 MB e uma estendida com NTFS lógica (EBR). Setores aleatórios nos LBAs 100 a 199 e um setor ilegível no LBA 1000 |
| `DEMO-GPT` (64 GB) | MBR protetora e GPT com cabeçalho, entradas e cópias de backup com CRC corretos. Partições: EFI (FAT32), MSR, dados (NTFS) e Recovery |
| `DEMO-VOL` (100 MB) | A partição NTFS do `DEMO-MBR` aberta como volume (o offset 0 é o boot sector) |

Os volumes NTFS de demonstração têm `$MFT`, `$MFTMirr`, os registros de
sistema e quatro arquivos:

| Registro | Arquivo | Conteúdo |
|---|---|---|
| 40 | `Leia-me.txt` | dados residentes |
| 41 | `foto.jpg` | 2 runs, o segundo com offset negativo |
| 42 | `Relatório Disk Editor.dat` | esparso |
| 43 | `apagado.txt` | registro livre, dados ainda lá |

O FAT32 tem rótulo, nome longo (LFN), `FOTO.JPG`, `SUBPASTA\NOTAS.TXT` e
uma entrada apagada.

## Testes

```
C:\lazarus\lazbuild.exe tests\DiskEditorTests.lpi
tests\DiskEditorTests.exe --all --format=plain
```

O projeto também abre no Lazarus (`tests\DiskEditorTests.lpi`, F9). São 83
testes FPCUnit e nenhum precisa de administrador:

| Grupo | O que cobre |
|---|---|
| Núcleo | EditBuffer (desfazer em grupo), Navigation, backup `.dbk` (ida e volta, arquivo corrompido), SectorCache (acerto, blocos, setor ruim isolado, invalidação, descarte LRU) e busca (fronteira de bloco, para trás, maiúsculas, intervalo, setor ruim, cancelar) |
| Estruturas | MBR, GPT (CRC do cabeçalho e das entradas, volta para o cabeçalho de backup), NTFS (boot sector, MFT fragmentada, esparsa, apagada, residente, fixup quebrado, data runs, registro por número), FAT32 (LFN, apagado, cluster), exFAT. Mais milhares de entradas aleatórias: nenhum parser pode lançar exceção |
| Dispositivos | Arquivo-imagem (leitura, gravação e conferência, último setor incompleto, somente leitura, VHD fixo, setor de 4 KB), validação e falhas do Commit (gravação, releitura), discos de demonstração e enumeração (inclusive leitor sem mídia) |
| Ajustes | Posição no disco: conta cluster → volume → disco (NTFS e FAT), fragmentos e trechos esparsos, um arquivo real no disco do Windows (trechos dentro da partição), arquivo residente na MFT, arquivo vazio, volume do sistema. Salvar no arquivo: edições gravadas, último setor parcial (o arquivo não cresce), setor ilegível bloqueia. Detecção: resumo da lista e volume do Windows encontrado sem administrador |

## Arquitetura

A interface só conhece os contratos de `UI.Contracts`. O núcleo os
implementa.

| Unit | Conteúdo |
|---|---|
| **Interface** | |
| `MainForm.pas` | Menus, barra de ferramentas, painéis (layout salvo em `%APPDATA%\DiskEditor`), abas, barra de status, menu Navegar e o fluxo de gravação |
| `HexView.pas` | Controle próprio (`TCustomControl`) do hex view. A coluna de offset aceita uma função de conversão (posição no disco) |
| `TemplatePanel.pas` | Combo de template, setas anterior/próximo, campo setor:offset e árvore Nome/Offset/Valor |
| `DataInspector.pas` | Valor sob o cursor |
| `WelcomePage.pas` | Tela inicial com os discos detectados, o resumo da última detecção e os botões de abrir |
| `DeviceWatch.pas` | Recebe `WM_DEVICECHANGE` (o LCL não repassa essa mensagem) para atualizar a lista quando um dispositivo é conectado ou removido |
| `UI.Dialogs.pas` | Ir para, confirmação com aviso vermelho, busca com progresso e revisão antes/depois |
| **Contratos** | |
| `UI.Contracts.pas` | `IDiskSource`, `IWritableSource`, `IEditBuffer`, `INavigation`, `ITemplate`, `TTemplateNode`, `TTemplateContext`, `TVolumeInfo`, `TPartitionInfo`, `TDiskInfo` |
| **Núcleo** | |
| `DiskApi.pas` | Win32: `CreateFile`, IOCTLs (geometria, tamanho, alinhamento, descritor, estilo de partição, extents), FSCTLs (lock, unlock, dismount), volumes e elevação |
| `SectorDevice.pas` | Classe base: leitura e gravação por setor, travar e destravar |
| `DiskSource.pas` | `TWinDevice` (disco físico ou volume), `TImageFileDevice` (imagem, VHD, 4 KB, ou arquivo comum) e `TDiskSource` (`IDiskSource` + `IWritableSource` com o Commit) |
| `PhysMap.pas` | Posição no disco físico: trechos do arquivo (VCN → LCN), início da área de clusters (NTFS/FAT/exFAT) e início da partição |
| `SectorCache.pas` | Cache LRU em blocos de 64 KB, seguro entre threads. Num bloco com erro relê setor a setor e marca só o ruim |
| `DiskEnum.pas` | Detecção: PhysicalDrive0 a 31 (modelo, barramento, setor físico, esquema, volumes, leitor sem mídia), volumes com letra, discos de demonstração e o resumo da lista |
| `DemoDisk.pas` | Discos de demonstração gerados na memória |
| `EditBuffer.pas` | Alterações pendentes (sobrescrita), desfazer e refazer em grupo, e `CollectChanges` (setores inteiros com antes/depois para o Salvar) |
| `Navigation.pas` | Histórico Voltar/Avançar |
| `SearchEngine.pas` | Busca em blocos de 1 MB com sobreposição |
| `SectorBackup.pas` | Formato `.dbk` |
| `Volumes.pas` | Reconhece NTFS, FAT32 e exFAT pelo boot sector. Lê a tabela de partições (MBR, EBRs e GPT com fallback para o backup) |
| `Templates.Core.pas` | Base dos templates: leitura segura (nunca fora do buffer), formatação, CRC32 e nomes de tipos de partição |
| `Templates.MBR.pas`, `Templates.GPT.pas`, `Templates.NTFS.pas`, `Templates.FAT.pas` | Os templates. `Templates.NTFS` também tem fixup, data runs e `MftRecordOffset` |
| `Templates.Registry.pas` | Lista dos templates do combo |

A pasta [`delphi-vcl/`](delphi-vcl/) guarda a primeira versão da
interface, escrita para Delphi (VCL) com dados de demonstração. Ela nunca
foi compilada porque esta máquina não tem Delphi, e não recebeu o núcleo.
A versão completa é a desta pasta.

## Diferenças do Free Pascal que pegam quem vem do Delphi

- A constante `1.0` é `Single` no FPC. Para formatar inteiros grandes use `FmtNum` (`UI.Contracts`), nunca `X * 1.0`.
- Não há métodos anônimos no FPC 3.2: callbacks são métodos (`of object`) e a busca usa uma `TThread` própria.
- `Result` de tipo gerenciado (array dinâmico, string) não começa vazio garantidamente: inicialize com `Result := nil` antes de `SetLength`.
- Com `Align` igual (alTop/alRight), a ordem dos controles vem de `Top`/`Left`. Dê valores crescentes ao criar em código.
