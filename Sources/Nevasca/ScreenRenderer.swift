import AppKit
import SpriteKit

final class SnowScene: SKScene {
    var onUpdate: ((TimeInterval) -> Void)?
    var onMouseDown: (() -> Void)?

    override func update(_ currentTime: TimeInterval) {
        onUpdate?(currentTime)
    }

    // Só chega aqui quando a janela aceita cliques (cursor sobre um boneco).
    override func mouseDown(with event: NSEvent) {
        onMouseDown?()
    }
}

/// Recebe o primeiro clique mesmo com o app inativo (senão o clique no boneco se perde).
final class SnowView: SKView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Uma janela transparente, sem cliques, cobrindo uma tela; desenha a simulação com SpriteKit (GPU).
final class ScreenRenderer {
    let cgRect: CGRect            // retângulo da tela em coordenadas globais CG (y para baixo)
    let window: NSWindow
    let view: SKView
    let scene: SnowScene

    private let pileLayer = SKNode()
    private let flakeLayer = SKNode()
    private let backFlakeLayer = SKNode()
    private let snowmanLayer = SKNode()
    private var snowmanNodes: [SKNode] = []
    private let plowNode = ScreenRenderer.makePlow()
    private var snowballNodes: [SKNode] = []
    private var decorCheckedAt: TimeInterval = -1000
    private var night = false
    private var christmas = false
    private var flakeNodes: [SKSpriteNode] = []
    private var backFlakeNodes: [SKSpriteNode] = []
    private var pileNodes: [Int: SKShapeNode] = [:]

