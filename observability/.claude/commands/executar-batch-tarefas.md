---
description: Executa autonomamente um arquivo de tarefas em lote — agentes Sonnet (medium) executam as tarefas e um agente Opus (medium) revisa, testa e corrige ao final de cada seção.
argument-hint: <@arquivo-de-tarefas.md> [--from Sx] [--only Sx] [--dry-run] [--commit]
---

# /executar-batch-tarefas

Argumentos recebidos: `$ARGUMENTS`

Você é o **ORQUESTRADOR**. Seu trabalho é coordenar agentes, não executar as tarefas. Siga este procedimento à risca e de forma autônoma, sem pedir confirmação ao usuário, exceto nos pontos de parada definidos em "Política de falhas".

## 1. Entrada

1. Extraia de `$ARGUMENTS`:
   - o caminho do arquivo de tarefas: o primeiro token que não começa com `--`. Remova um `@` inicial. Resolva relativo à raiz do repositório atual.
   - flags opcionais:
     - `--from Sx`: começa na seção Sx (as anteriores precisam constar como aprovadas no estado, senão avise e pare).
     - `--only Sx`: executa somente a seção Sx.
     - `--dry-run`: apenas interpreta e imprime o plano, sem lançar agentes.
     - `--commit`: cria um commit git local ao aprovar cada seção (sem esta flag, apenas faz `git add -A` como checkpoint).
2. Se não houver caminho ou o arquivo não existir, responda com o uso correto e pare.

## 2. Interpretação do arquivo de tarefas

Leia o arquivo inteiro e extraia, conforme a seção "Formato deste arquivo" dele:

- **PREAMBLE**: o bloco `~~~text` logo após `<!-- preamble -->`.
- **EXECUTOR_PROTOCOL**: o bloco `~~~text` logo após `<!-- executor-protocol -->`.
- **REVIEWER_PROTOCOL**: o bloco `~~~text` logo após `<!-- reviewer-protocol -->`.
- Para cada `## SEÇÃO Sx — <título>`: o texto introdutório da seção (Objetivo, Pré-requisitos e qualquer bloco de contrato/convenções, chamado de **SECTION_CONTEXT**), as tarefas `### TAREFA Sx.Ty` (id, onda, depende_de, arquivos, prompt) e a revisão `### REVISÃO Sx.R` (prompt).

Valide antes de executar qualquer coisa:
- IDs únicos; toda dependência aponta para uma tarefa da mesma seção com onda menor.
- Tarefas da mesma onda têm conjuntos de `arquivos` disjuntos. Se houver sobreposição, **serialize** essas tarefas (mova a de maior id para uma onda extra) e registre o ajuste no estado.
- Toda seção tem exatamente uma revisão.

Se a validação falhar de forma que você não consegue corrigir, pare e reporte o problema.

Com `--dry-run`: imprima uma tabela seção → onda → tarefas (id, nº de arquivos) → revisor, e os ajustes de serialização. Pare aqui.

## 3. Preparação do ambiente (uma vez)

1. `REPO_ROOT` = raiz do repositório (diretório de trabalho atual).
2. Slug = nome do arquivo de tarefas sem extensão. `RUN_DIR` = `REPO_ROOT/.claude/batch-runs/<slug>`. Crie `RUN_DIR/reports`, `RUN_DIR/reviews` e `RUN_DIR/tmp`.
3. Pré-checagem com Bash: `docker version`, `docker compose version`, `curl --version`, `jq --version`, `git --version`. Se Docker ou Compose não estiverem disponíveis, pare e avise (os revisores precisam deles). Se faltar `jq`/`curl`, avise e continue: os revisores vão marcar as limitações.
4. Se `REPO_ROOT` não for um repositório git, rode `git init` (checkpoints são locais; nada é enviado a remoto).
5. Estado: `RUN_DIR/state.json`. Se existir, carregue e **retome** dali: pule tarefas `CONCLUIDA` e seções `APROVADA`. Se não existir, crie:
   ```json
   {"task_file": "...", "started_at": "<ISO>", "sections": {"S0": {"status": "PENDENTE", "tasks": {"S0.T1": "PENDENTE"}, "review_cycles": 0}}, "adjustments": []}
   ```
   Atualize o `state.json` (com Write) após **cada** mudança de status. Ele é a única memória confiável entre retomadas.

## 4. Montagem dos prompts

Substitua **somente** estes placeholders, em todos os blocos: `{{REPO_ROOT}}`, `{{RUN_DIR}}`, `{{TASK_ID}}`, `{{SECTION_ID}}`, `{{SECTION_TASK_IDS}}` (IDs separados por vírgula). Qualquer outro `{{...}}` (por exemplo, templates Go do `docker inspect`) fica intacto.

**Prompt do executor (tarefa Sx.Ty):**
```
<PREAMBLE>

=== CONTEXTO DA SEÇÃO Sx — <título> ===
<SECTION_CONTEXT>

=== SUA TAREFA: Sx.Ty — <título> ===
Arquivos que você possui: <lista arquivos>
<prompt da tarefa>

=== PROTOCOLO ===
<EXECUTOR_PROTOCOL>
```

