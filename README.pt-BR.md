# ❄️ Nevasca

Neve caindo no seu Mac, acumulando em cima das janelas e no Dock. App de barra de menus (sem ícone no Dock), em Swift + SpriteKit.

> [!NOTE]
> Este projeto é vibecoded: o código foi escrito em sua maior parte por IA. Pode ter arestas; use por sua conta e risco.

## Rodar

Requer macOS 13+ e Xcode (ou as Command Line Tools).

```bash
./build-app.sh
open build/Nevasca.app
```

Para desenvolver: `swift run` ou abra a pasta no Xcode (File ▸ Open… no `Package.swift`).

Não pede permissão de gravação de tela: só a posição das janelas é lida (`CGWindowListCopyWindowInfo`), e isso não exige permissão.

## O que faz

- **Neve em camadas**: flocos ao fundo (menores e mais apagados) passam direto; os da frente colidem.
- **Acúmulo** na borda de cima de cada janela, com ângulo de repouso (o monte se espalha e arredonda nas pontas) e o excesso escorregando pelas laterais. Só acumula onde a borda está visível (janelas da frente escondem e bloqueiam).
- **Chão de neve** na base de cada tela, por cima do Dock.
- **Mexer as janelas**:
  - a neve vai junto com a janela;
  - acelerar para um lado faz a neve escorregar para o outro;
  - sacudir ou parar bruscamente arremessa a neve com a inércia (ela cai e pode pousar em outras janelas);
  - subir uma janela de repente "recolhe" os flocos que estavam no caminho;
  - fechar a janela derruba toda a neve dela; minimizar ou trocar de Space guarda a neve até a janela voltar;
  - redimensionar corta o monte (o que sobra pra fora cai).
- **Mouse**: o cursor afasta os flocos e, passando rápido rente a um monte, espalha a neve.
- **Boneco de neve ☃️**: aparece sozinho quando um monte fica alto o bastante. Ele balança quando a janela acelera, cai se você sacudir (ou acertá-lo com o cursor) e pousa onde cair.
- **Derrete** devagar quando a neve para.

## Menu (floco na barra de menus)

Começar/parar de nevar · Intensidade · Acúmulo · Vento · Interação com o mouse · Bonecos automáticos · Fazer um boneco agora · Sacudir toda a neve · Abrir ao iniciar sessão · Sair

## Estrutura

| Arquivo | Papel |
|---|---|
| `Simulation.swift` | Física: flocos, montes por janela, colisão, sacudidas, mouse, boneco |
| `WindowTracker.swift` | Leitura das janelas visíveis e da ordem z |
| `ScreenRenderer.swift` | Uma janela transparente e sem cliques por tela, desenhada com SpriteKit |
| `AppDelegate.swift` | Loop, menu e preferências |

Ajustes finos estão nas constantes de `Simulation.swift`: limiares de sacudida em `shake(_:)`, altura máxima em `SimSettings.maxPile` e ângulo de repouso em `settle(dt:)`.