    private static let flakeTexture: SKTexture = makeFlakeTexture()
    private static let snowFill = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.97)
    private static let snowEdge = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.9)   // só suaviza a borda

    init(screen: NSScreen, cgRect: CGRect) {
        // Painel não-ativador: clicar num boneco não tira o foco do app atual.
        let win = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel],
                          backing: .buffered, defer: false)
        win.hidesOnDeactivate = false
        win.setFrame(screen.frame, display: false)
        win.isOpaque = false
        win.backgroundColor = .clear
        win.hasShadow = false
        win.ignoresMouseEvents = true
        win.level = .statusBar
        win.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        win.isReleasedWhenClosed = false

        let skView = SnowView(frame: NSRect(origin: .zero, size: screen.frame.size))
        skView.allowsTransparency = true
        skView.ignoresSiblingOrder = false
        skView.preferredFramesPerSecond = 60

        let snowScene = SnowScene(size: screen.frame.size)
        snowScene.backgroundColor = .clear
        snowScene.scaleMode = .resizeFill

        self.cgRect = cgRect
        self.window = win
        self.view = skView
        self.scene = snowScene

        backFlakeLayer.zPosition = 0
        pileLayer.zPosition = 1
        snowmanLayer.zPosition = 2
        plowNode.zPosition = 2.5
        plowNode.isHidden = true
        snowScene.addChild(plowNode)
        flakeLayer.zPosition = 3
        snowScene.addChild(backFlakeLayer)
        snowScene.addChild(pileLayer)
        snowScene.addChild(snowmanLayer)
        snowScene.addChild(flakeLayer)

        skView.presentScene(snowScene)
        win.contentView = skView
        win.orderFrontRegardless()
    }

    /// Aceita cliques só quando preciso (cursor sobre um boneco ou arrastando).
    func setInteractive(_ on: Bool) {
        if window.ignoresMouseEvents == on { window.ignoresMouseEvents = !on }
    }

    func close() {
        scene.onUpdate = nil
        view.presentScene(nil)
        window.orderOut(nil)
        window.close()
    }

    @inline(__always)
    private func toScene(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: x - cgRect.minX, y: cgRect.maxY - y)
    }

    // MARK: - Sincronização com a simulação

    func sync(with sim: SnowSimulation) {
        syncPiles(sim)
        syncFlakes(sim)
        syncSnowballs(sim)
        syncSnowmen(sim)
        syncPlow(sim)
    }

    private func syncPiles(_ sim: SnowSimulation) {
        var used = Set<Int>()
        let reach = cgRect.insetBy(dx: -4, dy: -(sim.settings.maxPile + 4))
        for pile in sim.activePiles {
            let area = CGRect(x: pile.frame.minX, y: pile.top - sim.settings.maxPile,
                              width: pile.frame.width, height: sim.settings.maxPile + 2)
            guard area.intersects(reach), let (path, contour) = makePaths(for: pile) else { continue }
            let node: SKShapeNode
            if let existing = pileNodes[pile.id] {
                node = existing
            } else {
                // O SpriteKit só suaviza (antialias) o traço, não o preenchimento: o contorno de cima
                // é um traço fino, só em retas (curvas no traço custavam ~50% da CPU), e a base não
                // tem traço para não virar borda na janela.
                node = SKShapeNode()
                node.fillColor = ScreenRenderer.snowFill
                node.strokeColor = .clear
                node.lineWidth = 0
                let edge = SKShapeNode()
                edge.fillColor = .clear
                edge.strokeColor = ScreenRenderer.snowEdge
                edge.lineWidth = 1
                edge.lineJoin = .round
                edge.isAntialiased = true
                node.addChild(edge)
                pileLayer.addChild(node)
                pileNodes[pile.id] = node
            }
            // Atribuir path força o SpriteKit a refazer o traçado; só quando o monte mudou.
            if node.path != path {
                node.path = path
                (node.children.first as? SKShapeNode)?.path = contour
            }
            node.isHidden = false
            used.insert(pile.id)
        }
        for (id, node) in pileNodes where !used.contains(id) {
            node.removeFromParent()
            pileNodes[id] = nil
        }
    }

    /// Forma do monte (preenchimento) e seu contorno de cima, apenas nos trechos não cobertos por janelas da frente.
    private func makePaths(for pile: Pile) -> (CGPath, CGPath)? {
        let path = CGMutablePath()
        let contour = CGMutablePath()
        let h = pile.heights
        let vis = pile.visible
        let n = h.count
        let cw = Pile.colW
        let base = cgRect.maxY - pile.top   // sem sobreposição: senão vira uma borda branca na janela
        let minH: CGFloat = 0.3                // abaixo disso a coluna não é desenhada
        var drew = false
        var i = 0
        while i < n {
            while i < n && !(vis[i] && h[i] > minH) { i += 1 }
            let start = i
            while i < n && vis[i] && h[i] > minH { i += 1 }
            let end = i
            guard end > start else { continue }

            let x0 = pile.frame.minX + CGFloat(start) * cw - cgRect.minX
            let x1 = min(pile.frame.minX + CGFloat(end) * cw, pile.frame.maxX) - cgRect.minX
            let pts = (start..<end).map { k in
                CGPoint(x: pile.colX(k) - cgRect.minX, y: base + h[k] - minH - pile.cornerDrop(k))
            }
            let top = [CGPoint(x: x0, y: base - pile.cornerDrop(start)), CGPoint(x: x0, y: pts[0].y)]
                + pts
                + [CGPoint(x: x1, y: pts[pts.count - 1].y), CGPoint(x: x1, y: base - pile.cornerDrop(end - 1))]
            contour.addLines(between: top)
            path.addLines(between: top)
            // Base segue a borda da janela, inclusive o canto arredondado.
            for k in stride(from: end - 1, through: start, by: -1) {
                path.addLine(to: CGPoint(x: pts[k - start].x, y: base - pile.cornerDrop(k)))
            }
            path.addLine(to: CGPoint(x: x0, y: base - pile.cornerDrop(start)))
            path.closeSubpath()
            drew = true
        }
        return drew ? (path, contour) : nil
    }

    private func syncFlakes(_ sim: SnowSimulation) {
        let bounds = cgRect.insetBy(dx: -8, dy: -8)
        var front = 0
        var back = 0
        for p in sim.particles where bounds.contains(CGPoint(x: p.x, y: p.y)) {
            // Flocos caem atrás dos apps: não desenha os que estão sobre uma janela.
            if p.kind == .flake, sim.appFrames.contains(where: { $0.contains(CGPoint(x: p.x, y: p.y)) }) { continue }
            let node: SKSpriteNode
            if p.collides {
                if front == flakeNodes.count { flakeNodes.append(makeFlakeNode(in: flakeLayer)) }
                node = flakeNodes[front]; front += 1
            } else {
                if back == backFlakeNodes.count { backFlakeNodes.append(makeFlakeNode(in: backFlakeLayer)) }
                node = backFlakeNodes[back]; back += 1
            }
            node.isHidden = false
            node.position = toScene(p.x, p.y)
            let s = p.r * (p.kind == .clump ? 2.5 : 2.7)
            node.size = CGSize(width: s, height: s)
            node.alpha = p.alpha
        }
        for k in front..<flakeNodes.count { flakeNodes[k].isHidden = true }
        for k in back..<backFlakeNodes.count { backFlakeNodes[k].isHidden = true }
    }

    private func makeFlakeNode(in layer: SKNode) -> SKSpriteNode {
        let node = SKSpriteNode(texture: ScreenRenderer.flakeTexture)
        layer.addChild(node)
        return node
    }

    private func syncSnowballs(_ sim: SnowSimulation) {
        var used = 0
        for b in sim.snowballs where b.visible
            && cgRect.insetBy(dx: -30, dy: -30).contains(CGPoint(x: b.x, y: b.y)) {
            if used == snowballNodes.count {
                let node = ScreenRenderer.makeSnowball()
                snowmanLayer.addChild(node)
                snowballNodes.append(node)
            }
            let node = snowballNodes[used]; used += 1
            node.isHidden = false
            node.position = toScene(b.x, b.y - b.r + 1)
            node.zRotation = b.spin
            node.setScale(b.r / 10)
        }
        for k in used..<snowballNodes.count { snowballNodes[k].isHidden = true }
    }

    private func syncSnowmen(_ sim: SnowSimulation) {
        // De tempos em tempos: gorro à noite (20h–6h), presente em 24–25/12.
        let now = Date.timeIntervalSinceReferenceDate
        var decorChanged = false
        if now - decorCheckedAt > 30 {
            decorCheckedAt = now
            let c = Calendar.current.dateComponents([.hour, .month, .day], from: Date())
            let n = (c.hour ?? 12) >= 20 || (c.hour ?? 12) < 6
            let x = c.month == 12 && (c.day == 24 || c.day == 25)
            decorChanged = n != night || x != christmas
            night = n; christmas = x
        }
        var used = 0
        for s in sim.snowmen where s.visible && s.exists
            && cgRect.insetBy(dx: -60, dy: -100).contains(CGPoint(x: s.x, y: s.y)) {
            if used == snowmanNodes.count {
                let node = ScreenRenderer.makeSnowman()
                snowmanLayer.addChild(node)
                snowmanNodes.append(node)
                applyDecor(to: node)
            }
            let node = snowmanNodes[used]; used += 1
            node.isHidden = false
            node.position = toScene(s.x, s.y)
            node.zRotation = s.rotation
            // "Pop" ao aparecer.
            let age = CGFloat(sim.time - s.bornAt)
            var scale: CGFloat = 1
            if age < 0.4 {
                let t = age / 0.4 - 1   // easeOutBack
                scale = 1 + 2.7 * t * t * t + 1.7 * t * t
            }
            node.setScale(max(0.05, scale) * 1.4)
        }
        for k in used..<snowmanNodes.count { snowmanNodes[k].isHidden = true }
        if decorChanged { snowmanNodes.forEach(applyDecor) }
    }

    private func applyDecor(to node: SKNode) {
        node.childNode(withName: "tophat")?.isHidden = night
        node.childNode(withName: "beanie")?.isHidden = !night
        node.childNode(withName: "gift")?.isHidden = !christmas
    }

    private func syncPlow(_ sim: SnowSimulation) {
        let p = sim.plow
        let onScreen = p.active && cgRect.insetBy(dx: -60, dy: -40).contains(CGPoint(x: p.x, y: p.y))
        plowNode.isHidden = !onScreen
        guard onScreen else { return }
        plowNode.position = toScene(p.x, p.y)
        plowNode.xScale = p.dir
    }

    // MARK: - Arte

    /// Caminhão limpa-neve virado para a direita; origem na base, no centro.
    private static func makePlow() -> SKNode {
        let root = SKNode()
        let yellow = NSColor(srgbRed: 0.98, green: 0.78, blue: 0.12, alpha: 1)
        let yellowEdge = NSColor(srgbRed: 0.80, green: 0.58, blue: 0.05, alpha: 1)
        let dark = NSColor(srgbRed: 0.15, green: 0.15, blue: 0.17, alpha: 1)
        func box(_ r: CGRect, _ color: NSColor, edge: NSColor? = nil, radius: CGFloat = 1.5) -> SKShapeNode {
            let n = SKShapeNode(rect: r, cornerRadius: radius)
            n.fillColor = color
            n.strokeColor = edge ?? color   // traço fino só para suavizar a borda
            n.lineWidth = 0.8
            return n
        }
        // Braço e lâmina na frente
        root.addChild(box(CGRect(x: 8, y: 6, width: 8, height: 2.5), dark, radius: 0.8))
        let blade = CGMutablePath()
        blade.move(to: CGPoint(x: 15, y: 1))
        blade.addLine(to: CGPoint(x: 21, y: 0))
        blade.addLine(to: CGPoint(x: 22, y: 14))
        blade.addLine(to: CGPoint(x: 16, y: 13))
        blade.closeSubpath()
        let bladeNode = SKShapeNode(path: blade)
        bladeNode.fillColor = NSColor(srgbRed: 0.62, green: 0.65, blue: 0.70, alpha: 1)
        bladeNode.strokeColor = NSColor(srgbRed: 0.45, green: 0.48, blue: 0.53, alpha: 1)
        bladeNode.lineWidth = 0.8
        root.addChild(bladeNode)
        // Carroceria, cabine e janela
        root.addChild(box(CGRect(x: -20, y: 4, width: 29, height: 10), yellow, edge: yellowEdge))
        root.addChild(box(CGRect(x: -15, y: 13, width: 15, height: 11), yellow, edge: yellowEdge, radius: 2))
        root.addChild(box(CGRect(x: -12, y: 15.5, width: 9.5, height: 6.5),
                          NSColor(srgbRed: 0.62, green: 0.85, blue: 0.98, alpha: 1), radius: 1))
        // Giroflex
        let beacon = SKShapeNode(circleOfRadius: 1.8)
        beacon.fillColor = NSColor(srgbRed: 1, green: 0.45, blue: 0.1, alpha: 1)
        beacon.strokeColor = beacon.fillColor
        beacon.position = CGPoint(x: -7.5, y: 25.5)
        root.addChild(beacon)
        beacon.run(.repeatForever(.sequence([.fadeAlpha(to: 0.3, duration: 0.35), .fadeAlpha(to: 1, duration: 0.35)])))
        // Rodas
        for x: CGFloat in [-15, -6, 3] {
            let w = SKShapeNode(circleOfRadius: 3.8)
            w.fillColor = dark
            w.strokeColor = NSColor(srgbRed: 0.35, green: 0.35, blue: 0.38, alpha: 1)
            w.lineWidth = 1
            w.position = CGPoint(x: x, y: 3.8)
            root.addChild(w)
        }
        return root
    }

    private static func makeFlakeTexture() -> SKTexture {
        let size: CGFloat = 32
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext,
                  let space = CGColorSpace(name: CGColorSpace.sRGB) else { return false }
            let colors = [
                CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1),
                CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.85),
                CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0),
            ] as CFArray
            guard let gradient = CGGradient(colorsSpace: space, colors: colors, locations: [0, 0.4, 1]) else { return false }
            let c = CGPoint(x: rect.midX, y: rect.midY)
            ctx.drawRadialGradient(gradient, startCenter: c, startRadius: 0, endCenter: c,
                                   endRadius: rect.width / 2, options: [])
            return true
        }
        return SKTexture(image: image)
    }

    /// Bola de neve de raio 10 (escalada pelo raio real), com marcas para ver o giro; origem no centro.
    private static func makeSnowball() -> SKNode {
        let ball = SKShapeNode(circleOfRadius: 10)
        ball.fillColor = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        ball.strokeColor = NSColor(srgbRed: 0.80, green: 0.86, blue: 0.95, alpha: 1)
        ball.lineWidth = 1
        for a: CGFloat in [0.4, 2.5, 4.4] {
            let mark = CGMutablePath()
            mark.addArc(center: .zero, radius: 6, startAngle: a, endAngle: a + 0.7, clockwise: false)
            let m = SKShapeNode(path: mark)
            m.strokeColor = NSColor(srgbRed: 0.82, green: 0.87, blue: 0.95, alpha: 1)
            m.lineWidth = 1.2
            m.lineCap = .round
            ball.addChild(m)
        }
        return ball
    }

    /// Boneco de neve desenhado com formas; origem na base.
    private static func makeSnowman() -> SKNode {
        let root = SKNode()
        let white = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        let edge = NSColor(srgbRed: 0.68, green: 0.77, blue: 0.92, alpha: 1)
        let coal = NSColor(srgbRed: 0.12, green: 0.12, blue: 0.14, alpha: 1)
        let wood = NSColor(srgbRed: 0.42, green: 0.27, blue: 0.15, alpha: 1)

        func line(_ points: [CGPoint], width: CGFloat) -> SKShapeNode {
            let p = CGMutablePath()
            p.addLines(between: points)
            let n = SKShapeNode(path: p)
            n.strokeColor = wood
            n.lineWidth = width
            n.lineCap = .round
            return n
        }
        func ball(_ r: CGFloat, _ y: CGFloat) -> SKShapeNode {
            let n = SKShapeNode(circleOfRadius: r)
            n.fillColor = white
            n.strokeColor = edge
            n.lineWidth = 1
            n.position = CGPoint(x: 0, y: y)
            return n
        }
        func dot(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat = 1.1) -> SKShapeNode {
            let n = SKShapeNode(circleOfRadius: r)
            n.fillColor = coal
            n.strokeColor = .clear
            n.position = CGPoint(x: x, y: y)
            return n
        }

        // Braços (atrás do corpo)
        root.addChild(line([CGPoint(x: -6, y: 26), CGPoint(x: -17, y: 33), CGPoint(x: -20, y: 37)], width: 1.6))
        root.addChild(line([CGPoint(x: -15, y: 32), CGPoint(x: -17, y: 28)], width: 1.2))
        root.addChild(line([CGPoint(x: 6, y: 26), CGPoint(x: 17, y: 33), CGPoint(x: 20, y: 37)], width: 1.6))
        root.addChild(line([CGPoint(x: 15, y: 32), CGPoint(x: 18, y: 28)], width: 1.2))

        root.addChild(ball(11, 10))
        root.addChild(ball(8, 25))
        root.addChild(ball(6.2, 37))

        // Botões
        root.addChild(dot(0, 27, 0.9))
        root.addChild(dot(0, 23, 0.9))
        root.addChild(dot(0, 13, 1))

        // Cachecol
        let scarf = SKShapeNode(rectOf: CGSize(width: 15, height: 3.2), cornerRadius: 1.4)
        scarf.fillColor = NSColor(srgbRed: 0.86, green: 0.16, blue: 0.2, alpha: 1)
        scarf.strokeColor = .clear
        scarf.position = CGPoint(x: 0, y: 31.5)
        root.addChild(scarf)
        let tail = SKShapeNode(rectOf: CGSize(width: 3.2, height: 8), cornerRadius: 1.2)
        tail.fillColor = scarf.fillColor
        tail.strokeColor = .clear
        tail.position = CGPoint(x: 4.5, y: 27.5)
        tail.zRotation = -0.2
        root.addChild(tail)

        // Olhos e nariz de cenoura
        root.addChild(dot(-2.2, 39))
        root.addChild(dot(2.2, 39))
        let nose = CGMutablePath()
        nose.move(to: CGPoint(x: 0, y: 37.8))
        nose.addLine(to: CGPoint(x: 7.5, y: 36.6))
        nose.addLine(to: CGPoint(x: 0, y: 35.6))
        nose.closeSubpath()
        let noseNode = SKShapeNode(path: nose)
        noseNode.fillColor = NSColor(srgbRed: 1, green: 0.55, blue: 0.1, alpha: 1)
        noseNode.strokeColor = .clear
        root.addChild(noseNode)

        // Cartola (dia) e gorro (noite): trocados em applyDecor
        let topHat = SKNode()
        topHat.name = "tophat"
        root.addChild(topHat)
        let brim = SKShapeNode(rectOf: CGSize(width: 15, height: 2), cornerRadius: 1)
        brim.fillColor = coal
        brim.strokeColor = .clear
        brim.position = CGPoint(x: 0, y: 43.5)
        topHat.addChild(brim)
        let hat = SKShapeNode(rectOf: CGSize(width: 9.5, height: 8), cornerRadius: 1)
        hat.fillColor = coal
        hat.strokeColor = .clear
        hat.position = CGPoint(x: 0, y: 48)
        topHat.addChild(hat)
        let band = SKShapeNode(rectOf: CGSize(width: 9.5, height: 1.6))
        band.fillColor = scarf.fillColor
        band.strokeColor = .clear
        band.position = CGPoint(x: 0, y: 45.4)
        topHat.addChild(band)

        let beanie = SKNode()
        beanie.name = "beanie"
        beanie.isHidden = true
        let cap = CGMutablePath()
        cap.addArc(center: CGPoint(x: 0, y: 41.5), radius: 6.6, startAngle: 0, endAngle: .pi, clockwise: false)
        cap.closeSubpath()
        let capNode = SKShapeNode(path: cap)
        capNode.fillColor = scarf.fillColor
        capNode.strokeColor = scarf.fillColor
        capNode.lineWidth = 0.6
        beanie.addChild(capNode)
        let cuff = SKShapeNode(rectOf: CGSize(width: 14, height: 2.6), cornerRadius: 1.2)
        cuff.fillColor = white
        cuff.strokeColor = edge
        cuff.lineWidth = 0.6
        cuff.position = CGPoint(x: 0, y: 41.8)
        beanie.addChild(cuff)
        let pom = SKShapeNode(circleOfRadius: 2)
        pom.fillColor = white
        pom.strokeColor = edge
        pom.lineWidth = 0.6
        pom.position = CGPoint(x: 0, y: 48.6)
        beanie.addChild(pom)
        root.addChild(beanie)

        let gift = SKNode()
        gift.name = "gift"
        gift.isHidden = true
        let box = SKShapeNode(rect: CGRect(x: 14, y: 0, width: 11, height: 9), cornerRadius: 1)
        box.fillColor = NSColor(srgbRed: 0.16, green: 0.55, blue: 0.32, alpha: 1)
        box.strokeColor = NSColor(srgbRed: 0.10, green: 0.40, blue: 0.22, alpha: 1)
        box.lineWidth = 0.6
        gift.addChild(box)
        let gold = NSColor(srgbRed: 1, green: 0.82, blue: 0.25, alpha: 1)
        let ribbonV = SKShapeNode(rect: CGRect(x: 18.7, y: 0, width: 1.6, height: 9))
        ribbonV.fillColor = gold; ribbonV.strokeColor = gold; ribbonV.lineWidth = 0.3
        gift.addChild(ribbonV)
        let ribbonH = SKShapeNode(rect: CGRect(x: 14, y: 3.7, width: 11, height: 1.6))
        ribbonH.fillColor = gold; ribbonH.strokeColor = gold; ribbonH.lineWidth = 0.3
        gift.addChild(ribbonH)
        for dx: CGFloat in [-1.8, 1.8] {
            let loop = SKShapeNode(ellipseOf: CGSize(width: 3.4, height: 2.4))
            loop.fillColor = .clear; loop.strokeColor = gold; loop.lineWidth = 1
            loop.position = CGPoint(x: 19.5 + dx, y: 10)
            gift.addChild(loop)
        }
        root.addChild(gift)

        return root
    }
}
