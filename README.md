# Void Agent Workplace (VAW)

**Configure como o Codex e o Claude trabalham nos seus projetos Git no Windows.** O VAW reúne, em um painel local, as instruções que cada agente recebe, as regras de cada repositório e o estado das instalações. Você pode usar um agente sozinho ou conectar duas conversas para que os agentes troquem perguntas e respostas.

**[Baixar a versão 1.0.0 para Windows x64](https://github.com/Sakamoto0110/void-agent-workplace/releases/download/v1.0.0/VAW-Setup-v1.0.0-win-x64.zip)** · [SHA-256](https://github.com/Sakamoto0110/void-agent-workplace/releases/download/v1.0.0/VAW-Setup-v1.0.0-win-x64.zip.sha256) · [Notas da versão](https://github.com/Sakamoto0110/void-agent-workplace/releases/tag/v1.0.0) · [English](README.en.md)

| Quero… | Por onde começar |
| --- | --- |
| Usar o VAW em um projeto que já existe | [Instalar e configurar pelo painel](#primeiro-projeto) |
| Entender o que os agentes recebem | [Perfis, capacidades e skills](#como-funciona) |
| Trabalhar com vários repositórios | [Criar um workspace](#varios-repositorios) |
| Fazer o Codex e o Claude conversarem | [Configurar e testar o Bridge](#conectar-agentes) |
| Automatizar a configuração | [Usar o PowerShell](#terminal) |
| Conhecer tudo que posso habilitar | [Catálogo de recursos](#recursos) |
| Atualizar, pausar ou remover uma instalação | [Administrar o VAW](#administrar) |
| Entender um erro ou uma restrição | [Diagnóstico e limites da versão](#diagnostico) |
| Compilar ou estudar o código | [Guia para desenvolvimento](#desenvolvimento) |

## Exemplo com dois agentes e dois repositórios

Imagine uma loja com dois repositórios, `api` e `painel`. Você quer que o Codex implemente uma mudança na API e que o Claude confira se o painel continua funcionando.

1. No VAW, agrupe os dois repositórios em um **workspace**. Escolha quais ferramentas e instruções cada projeto oferece aos agentes.
2. Abra uma conversa no diretório da API e outra no diretório do painel. Se quiser comunicação direta, autorize os dois repositórios no **Bridge**.
3. Peça ao Codex que envie o novo formato da resposta ao Claude. Peça ao Claude que confira o código do painel e responda com os campos que precisam mudar.
4. Acompanhe a troca em **Diagnostics**. Confira o resultado nos testes e no `git diff` de cada repositório.

Os repositórios continuam com históricos, branches e permissões próprios. A troca de mensagens não sincroniza arquivos, commits nem o contexto inteiro dos chats.

<a id="primeiro-projeto"></a>
<a id="desktop-setup"></a>

## Primeiro projeto pelo painel

### 1. Baixe e confira o pacote

Você precisa de **Windows x64** e do **Git for Windows** disponível no `PATH`. Abra o PowerShell e execute `git --version` para conferir. O ZIP traz o painel, o Bridge, o runtime do VAW e o PowerShell 7.6.9. Para usar o pacote pronto, você pode pular a compilação e a instalação do SDK do .NET.

Baixe o arquivo **VAW-Setup-v1.0.0-win-x64.zip** e o arquivo **.zip.sha256** da [mesma release](https://github.com/Sakamoto0110/void-agent-workplace/releases/tag/v1.0.0). Os arquivos chamados *Source code* contêm o código-fonte. Para abrir o painel sem compilar, use o ZIP que começa com `VAW-Setup`.

Na pasta onde salvou os dois arquivos, compare o SHA-256 no PowerShell.

```powershell
$archive = 'VAW-Setup-v1.0.0-win-x64.zip'
$expected = ((Get-Content -LiteralPath "$archive.sha256" -Raw).Trim() -split '\s+')[0]
$actual = (Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash
if ($expected -notmatch '^[a-f0-9]{64}$' -or $actual -ine $expected) {
    throw 'Checksum mismatch. Do not extract the archive.'
}
$actual
```

Para a versão 1.0.0, o valor publicado é `832ba9610a096e9011cd1fbf2a93c3641e14aade383f91acb986bdf5bcd05f2b`. Se houver divergência, interrompa a instalação.

### 2. Abra o Control Center

Extraia o ZIP em uma pasta nova onde você possa escrever e que pretenda manter. Abra **Vaw.Setup.exe**. Deixe as pastas `runtime`, `Support`, `bridge` e `powershell` junto ao executável. Os registros de instalação usam caminhos locais.

Se quiser testar a extração antes de abrir a janela, execute `.\Vaw.Setup.exe --verify-package` na pasta do executável. O teste confere o WPF, o SQLite e os arquivos auxiliares sem abrir os seus projetos.

O painel abre em **Installations**. Em uma janela estreita, use **Directory** para escolher a instalação e **Details** para ver os detalhes. As instruções abaixo mantêm os nomes em inglês que aparecem na tela.

> **Já usa a versão 0.17?** Preserve a pasta original. A 1.0 consegue inspecionar um workspace selecionado na 0.17, mas bloqueia alterações nessa combinação. Leia o [guia de transição](docs/release-1.0.md) antes de trocar o runtime ou atualizar o checkout que atende ao workspace.

<a id="binding-and-installation"></a>

### 3. Configure um repositório

Para experimentar, escolha uma pasta nova. Também funciona com um repositório local sem remoto e sem o primeiro commit.

1. Abra **Setup**, marque **Project** e use **Browse…** para selecionar a raiz do repositório.
2. Clique em **Discover**. Se a pasta ainda não tiver Git, use **Initialize Git here** somente se quiser iniciá-lo ali. Se escolheu uma subpasta, confira **Use Git root**.
3. Confira o perfil e os adaptadores. Em **View details**, revise o ID e os destinos em **Paths and binding**. Se um remoto exigir um perfil, escolha o perfil aprovado ou **Use local profile**, quando aplicável.
4. Em **Choose capabilities** e **Choose skills**, ajuste o que cada agente vai receber. Você pode começar só com Codex ou só com Claude.
5. Clique em **Review installation**. Confira pastas, skills, dependências e qualquer substituição proposta. Para gravar o plano revisado, clique em **Apply installation**.
6. Volte a **Installations**, selecione o projeto e execute **Check**. O campo `status` com o valor `working` no relatório indica que as verificações executadas passaram.

### 4. Use o agente no projeto

Abra o repositório no cliente escolhido. Se a sessão já estava aberta, recarregue-a. Confira se o agente encontra o catálogo do projeto. Você pode começar com este pedido.

> Identifique o projeto vinculado ao VAW, mostre o perfil e liste as skills disponíveis. Explique qual delas você usaria para validar uma mudança de versão. Por enquanto, só faça a leitura.

Se a skill esperada não aparecer, confira **Review configuration** e o [catálogo pelo terminal](#terminal). A instalação padrão guarda os pacotes no projeto. Para a descoberta automática pelo cliente, confira se ele lê o diretório selecionado. O comando `skills show` permite ler as instruções de uma skill antes de pedir ao agente que as siga.

<a id="como-funciona"></a>
<a id="ownership-model"></a>

## Como o VAW funciona

O **Control Center** é a interface. O **runtime** é a pasta com os comandos, regras e modelos que executam as operações. Tanto o painel quanto o terminal precisam apontar para o runtime que conhece a instalação.

| Conceito | O que faz | Exemplo |
| --- | --- | --- |
| **Projeto** | Identifica um repositório Git pela sua raiz e pelo vínculo local. | A API da loja. |
| **Workspace** | Agrupa repositórios e pode definir restrições que valem para seus membros. | A API e o painel da mesma loja. |
| **Perfil** | Define uma combinação de recursos, versões e instruções para um projeto. | Um perfil com versionamento e validação de pacotes. |
| **Capacidade** | Descreve uma operação e as regras que ela deve cumprir. | `versioning` define como interpretar e incrementar uma versão. |
| **Skill** | Ensina um agente a usar uma ou mais capacidades. | `void-versioning` orienta a escolha da próxima versão. |
| **Adaptador** | Prepara o pacote de instruções e comandos para um cliente específico. | Codex e Claude podem receber seleções diferentes. |
| **Contrato** | Define entradas, resultados e limites que os agentes precisam respeitar. | Um registro de validação mantém o mesmo significado nos dois clientes. |

Na descoberta, o VAW identifica a raiz Git, procura um vínculo compatível e calcula as opções do perfil. Ao aplicar, registra a instalação e prepara os pacotes dos adaptadores. Cada pacote tem sua própria cópia das instruções, dos contratos e dos comandos necessários. Alterar o código do VAW em outro diretório não atualiza automaticamente esses pacotes.

**Por que a lista de skills pode variar?** Para um projeto local novo sem vínculo, o painel oferece `managed-project`. Na 1.0, esse perfil oferece 23 capacidades e 12 skills por adaptador antes de restrições e exclusões. O terminal começa com `local-project`, que tem quatro capacidades e três skills. O VAW respeita perfis já vinculados e regras herdadas. Uma capacidade disponível ainda pode exigir aprovação para executar uma operação.

<a id="varios-repositorios"></a>
<a id="workplace-binding"></a>

## Vários repositórios no mesmo workspace

```text
loja/
├── api/       ← repositório Git da API
└── painel/    ← repositório Git da interface
```

A pasta `loja` pode ficar fora do Git. Em **Setup → Workspace**, selecione essa pasta e clique em **Discover**.

1. Confira **Workspace members**. Use **Register workspace** para registrar a pasta que reúne os projetos.
2. Para configurar um único repositório, escolha **Configure selected member**. Para vários, selecione os membros, marque os adaptadores e escolha **Review selected member installs**. Confira os destinos antes de aplicar.
3. Em **Installations**, expanda o workspace. Abra **Project policies & skills** em um membro para restringir recursos ou ocultar skills de um adaptador.
4. Se o workspace já tiver uma definição compartilhada, use **View governed profiles** para conferir quem controla os perfis e quais revisões estão selecionadas.

Em um workspace com definição compartilhada, o VAW confere os membros, perfis e versões exigidos pela configuração. Para reconstruir uma combinação de commits e dependências, use a [composição do workspace](contracts/binding/workspace-composition.md). Para verificar qual pacote de uma biblioteca um projeto pode consumir, consulte [baselines](docs/baseline.md).

<a id="conectar-agentes"></a>

## Como conectar Codex e Claude

O **Bridge 1.3.0** é um servidor local que oferece ferramentas aos clientes pelo protocolo MCP (*Model Context Protocol*). Ele encaminha uma pergunta de um chat para o outro e permite consultar a resposta. Você escolhe quais repositórios participam de cada conversa. As contas e os modelos de IA ficam a cargo dos respectivos clientes. As mensagens que você compartilhar com eles seguem as configurações de cada cliente.

### Preparar os clientes

1. Em **MCP**, marque **Allow bridge** na instalação certa.
2. Em **MCP clients**, use **Register with Codex** e **Register with Claude Code** para os clientes que vai usar. Para a extensão do Claude Desktop, exporte o arquivo `.mcpb` em **Save Claude Desktop extension…** e instale-o no aplicativo.
3. Recarregue a integração MCP ou reinicie os clientes. Selecione **Verify MCP tools** para conferir se o servidor oferece as cinco ferramentas esperadas.

### Escolher as conversas

**Para aproveitar dois chats abertos**, entre em **Pairings and traffic**, selecione os repositórios e use **Manual pairing → Create invitation → Copy chat invitation**. Cole o mesmo convite nos dois chats autorizados. Cada lado precisa usar o identificador da própria conversa e a pasta Git em que está trabalhando. O convite manual vale por 15 minutos. Mantenha o código privado.

**Para abrir dois chats novos**, use **New paired chats…**. Escolha a pasta inicial de cada lado, confira **Folders for both chats** e clique em **Create and open both chats**. Esse fluxo requer os aplicativos de desktop do Codex e do Claude, as ferramentas de linha de comando autenticadas e os registros MCP. Para abrir na raiz de um workspace, deixe uma sessão **Code** vazia em modo **Local** no Claude Desktop e confira a lista de pastas. A abertura usa um turno de cada cliente. Só escolha pastas confiáveis, pois os clientes podem carregar instruções e hooks locais.

### Testar o envio e a resposta

Peça ao Claude que aguarde uma mensagem. Quando ele estiver em **Listening**, peça ao Codex que envie a pergunta.

**No Claude**

> Escute o Bridge desta conversa. Quando chegar uma pergunta, responda pelo Bridge com o nome do repositório que você abriu. Não altere arquivos.

**No Codex**

> Pergunte ao Claude pelo Bridge qual repositório ele abriu e me mostre a resposta.

Em **Diagnostics**, acompanhe a pergunta na fila, a leitura pelo destinatário, a resposta na fila e a coleta pelo remetente. É assim que você diferencia uma mensagem entregue de uma conexão apenas cadastrada.

| Estado em **Pairings** | O que verificar |
| --- | --- |
| **Not joined** | Falta conectar esse chat com um convite válido. |
| **Paired only** | O vínculo está salvo. Peça ao chat que aguarde uma mensagem. |
| **Listening** | O chat estava aguardando na última atualização. Confira o horário e o tráfego. |
| **Access blocked** | Verifique a instalação, as permissões dos membros e as políticas herdadas. |
| **Closed** | A conexão terminou para ambos. Crie outro convite para reconectar. |

As ferramentas são `bridge_connect`, `bridge_ask`, `bridge_wait`, `bridge_reply` e `bridge_leave`. Para dar uma pausa, encerre apenas a espera. **End pairing** e `bridge_leave` encerram o vínculo dos dois lados. O conjunto de repositórios fica fixo por convite.

Consulte o [guia de pareamento](apps/Vaw.Setup/README.md#pair-codex-and-claude) e a [explicação dos indicadores de escuta](docs/bridge-listening.md) para retomar uma conversa ou investigar atrasos.

<a id="terminal"></a>
<a id="skill-catalog-and-on-demand-instructions"></a>

## Usar o PowerShell

Este roteiro cria um **projeto de teste novo** chamado `ola-vaw`, sem remoto. Se já configurou o seu projeto pelo painel, pule a criação e a ativação. Para consultar esse projeto, ajuste `$project` e use o ID mostrado em **Installations**.

### Preparar um exemplo

Abra o PowerShell na pasta que contém `Vaw.Setup.exe`. Inicie o PowerShell 7 incluído no ZIP.

```powershell
.\powershell\pwsh.exe -NoProfile
```

Nos próximos blocos, continue nessa sessão. Se estiver usando um clone do código em vez do ZIP, abra o PowerShell 7 na raiz do clone e use `$runtime = $PWD.Path` no lugar da primeira linha.

```powershell
$runtime = (Resolve-Path -LiteralPath .\runtime).Path
$project = Join-Path $HOME 'Projetos\ola-vaw'
if (Test-Path -LiteralPath $project) {
    throw 'Choose a new directory for this example.'
}
git init -b main "$project"
if ($LASTEXITCODE -ne 0) { throw 'Git initialization failed.' }
```

### Conferir, aplicar e verificar

Os dois primeiros comandos mostram os caminhos e as opções do perfil. O resultado da prévia deve trazer `planned`. Confira o caminho e os adaptadores antes de prosseguir.

```powershell
& "$runtime\Activate.ps1" -Type Project -Root $project -ResolveOnly
& "$runtime\vaw.ps1" activation plan -RepositoryPath $project
```

O comando seguinte grava o registro e instala o adaptador do Codex. Troque `codex` por `claude` para usar só o Claude. Omita `-Adapter codex` para instalar os adaptadores disponíveis.

```powershell
& "$runtime\Activate.ps1" -Type Project -Root $project -ActivationId ola-vaw -Adapter codex
```

Procure `completed` na resposta. Agora consulte o registro, verifique a instalação e abra as instruções de uma skill.

```powershell
& "$runtime\vaw.ps1" activation list
& "$runtime\vaw.ps1" activation resolve ola-vaw
& "$runtime\vaw.ps1" check -Id ola-vaw
& "$runtime\vaw.ps1" skills list -Agent codex -RepositoryPath $project -Json
& "$runtime\vaw.ps1" skills show project-binding -Agent codex -RepositoryPath $project
```

No exemplo com Codex, espere `working` no diagnóstico e as skills `project-binding`, `void-validation-workspace` e `void-versioning` no catálogo. Se você instalou o adaptador do Claude, use `-Agent claude` nos dois comandos de skills. O comando `skills list` mostra o catálogo e `skills show` exibe as instruções sem executar a tarefa.

Os pacotes ficam por padrão em `.governance/state/packages/` dentro do projeto. Para consultar **o pacote instalado**, leia o caminho do comando no recibo de um projeto confiável. No exemplo com o Claude, troque `.codex.` por `.claude.`.

```powershell
$receipt = Join-Path $project '.governance\state\project-setup.json'
$setup = Get-Content -LiteralPath $receipt -Raw | ConvertFrom-Json
$entry = $setup.adapters.codex.commandPath
$entry
```

Confira se o caminho aponta para o pacote escolhido. Então consulte o catálogo desse pacote.

```powershell
& $entry skills list -RepositoryPath $project -Json
```

Se o cliente procura skills em uma pasta nativa específica, escolha um destino já ignorado pelo Git dentro do repositório. Veja os [destinos dos adaptadores](docs/agent-transition.md#activate-project-adapters).

<a id="recursos"></a>
<a id="current-platform-capabilities"></a>

## O que o VAW oferece

O [catálogo da plataforma](capabilities/registry.json) reúne 25 capacidades na versão 1.0. A seleção efetiva depende do perfil, das dependências, das políticas e do adaptador. O painel também reúne o Bridge, os diagnósticos e o histórico de atividades.

| Área | O que você pode fazer |
| --- | --- |
| [Instalações](contracts/binding/installation-lifecycle.md) | Registrar, conferir, pausar e retomar projetos. Revisar atualizações, mudanças de pasta e remoções dentro dos limites da versão. |
| [Perfis](contracts/binding/project-binding-contract.md) e [skills](contracts/skills/discovery-contract.md) | Identificar o repositório, fixar uma revisão do perfil e carregar instruções sob demanda. |
| [Continuidade](contracts/continuity/pause-resumption-contract.md) e [estado do repositório](contracts/filesystem/repository-state-contract.md) | Registrar a etapa atual, o que mudou no Git e o que outro agente precisa conferir antes de retomar. |
| [Premissas](contracts/premises/premise-contract.md) e [fluxos](contracts/state/state-machine-contract.md) | Marcar informações que precisam ser revistas e validar a ordem das transições de uma tarefa. |
| [Documentação](contracts/documentation/tracking-records.md) | Relacionar tarefas, decisões, problemas, requisitos, evidências de testes e mudanças publicadas por identificadores. |
| [Versões](docs/versioning.md) e [changelogs](contracts/changelog/changelog-contract.md) | Classificar mudanças, calcular a próxima versão e preparar notas de entrega a partir do Git. A geração do texto não publica uma release. |
| [Pacotes](contracts/packaging/package-validation-contract.md) e [validação](contracts/validation-workspace/shared-input-contract.md) | Conferir os arquivos de uma entrega e reutilizar entradas de teste imutáveis entre tentativas. |
| [Baselines](docs/baseline.md) | Registrar a versão e a identidade de um artefato aprovado. Acompanhar quais projetos adotaram a mudança e quais ainda precisam de validação. |
| [Artefatos de build](docs/workspace-cleanup.md) | Medir o espaço ocupado, identificar dependentes e liberar um intermediário registrado somente após validação e autorização. O relatório não apaga arquivos. |
| [Worktrees](contracts/worktrees/worktree-links.md) | Localizar checkouts de trabalho e acompanhar a [entrega de um checkout](contracts/worktrees/worktree-release.md) sem apagar a branch correspondente. |
| [Deployments](contracts/deployment/deployment.md) | Em instalações preparadas, revisar versões, commits, verificações de CI e aprovações de uma entrega. O host é separado do ZIP portátil e cada operação precisa de autorização própria. |

<a id="start-or-adopt-the-eight-documents"></a>
<a id="documentation-planning-and-verification"></a>

### Organizar a documentação de um projeto

O VAW pode criar os arquivos que faltam ou adotar documentos já existentes. O pacote organiza oito perguntas.

| Documento | Pergunta que ele responde |
| --- | --- |
| `README.md` | O que é o projeto e como começo a usá-lo? |
| `ROADMAP.md` | Quais são os objetivos e os critérios de conclusão? |
| `TODO.md` | Quais tarefas ainda precisam ser executadas? |
| `FINDINGS.md` | O que foi observado e precisa de investigação? |
| `ISSUES.md` | Que problema foi confirmado e como reproduzi-lo? |
| `VALIDATION_REQUIREMENTS.md` | O que precisa ser demonstrado para aceitar uma mudança? |
| `VALIDATIONS.md` | Qual teste foi feito, em qual versão e com qual resultado? |
| `CHANGELOG.md` | O que mudou para quem usa o projeto? |

Com um **clone do VAW**, abra o PowerShell 7 na raiz do clone e defina `$project` com o caminho absoluto de um projeto existente. Revise a prévia dos arquivos que seriam criados ou adotados.

```powershell
$options = @{
    RepositoryPath = $project
    Scope = 'project'
    ConfigPath = 'docs/tracking.json'
}
.\scripts\documentation-pack.ps1 @options
```

Se o plano estiver correto, aplique a mesma seleção e confira as relações entre os registros.

```powershell
.\scripts\documentation-pack.ps1 @options -Apply
.\scripts\checkdocs.ps1 -RepositoryPath $project -ConfigPath (Join-Path $project $options.ConfigPath) -TrackingOnly
```

Para um workspace, use `Scope = 'workspace'`. O verificador confere a estrutura e os vínculos. A aceitação do trabalho continua dependendo das evidências. Veja o [exemplo completo](examples/documentation/tracking/README.md) e o [contrato de documentação](contracts/documentation/documentation-foundation.md).

<a id="administrar"></a>
<a id="local-installation-transitions"></a>

## Administrar instalações e dados

### O que muda no disco

| Local | O que fica ali |
| --- | --- |
| Pasta do VAW | Executáveis, scripts, modelos de perfil, registro local das instalações e informações de roteamento. Cada runtime tem seu próprio índice. |
| `.governance/profile.json` | Identificação do projeto, do perfil e do runtime associado. |
| `.governance/state/` | Registros da ativação, recibos e pacotes dos agentes na configuração padrão. |
| `.governance/databases/main.sqlite` | Banco gerenciado do projeto independente ou do workspace. Os membros do mesmo workspace compartilham esse banco. |
| `.governance/mcp/exports/` | Exportações de histórico geradas quando você as solicita. Podem incluir mensagens retidas. |

O VAW pode acrescentar regras locais de exclusão do Git para proteger arquivos gerados. Revise o `git status` ao configurar um projeto. Mantenha cadastros, caminhos pessoais, bancos, convites, backups, logs e exportações fora dos commits. Documentos de trabalho destinados à equipe podem ser versionados de acordo com as regras do projeto.

O Bridge tem opções de retenção. Mesmo com o histórico de texto desligado, a fila precisa manter as mensagens em trânsito. **Save SQLite snapshot** gera uma exportação filtrada. Para recuperação, preserve uma cópia consistente de todos os dados e do runtime correspondente. Consulte [armazenamento local](tools/databases/README.md) e [retenção de mensagens](apps/Vaw.Setup/README.md#diagnostics-and-retention).

### Controles do dia a dia

| Em **Installations** | Efeito |
| --- | --- |
| **Policies** | Restringe operações do VAW. As regras herdadas do workspace continuam valendo. Essas regras não alteram as permissões de arquivos do Windows. |
| **Pause** | Suspende o trabalho gerenciado e mantém as skills visíveis. |
| **Hide skills** | Oculta as skills sem pausar a instalação. |
| **Disable** | Combina pausa e ocultação. |
| **Resume** | Retoma o acesso permitido pelas políticas atuais. |
| **Review update** | Compara versões e capacidades de um projeto independente. Confira a seleção antes de **Apply update**. Uma mudança nos arquivos revisados exige uma nova revisão. |
| **Check adapters** | Compara os pacotes do workspace com a origem. A atualização conjunta exige a mesma versão de plataforma e um [plano revisado](docs/agent-transition.md#refresh-all-workspace-adapters). |
| **Uninstall** | Remove os registros e pacotes gerenciados e preserva a pasta `.governance`. |

> **Atenção a Permanent uninstall.** A remoção permanente pode excluir toda a pasta `.governance`, inclusive arquivos versionados ou acrescentados depois da instalação. Ela é irreversível. Em um workspace, confira os [efeitos por membro](apps/Vaw.Setup/README.md#uninstall-a-workspace) antes de confirmar. Se deseja manter os dados, use **Uninstall**.

Em **Activity**, você pode acompanhar operações recentes no runtime selecionado. Para investigar uma falha, confira o alvo e o horário. O painel exibe metadados locais das operações que o VAW registra.

<a id="diagnostico"></a>

## Diagnóstico e limites da versão

| Sintoma | Próximo passo |
| --- | --- |
| O projeto não aparece | Confira **Runtime settings** e `activation list`. Uma instalação registrada em outro runtime pode ter um índice diferente. |
| Duas pastas têm o mesmo nome | Use um `-ActivationId` exclusivo ao registrar cada novo projeto. Consulte o [vínculo por ID](docs/agent-transition.md#find-a-local-project-or-workplace-by-id). |
| O painel mostra **Broken** | Abra **View error log**, identifique o componente com falha e use **Check again** após corrigir a causa. A verificação é de leitura. |
| Uma skill sumiu | Confira o perfil, a seleção por agente, o destino do pacote e as restrições herdadas. No JSON do catálogo, veja `complete` e `diagnostics`. |
| Os chats estão pareados, mas a pergunta ficou na fila | Confira **Listening** no destinatário, o conjunto de repositórios autorizado e o último evento em **Diagnostics**. |
| A instalação está em modo de inspeção | Confira a versão, o runtime e a seleção ativa. Preserve os recibos e siga o [guia de recuperação](docs/stabilization-017.md). |
| A busca não encontrou uma regra | Use o identificador exato ou os [links diretos da falha conhecida](docs/ISSUES.md#four-paraphrases-miss-their-expected-section). Em 4 das 40 perguntas testadas, a seção esperada ficou fora dos cinco primeiros resultados. |

O [diagnóstico por projeto](contracts/binding/installation-check.md) retorna `working` (0), `inactive` (4), `attention` (10), `broken` (11), `paused` (13) ou `tool_error` (1). Confira também cada componente do relatório. Um resultado positivo não garante que os testes do seu produto estejam passando.

**Escopo da 1.0.** A [garantia de compatibilidade da série 1.x](docs/versioning.md#the-1x-compatibility-promise) cobre contratos, APIs públicas, comandos e formatos persistentes documentados como estáveis. A versão interna é `1.0.0.0`. O [laboratório de dados](docs/data-lab.md) e o [controlador de execução](docs/execution-controller.md) continuam experimentais. As [campanhas](contracts/campaigns/campaign-contract.md) existentes podem ser consultadas. O planejamento, a execução e a criação de registros de campanha estão suspensos. A troca geral de geração, a reversão geral e a mudança automática de pasta permanecem suspensas.

<a id="desenvolvimento"></a>
<a id="build-the-windows-tools"></a>

## Compilar e explorar o código

Para compilar, use um clone Git limpo em uma pasta permanente do Windows x64, fora de `.local` e sem links ou junções no caminho. Os arquivos *Source code* do GitHub não incluem o histórico Git nem todos os materiais de validação.

```powershell
git clone https://github.com/Sakamoto0110/void-agent-workplace.git
if ($LASTEXITCODE -ne 0) { throw 'Clone failed.' }
Set-Location .\void-agent-workplace
powershell.exe -NoProfile -ExecutionPolicy RemoteSigned -File .\tools\Build.ps1
```

Também é possível abrir `tools\Build.bat`. A primeira compilação pode baixar dependências e restaurar pacotes NuGet. O script prepara o PowerShell portátil, usa o SDK do .NET 10 e gera o painel, o Bridge e o host de implantação. Abra `tools\Vaw.Setup.exe` após o sucesso. A compilação não publica seu projeto nem registra clientes MCP.

Para conferir a plataforma e a documentação, execute na raiz do clone com PowerShell 7.

```powershell
.\tests\Platform.Tests.ps1
.\tests\DocumentationInventory.Tests.ps1
.\scripts\checkdocs.ps1 -RepositoryPath . -ConfigPath .\docs\checkdocs.json
```

<a id="repository-layout"></a>

| Caminho | Onde procurar |
| --- | --- |
| [apps](apps) e [tools](tools/README.md) | Control Center, Bridge, ferramentas auxiliares e instruções de compilação. |
| [adapters](adapters), [profiles](profiles) e [capabilities](capabilities) | Skills de cada agente, perfis de referência e catálogo de capacidades. |
| [src](src) e [scripts](scripts) | Implementação do runtime e comandos PowerShell. |
| [contracts](contracts) e [schemas](schemas) | Regras das operações e formatos dos registros. |
| [tests](tests) e [examples](examples) | Testes e exemplos para estudar o comportamento do VAW. |

### Para aprofundar

- [Arquitetura](docs/architecture.md) e [guia completo do Control Center](apps/Vaw.Setup/README.md)
- [Instalação, atualização e recuperação da versão 1.0](docs/release-1.0.md)
- [Planejamento](docs/ROADMAP.md), [tarefas](docs/TODO.md) e [problemas conhecidos](docs/ISSUES.md)
- [Critérios de validação](docs/VALIDATION_REQUIREMENTS.md), [resultados](docs/VALIDATIONS.md) e [histórico de mudanças](docs/CHANGELOG.md)
- [Referência técnica em inglês](README.en.md), com exemplos avançados de vínculos, perfis, pacotes, testes e notas de versão
