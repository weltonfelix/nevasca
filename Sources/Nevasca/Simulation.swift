import Foundation
import CoreGraphics

// Todas as coordenadas da simulação são globais no sistema do CoreGraphics:
// origem no canto superior esquerdo da tela principal, y crescendo para baixo.

struct TrackedWindow {
    let id: Int
    let frame: CGRect
    var isWidget = false   // widget do desktop (atrás dos apps, recebe neve)
}

struct SimSettings {
    var snowing = true
    var intensity: CGFloat = 1        // multiplicador de flocos por segundo
    var accumulation: CGFloat = 2.5   // 0 = não acumula
    var wind: CGFloat = 15            // px/s (negativo = para a esquerda)
    var mouse = true
    var snowman = true
    var maxPile: CGFloat = 16         // altura máxima da neve sobre uma janela (camada fina)
}

enum ParticleKind { case flake, clump }

struct Particle {
    var x: CGFloat
    var y: CGFloat
    var vx: CGFloat
    var vy: CGFloat
    var r: CGFloat
    var depth: CGFloat       // 0 = longe (não colide), 1 = perto
    var alpha: CGFloat
    var phase: CGFloat
    var kind: ParticleKind
    var ignoreID: Int = Int.min
    var ignoreUntil: Double = 0

    var collides: Bool { depth >= 0.3 }
}

/// Monte de neve sobre a borda superior de uma janela (ou o "chão" de uma tela).
final class Pile {
    static let colW: CGFloat = 3

    let id: Int
    let isGround: Bool
    var frame: CGRect
    var prevFrame: CGRect
    var heights: [CGFloat]
    var visible: [Bool]
    var hidden = false
    var vel = CGVector.zero
    var prevVel = CGVector.zero
    var accel = CGVector.zero
    var spillLeft: CGFloat = 0
    var spillRight: CGFloat = 0
    var lastExistCheck: Double = 0
    var lastMoveTime: Double = 0
    var cornerRadius = Pile.windowCornerRadius

    init(id: Int, frame: CGRect, isGround: Bool = false) {
        self.id = id
        self.frame = frame
        self.prevFrame = frame
        self.isGround = isGround
        let n = Pile.columnCount(for: frame.width)
        heights = Array(repeating: 0, count: n)
        visible = Array(repeating: true, count: n)
    }

    static func columnCount(for width: CGFloat) -> Int {
        max(1, Int((width / colW).rounded(.up)))
    }

    var top: CGFloat { frame.minY }

    func column(at x: CGFloat) -> Int? {
        guard x >= frame.minX, x < frame.maxX else { return nil }
        let c = Int((x - frame.minX) / Pile.colW)
        return (c >= 0 && c < heights.count) ? c : nil
    }

    func colX(_ i: Int) -> CGFloat {
        frame.minX + (CGFloat(i) + 0.5) * Pile.colW
    }

    // shortcut: raio fixo; o CGWindowList não informa o arredondado real de cada janela.
    static let windowCornerRadius: CGFloat = 16
    static let widgetCornerRadius: CGFloat = 22

    /// Quanto a borda da janela desce na coluna i por causa do canto arredondado.
    func cornerDrop(_ i: Int) -> CGFloat {
        guard !isGround else { return 0 }
        let r = cornerRadius
        let dx = min(colX(i) - frame.minX, frame.maxX - colX(i))
        guard dx < r else { return 0 }
        let d = r - max(0, dx)
        return r - (r * r - d * d).squareRoot()
    }
}

/// Caminhão limpa-neve que passa pelo chão de uma tela quando a neve acumula demais.
struct Plow {
    var active = false
    var groundIndex = 0
    var x: CGFloat = 0     // centro do caminhão
    var y: CGFloat = 0     // base (rodas)
    var dir: CGFloat = 1   // 1 = para a direita
}

/// Bola de neve rolando sobre um monte: cresce pegando a neve do caminho e vira boneco.
final class Snowball {
    let pileID: Int
    var offset: CGFloat        // x relativo a frame.minX do monte
    var dir: CGFloat
    var x: CGFloat = 0
    var y: CGFloat = 0         // ponto de contato com a neve
    var r: CGFloat = 3
    var spin: CGFloat = 0      // rotação acumulada (radianos)
    var visible = true
    var age: Double = 0
    var done = false

    init(pileID: Int, offset: CGFloat, dir: CGFloat) {
        self.pileID = pileID
        self.offset = offset
        self.dir = dir
    }
}

final class Snowman {
    enum State {
        case none
        case attached(pileID: Int, offset: CGFloat)
        case falling
        case held                // arrastado pelo mouse
    }
    var state: State = .none
    var x: CGFloat = 0
    var y: CGFloat = 0          // base do boneco
    var vx: CGFloat = 0
    var vy: CGFloat = 0
    var rotation: CGFloat = 0   // radianos, positivo = anti-horário (na tela)
    var angVel: CGFloat = 0
    var visible = false
    var bornAt: Double = 0
    var ignoreID = Int.min
    var ignoreUntil: Double = 0
    var grabOffset = CGVector.zero

