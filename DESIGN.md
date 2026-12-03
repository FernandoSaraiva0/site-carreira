# Design: handoff

## Conceito
Página de um profissional de infraestrutura: um nome grande, três listas ordenadas (Projetos, Blog, Contato). Cada item é um registro numa lista, não um cartão. O único gesto grande é o nome na abertura; o resto fica quieto.

## Tokens
| Token | Claro | Escuro | Uso |
|---|---|---|---|
| `--paper` | #f2f4f0 | #101a16 | fundo |
| `--ink` | #101a16 | #eef2ec | texto, botão |
| `--muted` | #4d5a53 | #a3b0a8 | tags, notas |
| `--rule` | #c9d1ca | #2a3a33 | linhas |
| `--moss` | #1d5c47 | #7fd1b0 | cargo na abertura |
| `--led` | #f2b01e | #f2b01e | foco, sublinhado de hover, base do botão |

Contraste: ink/paper e moss/paper acima de 7:1; muted/paper acima de 6:1.

## Tipografia
- Familjen Grotesk 700 (nome, -0.045em), 600 (títulos), 500 (tags, menu). Escala: nome `clamp(3.5rem, 15vw, 10.5rem)`; h2 até 2.25rem; h3 1.25rem.
- Newsreader 400 para texto corrido, 1.125rem/1.6, linhas de até 40rem.

## Layout
- Coluna única, alinhada à esquerda, máximo 62rem, gutter `clamp(1.25rem, 5vw, 3rem)`.
- Linha de lista: duas colunas (título e tag | descrição) acima de 640px; uma coluna abaixo.
- Topo fixo com marca e três links.

## Componentes
- **Linha (`.row`)**: título (link) + tag + descrição. Hover do título: sublinhado LED que cresce. Foco: contorno LED de 3px.
- **Botão (`.btn`)**: fundo ink, base LED de 3px; no hover desce 2px.
- **Pedido de currículo**: `mailto:` com assunto e corpo preenchidos. Não há arquivo para download.

## Acessibilidade
Link "Pular para o conteúdo", foco visível, `prefers-reduced-motion` respeitado, `prefers-color-scheme` nos dois temas, sem overflow horizontal em 390px.