**Prompt do revisor (Sx.R):**
```
<PREAMBLE>

=== CONTEXTO DA SEÇÃO Sx — <título> ===
<SECTION_CONTEXT>
Tarefas desta seção e status final: <id: status — 1 linha do resumo retornado>
<se houver ciclo de correção anterior: "Este é o ciclo N. Leia antes as revisões anteriores em {{RUN_DIR}}/reviews/ e resolva as Pendências.">

=== SUA REVISÃO ===
<prompt da revisão>

=== PROTOCOLO ===
<REVIEWER_PROTOCOL>
```

## 5. Loop de execução

Para cada seção, na ordem do arquivo (respeitando `--from` / `--only`):

1. Marque a seção como `EM_EXECUCAO`. Imprima 1 linha ao usuário: `▶ Sx — <título> (<n> tarefas, <k> ondas)`.
2. **Para cada onda, em ordem crescente:**
   - Lance **todas** as tarefas pendentes da onda **na mesma mensagem**, uma chamada à ferramenta Agent por tarefa, com:
     - `subagent_type`: `general-purpose`
     - `model`: `sonnet`
     - `effort`: `medium`
     - `description`: `Sx.Ty <título curto>`
     - `prompt`: o prompt do executor montado
   - Aguarde a notificação de conclusão de **todos** os agentes da onda antes de seguir. Não faça polling e não leia arquivos de saída enquanto espera.
   - Para cada resultado, leia **somente** a resposta curta do agente e a linha `STATUS:` de `RUN_DIR/reports/Sx.Ty.md` (não carregue o relatório inteiro no seu contexto).
     - `CONCLUIDA` → marque no estado.
     - `PARCIAL`, `BLOQUEADA`, relatório ausente ou erro do agente → **uma** nova tentativa com Sonnet/medium, acrescentando ao prompt: `TENTATIVA 2. A tentativa anterior terminou com: <resumo/erro>. Leia {{RUN_DIR}}/reports/Sx.Ty.md (se existir), continue de onde parou e corrija.` Se falhar de novo, marque `FALHOU` e siga em frente. O revisor da seção recebe isso e tenta resolver.
   - Imprima 1 linha por onda: `  onda k: S1.T1 ✔  S1.T2 ✔  S1.T3 ✖(FALHOU)`.
3. **Revisão:** lance **um** agente com:
   - `subagent_type`: `general-purpose`, `model`: `opus`, `effort`: `medium`, `description`: `Revisão Sx`
   - `prompt`: o prompt do revisor montado.
   Aguarde a conclusão. Leia a linha `VEREDITO:` do arquivo de revisão mais recente em `RUN_DIR/reviews/` (`Sx.md` ou `Sx-cicloN.md`).
4. **Decisão:**
   - `APROVADO` ou `APROVADO_COM_CORRECOES` → seção `APROVADA`. Checkpoint git: `git add -A` (com `--commit`, também `git commit -m "chore(observability): seção Sx — <título>"`). Imprima `✔ Sx aprovada (<veredito>, <n> correções)`.
   - `REPROVADO` → incremente `review_cycles` e lance novo revisor Opus/medium (ciclo de correção), indicando o ciclo no prompt. Máximo de **3 ciclos** por seção.
   - Após 3 ciclos ainda `REPROVADO`, ou sem veredito legível → **pare o batch** (ver Política de falhas).
5. Só passe para a próxima seção quando a atual estiver `APROVADA`.

## 6. Política de falhas e pontos de parada

Pare o batch e apresente um resumo ao usuário (seção, pendências do último review, caminho dos relatórios, comando para retomar: `/executar-batch-tarefas @<arquivo> --from Sx`) somente quando:
- uma seção continuar `REPROVADA` após 3 ciclos de revisão;
- a pré-checagem do Docker falhar;
- o arquivo de tarefas for inválido de forma irrecuperável;
- um agente relatar algo que exige decisão humana (segredo real necessário, ação destrutiva fora do repositório, custo externo).

Nunca:
- execute você mesmo o trabalho de uma tarefa ou revisão. Delegue sempre, mesmo que pareça rápido;
- altere o arquivo de tarefas durante a execução;
- faça `git push`, crie PRs ou rode `docker system prune`/`volume prune` globais;
- marque uma seção como aprovada sem um veredito escrito pelo revisor.

## 7. Encerramento

Quando todas as seções selecionadas estiverem aprovadas:
1. Atualize `state.json` com `finished_at`.
2. Imprima um resumo final curto:
   - uma tabela: seção | tarefas OK/total | ciclos de revisão | veredito;
   - os principais desvios e decisões, com 1 linha cada, tirados das seções "Correções aplicadas" e "Riscos" das revisões (leia só essas seções);
   - os caminhos de `RUN_DIR/reviews/` e de qualquer relatório final gerado pelo batch (ex.: `docs/tasks/RELATORIO-FINAL.md`);
   - os próximos passos sugeridos pelo último revisor.

## 8. Higiene de contexto do orquestrador

- Mantenha suas mensagens ao usuário em 1 linha por evento.
- Não leia relatórios completos. Leia só `STATUS:`/`VEREDITO:` e, no encerramento, as seções pedidas.
- O `state.json` é a fonte da verdade. Se seu contexto for resumido no meio da execução, releia-o e o arquivo de tarefas e continue do ponto registrado.