    var isHeld: Bool {
        if case .held = state { return true }
        return false
    }

    var exists: Bool {
        if case .none = state { return false }
        return true
    }
}

final class SnowSimulation {
    var settings = SimSettings()

    private(set) var particles: [Particle] = []
    private(set) var piles: [Int: Pile] = [:]
    private(set) var grounds: [Pile] = []
    private(set) var plow = Plow()
    private var nextPlowCheck: Double = 10
    /// Montes ativos (não ocultos), da janela mais à frente para a mais atrás, seguidos dos chãos.
    private(set) var activePiles: [Pile] = []
    private(set) var screens: [CGRect] = []
    private(set) var snowmen: [Snowman] = []
    private(set) var snowballs: [Snowball] = []
    private var focusedID: Int?
    private var focusedSince: Double = 0
    let maxSnowmen = 4
    private(set) var time: Double = 0

    var windowExists: (Int) -> Bool = { _ in false }

    let maxParticles = 4500
    private var spawnAccum: CGFloat = 0
    private var union: CGRect = .zero
    private(set) var windowFrames: [CGRect] = []   // inclui widgets (oclusão dos montes)
    private(set) var appFrames: [CGRect] = []      // só apps: flocos não são desenhados sobre eles   // na ordem z (frente → trás)
    private var mouse: CGPoint?
    private var lastMouse: CGPoint?
    private(set) var mouseVel = CGVector.zero
    private var nextSnowmanTime: Double = 8
    private var forceSnowman = false

    // MARK: - Configuração

    func setScreens(_ rects: [CGRect]) {
        screens = rects
        union = rects.reduce(CGRect.null) { $0.union($1) }
        grounds = rects.enumerated().map { idx, r in
            Pile(id: -(idx + 1), frame: CGRect(x: r.minX, y: r.maxY, width: r.width, height: 1), isGround: true)
        }
        prewarm()
    }

    /// Espalha flocos pela tela para que a neve já apareça caindo ao abrir.
    private func prewarm() {
        particles.removeAll { $0.kind == .flake }
        guard settings.snowing else { return }
        for s in screens {
            let count = Int(14 * settings.intensity * s.width / 1000 * (s.height / 60))
            for _ in 0..<min(count, maxParticles / 2) {
                var p = makeFlake(in: s)
                p.y = CGFloat.random(in: s.minY...s.maxY)
                p.vy = 12 + p.depth * 28
                particles.append(p)
            }
        }
    }

    func requestSnowman() {
        forceSnowman = true
        nextSnowmanTime = time
    }

    /// Derruba toda a neve acumulada.
    func shakeAll() {
        for p in piles.values where !p.hidden { dump(p, vx: 0, vy: 0) }
        for g in grounds { dump(g, vx: 0, vy: -150) }
        for sm in snowmen where sm.exists { detachSnowman(sm, vx: 0, vy: -250, spin: CGFloat.random(in: -5...5)) }
    }

    // MARK: - Passo principal

    func step(dt: Double, windows: [TrackedWindow], mouse newMouse: CGPoint?) {
        time += dt
        let fdt = CGFloat(dt)
        updateWindows(windows, dt: fdt)
        computeVisibility()
        updateMouse(newMouse, dt: fdt)
        if settings.snowing { spawn(dt: fdt) }
        updateParticles(dt: fdt)
        if settings.mouse { sweepWithMouse() }
        settle(dt: fdt)
        updateSnowballs(dt: fdt)
        updateSnowmen(dt: fdt)
        updatePlow(dt: fdt)
    }

    // MARK: - Caminhão limpa-neve

    /// Pedido manual (menu): manda o caminhão para o chão com mais neve.
    func requestPlow() {
        guard !plow.active,
              let i = grounds.indices.max(by: { averageHeight(grounds[$0]) < averageHeight(grounds[$1]) }) else { return }
        startPlow(on: i)
    }

    private func averageHeight(_ g: Pile) -> CGFloat {
        g.heights.reduce(0, +) / CGFloat(max(1, g.heights.count))
    }

    private func startPlow(on i: Int) {
        let g = grounds[i]
        plow = Plow(active: true, groundIndex: i, x: 0, y: g.top, dir: Bool.random() ? 1 : -1)
        plow.x = plow.dir > 0 ? g.frame.minX - 40 : g.frame.maxX + 40
    }

