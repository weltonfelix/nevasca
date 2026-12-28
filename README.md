# ❄️ Nevasca

Snow falling on your Mac, piling up on top of your windows and the Dock. A menu bar app (no Dock icon) written in Swift with SpriteKit. "Nevasca" is Portuguese for "blizzard".

[Leia em português](README.pt-BR.md)

> [!NOTE]
> This project is vibecoded: the code was written mostly by AI. Expect rough edges and use it at your own risk.

## Running

Requires macOS 13 or later and Xcode (or the Command Line Tools).

```bash
./build-app.sh
open build/Nevasca.app
```

The script signs the app ad hoc, so you don't need an Apple developer account.

For development, use `swift run` or open `Package.swift` in Xcode.

Nevasca doesn't ask for screen recording permission. It only reads window positions (`CGWindowListCopyWindowInfo`), which doesn't require it.

## Features

- **Layered snow**: background flakes are smaller and fainter and fall straight through; foreground flakes collide.
- **Accumulation** along the top edge of windows and desktop widgets. Piles spread out, round off at the ends and spill over the sides. Snow only builds up where the edge is visible.
- **Snowy ground** at the bottom of each screen, in front of the Dock.
- **Moving windows**:
  - snow travels with its window;
  - accelerating one way makes the snow slide the other way;
  - shaking or stopping abruptly throws the snow off, and it can land on other windows;
  - closing a window drops all its snow; minimizing it or switching Spaces keeps the snow until the window returns;
  - resizing trims the pile, and whatever is left outside falls.
- **Mouse**: the pointer pushes flakes away and scatters snow when it sweeps quickly through a pile.
- **Snowmen** ☃️: a snowball rolls along a deep enough pile, grows and turns into a snowman. Snowmen fall when you shake their window, and you can drag and throw them.
- **Snowplow**: clears the ground when too much snow builds up, or whenever you call it.
- **Melting**: snow melts slowly once it stops snowing, and also on a window that stays in focus.

## Menu

The interface is in Portuguese. Click the snowflake in the menu bar:

| Menu item | What it does |
|---|---|
| Começar a nevar / Parar de nevar | Start or stop the snow |
| Intensidade | Snowfall intensity |
| Acúmulo | Accumulation speed, or off |
| Vento | Wind direction and strength |
| Interação com o mouse | Toggle mouse interaction |
| Bonecos de neve automáticos | Toggle automatic snowmen |
| Fazer um boneco de neve agora | Make a snowman now |
| Chamar o limpa-neve | Call the snowplow |
| Sacudir toda a neve | Shake off all the snow |
| Abrir ao iniciar sessão | Open at login |
| Sair do Nevasca | Quit |

## Project structure

| File | Role |
|---|---|
| `Simulation.swift` | Physics: flakes, piles, collisions, shaking, mouse, snowmen, snowplow |
| `WindowTracker.swift` | Reads visible windows and their z-order |
| `ScreenRenderer.swift` | One transparent overlay window per screen, drawn with SpriteKit |
| `AppDelegate.swift` | Main loop, menu and preferences |

Fine-tuning lives in `Simulation.swift`: shake thresholds in `shake(_:dt:)`, maximum pile height in `SimSettings.maxPile` and pile slope in `settle(dt:)`.

## License

[MIT](LICENSE)