    private func updatePlow(dt: CGFloat) {
        let cap = settings.maxPile * 0.6   // mesmo teto do chão em deposit()
        if !plow.active {
            guard time >= nextPlowCheck else { return }
            nextPlowCheck = time + 2
            if let i = grounds.indices.first(where: { averageHeight(grounds[$0]) > cap * 0.55 }) { startPlow(on: i) }
            return
        }
        guard plow.groundIndex < grounds.count else { plow.active = false; return }
        let g = grounds[plow.groundIndex]
        plow.x += plow.dir * 110 * dt
        let blade = plow.x + plow.dir * 22
        if let c = g.column(at: blade) {
            for j in max(0, c - 2)...min(g.heights.count - 1, c + 2) {
                let leave: CGFloat = (j / 2) % 2 == 0 ? 1.3 : 0.5   // marca de pneu: sulcos a cada 6pt
                guard g.heights[j] > leave else { continue }
                let take = g.heights[j] - leave
                g.heights[j] = leave
                // Metade some, metade é jogada para frente/cima como pó.
                emit(area: take * Pile.colW * 0.5, x: g.colX(j), y: g.top - 3,
                     vx: plow.dir * 170, vy: -200, sourceID: g.id)
            }
        }
        plow.y = g.top - (g.column(at: plow.x).map { g.heights[$0] } ?? 0)
        for sm in snowmen {
            if case .attached(let pid, _) = sm.state, pid == g.id, abs(sm.x - blade) < 8 {
                detachSnowman(sm, vx: plow.dir * 260, vy: -380, spin: -plow.dir * 6)
            }
        }
        if (plow.dir > 0 && plow.x > g.frame.maxX + 60) || (plow.dir < 0 && plow.x < g.frame.minX - 60) {
            plow.active = false
            nextPlowCheck = time + 30
        }
    }

    // MARK: - Janelas

    private func updateWindows(_ windows: [TrackedWindow], dt: CGFloat) {
        var seen = Set<Int>()
        windowFrames = windows.map(\.frame)
        appFrames = windows.filter { !$0.isWidget }.map(\.frame)
        let front = windows.first { !$0.isWidget }?.id
        if front != focusedID { focusedID = front; focusedSince = time }

        for w in windows {
            seen.insert(w.id)
            guard let p = piles[w.id] else {
                let np = Pile(id: w.id, frame: w.frame)
                if w.isWidget { np.cornerRadius = Pile.widgetCornerRadius }
                piles[w.id] = np
                continue
            }
            p.prevFrame = p.frame
            if p.hidden {
                // Janela voltou (desminimizada / voltou de outro Space).
                p.hidden = false
                if abs(p.frame.width - w.frame.width) > 0.5 { resize(p, to: w.frame) }
                p.frame = w.frame
                p.prevFrame = w.frame
                p.vel = .zero; p.prevVel = .zero; p.accel = .zero
                continue
            }
            if abs(p.frame.width - w.frame.width) > 0.5 {
                resize(p, to: w.frame)
                p.vel = .zero; p.prevVel = .zero; p.accel = .zero
                continue
            }
            let old = p.frame
            p.frame = w.frame
            // O window server pode atualizar a posição a menos de 60 Hz durante o arraste:
            // mede a velocidade entre mudanças reais de posição em vez de quadro a quadro.
            let moved = abs(w.frame.minX - old.minX) > 0.01 || abs(w.frame.minY - old.minY) > 0.01
            var raw = p.vel
            if moved {
                let span = CGFloat(max(Double(dt), min(0.1, time - p.lastMoveTime)))
                raw = CGVector(dx: (w.frame.minX - old.minX) / span, dy: (w.frame.minY - old.minY) / span)
                p.lastMoveTime = time
            } else if time - p.lastMoveTime > 0.07 {
                raw = .zero
            }
            let kv = 1 - exp(-dt / 0.04)
            let ka = 1 - exp(-dt / 0.08)
            p.prevVel = p.vel
            p.vel = CGVector(dx: p.vel.dx + (raw.dx - p.vel.dx) * kv, dy: p.vel.dy + (raw.dy - p.vel.dy) * kv)
            let a = CGVector(dx: (p.vel.dx - p.prevVel.dx) / dt, dy: (p.vel.dy - p.prevVel.dy) / dt)
            p.accel = CGVector(dx: p.accel.dx + (a.dx - p.accel.dx) * ka, dy: p.accel.dy + (a.dy - p.accel.dy) * ka)
            shake(p, dt: dt)
        }

        // Janelas que sumiram da tela.
        let missing = piles.keys.filter { !seen.contains($0) }
        for id in missing {
            guard let p = piles[id] else { continue }
            if p.hidden {
                // De tempos em tempos, confirma se a janela oculta ainda existe.
                if time - p.lastExistCheck > 3 {
                    p.lastExistCheck = time
                    if !windowExists(id) { piles[id] = nil }
                }
                continue
            }
            if windowExists(id) {
                p.hidden = true          // minimizada ou em outro Space: guarda a neve
                p.lastExistCheck = time
            } else {
                dump(p, vx: p.vel.dx, vy: p.vel.dy)  // janela fechada: a neve cai
                piles[id] = nil
            }
        }

        activePiles = windows.compactMap { piles[$0.id] } + grounds
    }

    private func resize(_ p: Pile, to newFrame: CGRect) {
        let old = p.frame
        let oldH = p.heights
        let n = Pile.columnCount(for: newFrame.width)
        var newH = [CGFloat](repeating: 0, count: n)
        let leftFixed = abs(newFrame.minX - old.minX) < 1
        let rightFixed = !leftFixed && abs(newFrame.maxX - old.maxX) < 1
        var used = [Bool](repeating: false, count: oldH.count)
        for i in 0..<n {
            let j: Int
            if leftFixed { j = i }
            else if rightFixed { j = oldH.count - n + i }
            else { j = Int(CGFloat(i) * CGFloat(oldH.count) / CGFloat(n)) }
            if j >= 0 && j < oldH.count { newH[i] = oldH[j]; used[j] = true }
        }
        // Colunas que ficaram para fora ao encolher a janela caem.
        if leftFixed || rightFixed {
            for j in 0..<oldH.count where !used[j] && oldH[j] > 0.3 {
                emit(area: oldH[j] * Pile.colW, x: p.colX(j), y: old.minY - oldH[j] * 0.5,
                     vx: 0, vy: 0, sourceID: p.id)
            }
        }
        p.frame = newFrame
        p.prevFrame = newFrame
        p.heights = newH
        p.visible = Array(repeating: true, count: n)
    }

    /// Movimento brusco da janela: a neve escorrega e é arremessada.
    private func shake(_ p: Pile, dt: CGFloat) {
        let ax = p.accel.dx, ay = p.accel.dy
        let n = p.heights.count

        // Inércia: ao acelerar para um lado a neve "escorrega" para o outro.
        if abs(ax) > 2500 && n > 1 {
            let k = min(0.12, (abs(ax) - 2500) / 60000)
            let dir = ax > 0 ? -1 : 1
            var h = p.heights
            for i in 0..<n where p.heights[i] > 0.05 {
                let m = p.heights[i] * k
                h[i] -= m
                let j = i + dir
                // Na borda a neve só se acumula; cair fica para sacudidas fortes.
                h[j >= 0 && j < n ? j : i] += m
            }
            p.heights = h
        }

        // y cresce para baixo: ay > 0 é a janela acelerando para baixo (a neve "flutua").
        // Só sacudidas ou paradas bruscas derrubam; velocidade constante nunca.
        let s = max(0, abs(ax) - 9000) + max(0, ay - 5000)
        guard s > 0 else { return }
        let frac = min(0.7, s / 14000)

        for i in 0..<n where p.heights[i] > 0.2 && p.visible[i] {
            let dh = p.heights[i] * frac * CGFloat.random(in: 0.6...1)
            p.heights[i] -= dh
            emit(area: dh * Pile.colW, x: p.colX(i), y: p.top - p.heights[i] - dh * 0.5,
                 vx: p.prevVel.dx, vy: p.prevVel.dy, sourceID: p.id)
        }

        if frac > 0.1 {
            for b in snowballs where b.pileID == p.id {
                b.done = true
                emit(area: .pi * b.r * b.r * 0.5, x: b.x, y: b.y - b.r, vx: p.prevVel.dx, vy: p.prevVel.dy, sourceID: p.id)
            }
        }
        for sm in snowmen {
            if case .attached(let pid, _) = sm.state, pid == p.id, frac > 0.1 {
                detachSnowman(sm, vx: p.prevVel.dx, vy: p.prevVel.dy - 120, spin: CGFloat.random(in: -7...7))
            }
        }
    }

    /// Visibilidade de cada coluna: escondida se uma janela mais à frente cobre a borda superior.
    private func computeVisibility() {
        var k = 0
        for p in activePiles where !p.isGround {
            var occ: [(CGFloat, CGFloat)] = []
            for f in 0..<k {
                let q = windowFrames[f]
                if q.minY < p.top - 0.5 && q.maxY > p.top && q.maxX > p.frame.minX && q.minX < p.frame.maxX {
                    occ.append((q.minX, q.maxX))
                }
            }
            fillVisibility(p, occluders: occ)
            k += 1
        }
        for g in grounds {
            var occ: [(CGFloat, CGFloat)] = []
            for q in windowFrames where q.maxY >= g.top - 1 && q.minY < g.top
                && q.maxX > g.frame.minX && q.minX < g.frame.maxX {
                occ.append((q.minX, q.maxX))
            }
            fillVisibility(g, occluders: occ)
        }
    }

    private func fillVisibility(_ p: Pile, occluders: [(CGFloat, CGFloat)]) {
        if occluders.isEmpty {
            for i in 0..<p.visible.count { p.visible[i] = true }
            return
        }
        for i in 0..<p.visible.count {
            let x = p.colX(i)
            p.visible[i] = !occluders.contains { x >= $0.0 && x <= $0.1 }
        }
    }

    // MARK: - Partículas

    private func makeFlake(in s: CGRect) -> Particle {
        let depth = CGFloat.random(in: 0...1)
        let margin: CGFloat = 60 + abs(settings.wind) * 4
        let xMin = s.minX - (settings.wind > 0 ? margin : 20)
        let xMax = s.maxX + (settings.wind < 0 ? margin : 20)
        return Particle(
            x: CGFloat.random(in: xMin...xMax),
            y: s.minY - CGFloat.random(in: 6...40),
            vx: settings.wind * 0.5,
            vy: 8 + depth * 16,
            r: 0.5 + depth * 1.4 + CGFloat.random(in: 0...0.3),
            depth: depth,
            alpha: 0.3 + depth * 0.65,
            phase: CGFloat.random(in: 0...(2 * .pi)),
            kind: .flake)
    }

    private func spawn(dt: CGFloat) {
        let totalW = screens.reduce(0) { $0 + $1.width }
        guard totalW > 0 else { return }
        spawnAccum += 18 * settings.intensity * totalW / 1000 * dt
        while spawnAccum >= 1 {
            spawnAccum -= 1
            guard particles.count < maxParticles else { spawnAccum = 0; break }
            var pick = CGFloat.random(in: 0..<totalW)
            var screen = screens[0]
            for s in screens {
                if pick < s.width { screen = s; break }
                pick -= s.width
            }
            particles.append(makeFlake(in: screen))
        }
    }

    /// Transforma uma área de neve acumulada em pelotas que caem.
    private func emit(area: CGFloat, x: CGFloat, y: CGFloat, vx: CGFloat, vy: CGFloat, sourceID: Int) {
        var remaining = area
        let acc = max(settings.accumulation, 0.5)
        while remaining > 0.5 && particles.count < maxParticles {
            let r = CGFloat.random(in: 0.6...1.6)   // pó fino que se espalha, não pelotas
            remaining -= 0.6 * r * r * acc
            particles.append(Particle(
                x: x + CGFloat.random(in: -2...2),
                y: y + CGFloat.random(in: -2...2),
                vx: vx + CGFloat.random(in: -110...110),
                vy: vy - CGFloat.random(in: 0...140),
                r: r,
                depth: 1,
                alpha: 0.95,
                phase: CGFloat.random(in: 0...(2 * .pi)),
                kind: .clump,
                ignoreID: sourceID,
                ignoreUntil: time + 0.25))
        }
    }

    private func dump(_ p: Pile, vx: CGFloat, vy: CGFloat) {
        for i in 0..<p.heights.count where p.heights[i] > 0.2 {
            emit(area: p.heights[i] * Pile.colW, x: p.colX(i), y: p.top - p.heights[i] * 0.5,
                 vx: vx, vy: vy, sourceID: p.id)
            p.heights[i] = 0
        }
    }

    private func updateParticles(dt: CGFloat) {
        let t = CGFloat(time)
        let wind = settings.wind * (0.7 + 0.3 * sin(t * 0.13)) + settings.wind * 0.4 * max(0, sin(t * 0.47))
        let accumulate = settings.accumulation > 0
        let mouseOn = settings.mouse
        let m = mouse ?? CGPoint(x: -1e6, y: -1e6)
        let mv = mouseVel
        let bounds = union.insetBy(dx: -260, dy: -80)

        var i = 0
        while i < particles.count {
            var p = particles[i]
            let prevY = p.y

            switch p.kind {
            case .flake:
                let terminal = 12 + p.depth * 28   // queda lenta: neve de Natal, não nevasca
                let targetVx = wind * (0.4 + p.depth * 0.6) + sin(t * 0.9 + p.phase) * (8 + p.depth * 10)
                p.vx += (targetVx - p.vx) * min(1, 2.0 * dt)
                p.vy += (terminal - p.vy) * min(1, 2.5 * dt)
            case .clump:
                p.vy += 600 * dt
                p.vy -= p.vy * 1.2 * dt
                p.vx += (wind - p.vx) * min(1, 0.6 * dt)
            }

            if mouseOn {
                let dx = p.x - m.x, dy = p.y - m.y
                let d2 = dx * dx + dy * dy
                if d2 < 80 * 80 && d2 > 0.01 {
                    let d = sqrt(d2)
                    let f = 1 - d / 80
                    p.vx += (dx / d * 1500 + mv.dx * 2.5) * f * dt
                    p.vy += (dy / d * 1500 + mv.dy * 2.5) * f * dt
                }
            }

            p.x += p.vx * dt
            p.y += p.vy * dt

            var remove = false
            if accumulate && p.collides && p.vy > 0,
               let hit = surfaceHit(x: p.x, prevY: prevY, y: p.y, ignoreID: p.ignoreID, ignoreUntil: p.ignoreUntil) {
                deposit(hit.0, column: hit.1, r: p.r)
                remove = true
            } else if p.y > bounds.maxY || p.x < bounds.minX || p.x > bounds.maxX || p.y < bounds.minY - 400 {
                remove = true
            }

            if remove {
                particles.swapAt(i, particles.count - 1)
                particles.removeLast()
            } else {
                particles[i] = p
                i += 1
            }
        }
    }

    /// Encontra a superfície de neve (janela ou chão) atravessada entre prevY e y.
    private func surfaceHit(x: CGFloat, prevY: CGFloat, y: CGFloat, ignoreID: Int, ignoreUntil: Double) -> (Pile, Int)? {
        for pile in activePiles {
            if pile.id == ignoreID && time < ignoreUntil { continue }
            guard let c = pile.column(at: x), pile.visible[c] else { continue }
            let h = pile.heights[c] - pile.cornerDrop(c)
            let surfNow = pile.top - h
            let surfPrev = pile.prevFrame.minY - h
            if prevY <= surfPrev + 0.5 && y >= surfNow {
                return (pile, c)
            }
        }
        return nil
    }

    private func deposit(_ pile: Pile, column c: Int, r: CGFloat) {
        let area = 0.6 * r * r * settings.accumulation
        let cap = pile.isGround ? settings.maxPile * 0.6 : settings.maxPile
        let weights: [(Int, CGFloat)] = [(-3, 0.05), (-2, 0.1), (-1, 0.2), (0, 0.3), (1, 0.2), (2, 0.1), (3, 0.05)]
        for (o, w) in weights {
            let j = c + o
            guard j >= 0 && j < pile.heights.count else { continue }
            pile.heights[j] = min(cap, pile.heights[j] + area * w / Pile.colW)
        }
    }

    // MARK: - Mouse

    private func updateMouse(_ m: CGPoint?, dt: CGFloat) {
        mouse = m
        if let m, let last = lastMouse {
            let raw = CGVector(dx: (m.x - last.x) / dt, dy: (m.y - last.y) / dt)
            mouseVel = CGVector(dx: mouseVel.dx * 0.6 + raw.dx * 0.4, dy: mouseVel.dy * 0.6 + raw.dy * 0.4)
        }
        lastMouse = m
    }

    /// Passar o cursor rápido sobre um monte espalha a neve.
    private func sweepWithMouse() {
        guard let m = mouse else { return }
        let speed = hypot(mouseVel.dx, mouseVel.dy)

        if speed > 450 {
            for snowman in snowmen where snowman.visible && snowman.exists && !snowman.isHeld
                && abs(m.x - snowman.x) < 18 && m.y < snowman.y + 2 && m.y > snowman.y - 72 {
                detachSnowman(snowman, vx: mouseVel.dx * 0.4, vy: min(0, mouseVel.dy * 0.4) - 300,
                              spin: (mouseVel.dx > 0 ? -1 : 1) * CGFloat.random(in: 4...9))
            }
        }

        guard speed > 250 else { return }
        for pile in activePiles {
            guard let c = pile.column(at: m.x), pile.visible[c] else { continue }
            let surf = pile.top - pile.heights[c]
            guard m.y > surf - 10 && m.y < pile.top + 4 else { continue }
            let strength = min(0.6, speed / 3000)
            for j in max(0, c - 5)...min(pile.heights.count - 1, c + 5) where pile.visible[j] && pile.heights[j] > 0.3 {
                let falloff = 1 - CGFloat(abs(j - c)) / 6
                let take = pile.heights[j] * strength * falloff
                pile.heights[j] -= take
                emit(area: take * Pile.colW, x: pile.colX(j), y: pile.top - pile.heights[j] - take,
                     vx: mouseVel.dx * 0.6, vy: min(mouseVel.dy * 0.6, 0) - 260, sourceID: pile.id)
            }
            break
        }
    }

    // MARK: - Assentamento / derretimento

    private func settle(dt: CGFloat) {
        let melt: CGFloat = settings.snowing ? 0.012 : 0.35
        let maxD: CGFloat = 0.9          // declive máximo por coluna: um domo contínuo por janela
        let edgeMax = settings.maxPile * 0.4
        let clumpArea = 0.6 * 2.5 * 2.5 * max(settings.accumulation, 0.5)

        for pile in activePiles {
            var h = pile.heights
            let n = h.count
            if n >= 2 {
                for _ in 0..<3 {
                    for i in 0..<(n - 1) {
                        let d = h[i] - h[i + 1]
                        if d > maxD {
                            let m = (d - maxD) * 0.3
                            h[i] -= m; h[i + 1] += m
                        } else if d < -maxD {
                            let m = (-d - maxD) * 0.3
                            h[i + 1] -= m; h[i] += m
                        }
                    }
                }
            }
            if !pile.isGround {
                // Bordas arredondadas: o excesso escorrega pela lateral da janela.
                if h[0] > edgeMax {
                    let m = (h[0] - edgeMax) * 0.3
                    h[0] -= m; pile.spillLeft += m * Pile.colW
                }
                if h[n - 1] > edgeMax {
                    let m = (h[n - 1] - edgeMax) * 0.3
                    h[n - 1] -= m; pile.spillRight += m * Pile.colW
                }
            }
            // Janela em foco há um tempo "aquece" e derrete a própria neve aos poucos.
            let focusMelt: CGFloat = pile.id == focusedID && time - focusedSince > 15 ? 0.25 : 0
            for i in 0..<n where h[i] > 0 { h[i] = max(0, h[i] - (melt + focusMelt) * dt) }
            pile.heights = h

            if pile.spillLeft > clumpArea {
                if pile.visible[0] {
                    emit(area: pile.spillLeft, x: pile.frame.minX - 2, y: pile.top - h[0] - 1,
                         vx: pile.vel.dx - 25, vy: pile.vel.dy, sourceID: pile.id)
                }
                pile.spillLeft = 0
            }
            if pile.spillRight > clumpArea {
                if pile.visible[n - 1] {
                    emit(area: pile.spillRight, x: pile.frame.maxX + 2, y: pile.top - h[n - 1] - 1,
                         vx: pile.vel.dx + 25, vy: pile.vel.dy, sourceID: pile.id)
                }
                pile.spillRight = 0
            }
        }
    }

    // MARK: - Boneco de neve

    private func pile(withID id: Int) -> Pile? {
        if id < 0 {
            let idx = -id - 1
            return idx < grounds.count ? grounds[idx] : nil
        }
        return piles[id]
    }

    private func detachSnowman(_ snowman: Snowman, vx: CGFloat, vy: CGFloat, spin: CGFloat) {
        var ignore = Int.min
        if case .attached(let pid, _) = snowman.state { ignore = pid }
        snowman.state = .falling
        snowman.vx = vx
        snowman.vy = vy
        snowman.angVel = spin
        snowman.ignoreID = ignore
        snowman.ignoreUntil = time + 0.3
        snowman.visible = true
    }

    private func updateSnowmen(dt: CGFloat) {
        for snowman in snowmen { update(snowman, dt: dt) }
        snowmen.removeAll { !$0.exists }
        let wantsMore = settings.snowman && snowmen.count + snowballs.count < maxSnowmen
        if (wantsMore || forceSnowman) && time >= nextSnowmanTime { trySpawnSnowman() }
    }

    private func update(_ snowman: Snowman, dt: CGFloat) {
        switch snowman.state {
        case .none:
            snowman.visible = false

        case .attached(let pid, let offset):
            guard let p = pile(withID: pid) else {
                detachSnowman(snowman, vx: 0, vy: 0, spin: CGFloat.random(in: -3...3))
                return
            }
            if p.hidden { snowman.visible = false; return }
            let x = p.frame.minX + offset
            guard let c = p.column(at: x) else {
                detachSnowman(snowman, vx: p.vel.dx, vy: p.vel.dy, spin: CGFloat.random(in: -4...4))
                return
            }
            snowman.x = x
            snowman.y = p.top - p.heights[c] + p.cornerDrop(c) + 2
            snowman.visible = p.visible[c]
            let target = max(-0.6, min(0.6, p.accel.dx / 9000))
            snowman.rotation += (target - snowman.rotation) * min(1, 10 * dt)
            if abs(target) > 0.5 {
                detachSnowman(snowman, vx: p.prevVel.dx, vy: p.prevVel.dy - 120, spin: target > 0 ? 6 : -6)
            }

        case .held:
            guard let m = mouse else { return }
            snowman.x = m.x + snowman.grabOffset.dx
            snowman.y = m.y + snowman.grabOffset.dy
            snowman.visible = true
            let target = max(-0.5, min(0.5, -mouseVel.dx / 3000))   // balança ao ser arrastado
            snowman.rotation += (target - snowman.rotation) * min(1, 8 * dt)

        case .falling:
            let prevY = snowman.y
            snowman.vy += 1500 * dt
            snowman.vx -= snowman.vx * 0.4 * dt
            snowman.x += snowman.vx * dt
            snowman.y += snowman.vy * dt
            snowman.rotation += snowman.angVel * dt
            snowman.visible = true
            // Brincadeira: caindo sobre o ponteiro, o boneco quica para cima; bater de lado o empurra.
            if settings.mouse, snowman.vy > 0, let m = mouse,
               abs(m.x - snowman.x) < 18, m.y <= snowman.y + 4, m.y >= snowman.y - 72 {   // corpo todo (1,4×)
                snowman.vy = -650 + min(0, mouseVel.dy) * 0.3
                snowman.vx = (snowman.x - m.x) * 14 + mouseVel.dx * 0.3
                snowman.angVel = (m.x - snowman.x) * 0.4
                snowman.ignoreUntil = 0
                return
            }
            if snowman.vy > 0,
               let hit = surfaceHit(x: snowman.x, prevY: prevY, y: snowman.y,
                                    ignoreID: snowman.ignoreID, ignoreUntil: snowman.ignoreUntil) {
                let p = hit.0
                if snowman.vy > 350 { dent(p, column: hit.1, impact: snowman.vy) }
                snowman.state = .attached(pileID: p.id, offset: snowman.x - p.frame.minX)
                // Caiu de mau jeito? Endireita aos poucos (via alvo de rotação).
                snowman.rotation = snowman.rotation.truncatingRemainder(dividingBy: 2 * .pi)
                if snowman.rotation > .pi { snowman.rotation -= 2 * .pi }
                if snowman.rotation < -.pi { snowman.rotation += 2 * .pi }
            } else if snowman.y > union.maxY + 80 || snowman.x < union.minX - 300 || snowman.x > union.maxX + 300 {
                snowman.state = .none   // saiu da tela: removido em updateSnowmen
                snowman.visible = false
                nextSnowmanTime = max(nextSnowmanTime, time + 20)
            }
        }
    }

    /// Ergue um boneco onde já há neve suficiente (janelas ou chão), longe dos outros bonecos.
    private func trySpawnSnowman() {
        let minGap: CGFloat = 40
        for p in activePiles.shuffled() {
            let n = p.heights.count
            guard n > 40 else { continue }
            let taken = snowmen.compactMap { sm -> CGFloat? in
                if case .attached(let pid, _) = sm.state, pid == p.id { return sm.x }
                return nil
            } + snowballs.filter { $0.pileID == p.id }.map(\.x)
            func free(_ i: Int) -> Bool { taken.allSatisfy { abs($0 - p.colX(i)) > minGap } }
            var best = -1
            var bestH: CGFloat = forceSnowman ? -1 : 8
            for i in 15..<(n - 15) where p.visible[i] && p.heights[i] > bestH && free(i) {
                best = i
                bestH = p.heights[i]
            }
            if forceSnowman && best >= 0 {
                // No pedido manual, prefere o meio da janela.
                let mid = n / 2
                if p.visible[mid] && free(mid) { best = mid }
            }
            if best >= 0 {
                if forceSnowman {
                    addSnowman(on: p, x: p.colX(best))
                } else {
                    snowballs.append(Snowball(pileID: p.id, offset: p.colX(best) - p.frame.minX,
                                              dir: Bool.random() ? 1 : -1))
                }
                forceSnowman = false
                nextSnowmanTime = time + Double.random(in: 25...45)
                return
            }
        }
        nextSnowmanTime = time + 1
    }

    // MARK: - Bola de neve, arrastar, buracos

    private func addSnowman(on p: Pile, x: CGFloat) {
        let snowman = Snowman()
        snowman.state = .attached(pileID: p.id, offset: x - p.frame.minX)
        snowman.x = x
        if let c = p.column(at: x) { snowman.y = p.top - p.heights[c] + p.cornerDrop(c) + 2 }
        snowman.visible = true
        snowman.bornAt = time
        snowmen.append(snowman)
    }

    private func updateSnowballs(dt: CGFloat) {
        let speed: CGFloat = 45
        let finalR: CGFloat = 14     // ~ bola de baixo do boneco (11pt × 1,4)
        for b in snowballs where !b.done {
            guard let p = pile(withID: b.pileID), !p.hidden else { b.done = true; continue }
            b.age += Double(dt)
            b.offset += b.dir * speed * dt
            let margin = b.r + 4 + p.cornerRadius
            if b.offset < margin { b.offset = margin; b.dir = 1 }
            if b.offset > p.frame.width - margin { b.offset = p.frame.width - margin; b.dir = -1 }
            let x = p.frame.minX + b.offset
            guard let c = p.column(at: x) else { b.done = true; continue }
            // Pega a neve embaixo da bola (deixa um rastro) e cresce com ela.
            var gathered: CGFloat = 0
            let reach = max(1, Int(b.r * 0.6 / Pile.colW))
            for j in max(0, c - reach)...min(p.heights.count - 1, c + reach) {
                let t = min(p.heights[j], 10 * dt)
                p.heights[j] -= t
                gathered += t * Pile.colW
            }
            b.r = (b.r * b.r + gathered * 0.9 / .pi).squareRoot()
            b.x = x
            b.y = p.top - p.heights[c] + p.cornerDrop(c)
            b.spin -= b.dir * speed * dt / b.r
            b.visible = p.visible[c]
            if b.r >= finalR || (b.age > 10 && b.r > 8) {
                addSnowman(on: p, x: x)
                b.done = true
            } else if b.age > 10 {
                b.done = true   // pouca neve: a bolinha se desfaz
                emit(area: .pi * b.r * b.r * 0.5, x: x, y: b.y - b.r, vx: 0, vy: -60, sourceID: p.id)
            }
        }
        snowballs.removeAll { $0.done }
    }

    /// Boneco que cai com força afunda a neve e espirra pó.
    private func dent(_ p: Pile, column c: Int, impact: CGFloat) {
        let strength = min(0.7, impact / 2000)
        for j in max(0, c - 5)...min(p.heights.count - 1, c + 5) {
            let k = (1 - CGFloat(abs(j - c)) / 6) * strength
            let take = p.heights[j] * k
            guard take > 0.05 else { continue }
            p.heights[j] -= take
            emit(area: take * Pile.colW * 0.5, x: p.colX(j), y: p.top - p.heights[j],
                 vx: CGFloat(j - c) * 25, vy: -150, sourceID: p.id)
        }
    }

    /// Boneco sob o ponteiro (área do corpo, 1,4×).
    func snowman(at m: CGPoint) -> Snowman? {
        snowmen.last { $0.visible && $0.exists && abs(m.x - $0.x) < 18 && m.y <= $0.y + 4 && m.y >= $0.y - 72 }
    }

    var isHolding: Bool { snowmen.contains { $0.isHeld } }

    @discardableResult
    func grabSnowman(at m: CGPoint) -> Bool {
        guard settings.mouse, let s = snowman(at: m) else { return false }
        s.state = .held
        s.grabOffset = CGVector(dx: s.x - m.x, dy: s.y - m.y)
        return true
    }

    /// Solta o boneco arrastado, arremessando com a velocidade do mouse.
    func releaseSnowman() {
        for s in snowmen where s.isHeld {
            let v = CGVector(dx: max(-2500, min(2500, mouseVel.dx)), dy: max(-2500, min(2500, mouseVel.dy)))
            detachSnowman(s, vx: v.dx, vy: v.dy, spin: -v.dx * 0.004)
        }
    }
}
