import AppKit
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let sim = SnowSimulation()
    private let tracker = WindowTracker()
    private var renderers: [ScreenRenderer] = []
    private var statusItem: NSStatusItem!
    private var lastTime: TimeInterval?
    private let defaults = UserDefaults.standard

    private let intensities: [(String, CGFloat)] = [("Leve", 0.5), ("Normal", 1), ("Forte", 2), ("Nevasca", 4)]
    private let accumulations: [(String, CGFloat)] = [("Desligado", 0), ("Lento", 1), ("Normal", 2.5), ("Rápido", 6)]
    private let winds: [(String, CGFloat)] = [("← Para a esquerda", -60), ("Sem vento", 0), ("Brisa", 15), ("Para a direita →", 60)]

    func applicationDidFinishLaunching(_ notification: Notification) {
        loadSettings()
        sim.windowExists = { [weak self] id in self?.tracker.exists(id) ?? false }
        setupStatusItem()
        rebuildScreens()
        NotificationCenter.default.addObserver(self, selector: #selector(screensChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    // MARK: - Telas

    @objc private func screensChanged() {
        // Pequeno atraso: as dimensões das telas costumam se estabilizar logo depois da notificação.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.rebuildScreens() }
    }

    private func rebuildScreens() {
        renderers.forEach { $0.close() }
        let screens = NSScreen.screens
        guard let primary = screens.first else { renderers = []; return }
        let primaryHeight = primary.frame.height
        renderers = screens.map { s in
            let f = s.frame
            let cg = CGRect(x: f.minX, y: primaryHeight - f.maxY, width: f.width, height: f.height)
            return ScreenRenderer(screen: s, cgRect: cg)
        }
        sim.setScreens(renderers.map(\.cgRect))
        lastTime = nil
        renderers.first?.scene.onUpdate = { [weak self] t in self?.tick(t) }
        for r in renderers {
            r.scene.onMouseDown = { [weak self] in
                guard let self, let m = self.mouseLocation() else { return }
                self.sim.grabSnowman(at: m)
            }
        }
    }

    private func tick(_ t: TimeInterval) {
        let dt = lastTime.map { min(1.0 / 20, max(1.0 / 240, t - $0)) } ?? 1.0 / 60
        lastTime = t
        let windows = tracker.snapshot()
        let mouse = mouseLocation()
        // Soltou o botão (o mouseUp pode ir para outra janela): arremessa o boneco.
        if sim.isHolding && NSEvent.pressedMouseButtons & 1 == 0 { sim.releaseSnowman() }
        sim.step(dt: dt, windows: windows, mouse: mouse)
        let hovering = mouse.flatMap { sim.snowman(at: $0) } != nil && sim.settings.mouse
        for r in renderers {
            // Arrastando: todas aceitam cliques, para o botão solto não "vazar" para o app de baixo.
            r.setInteractive(sim.isHolding || (hovering && mouse.map(r.cgRect.contains) == true))
            r.sync(with: sim)
        }
    }

    /// Posição do mouse em coordenadas globais CG (y para baixo).
    private func mouseLocation() -> CGPoint? {
        guard let primary = NSScreen.screens.first else { return nil }
        let m = NSEvent.mouseLocation
        return CGPoint(x: m.x, y: primary.frame.height - m.y)
    }

    // MARK: - Preferências

    private func loadSettings() {
        defaults.register(defaults: [
            "snowing": true, "intensity": 1.0, "accumulation": 2.5,
            "wind": 15.0, "mouse": true, "snowman": true,
        ])
        sim.settings.snowing = defaults.bool(forKey: "snowing")
        sim.settings.intensity = CGFloat(defaults.double(forKey: "intensity"))
        sim.settings.accumulation = CGFloat(defaults.double(forKey: "accumulation"))
        sim.settings.wind = CGFloat(defaults.double(forKey: "wind"))
        sim.settings.mouse = defaults.bool(forKey: "mouse")
        sim.settings.snowman = defaults.bool(forKey: "snowman")
    }

    private func saveSettings() {
        defaults.set(sim.settings.snowing, forKey: "snowing")
        defaults.set(Double(sim.settings.intensity), forKey: "intensity")
        defaults.set(Double(sim.settings.accumulation), forKey: "accumulation")
        defaults.set(Double(sim.settings.wind), forKey: "wind")
        defaults.set(sim.settings.mouse, forKey: "mouse")
        defaults.set(sim.settings.snowman, forKey: "snowman")
    }

    // MARK: - Menu

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "snowflake", accessibilityDescription: "Nevasca")
            button.image?.isTemplate = true
        }
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let s = sim.settings

        menu.addItem(item(s.snowing ? "Parar de nevar" : "Começar a nevar", #selector(toggleSnow), key: "s"))
        menu.addItem(.separator())
        menu.addItem(submenu("Intensidade", options: intensities, current: s.intensity, action: #selector(setIntensity(_:))))
        menu.addItem(submenu("Acúmulo", options: accumulations, current: s.accumulation, action: #selector(setAccumulation(_:))))
        menu.addItem(submenu("Vento", options: winds, current: s.wind, action: #selector(setWind(_:))))
        menu.addItem(.separator())
        menu.addItem(item("Interação com o mouse", #selector(toggleMouse), checked: s.mouse))
        menu.addItem(item("Bonecos de neve automáticos", #selector(toggleSnowman), checked: s.snowman))
        menu.addItem(item("Fazer um boneco de neve agora", #selector(makeSnowman), key: "b"))
        menu.addItem(item("Chamar o limpa-neve", #selector(callPlow), key: "l"))
        menu.addItem(item("Sacudir toda a neve", #selector(shakeAll), key: "x"))
        menu.addItem(.separator())
        menu.addItem(item("Abrir ao iniciar sessão", #selector(toggleLogin),
                          checked: SMAppService.mainApp.status == .enabled))
        menu.addItem(.separator())
        menu.addItem(item("Sair do Nevasca", #selector(quit), key: "q"))
    }

    private func item(_ title: String, _ action: Selector, key: String = "", checked: Bool = false) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
        i.target = self
        i.state = checked ? .on : .off
        return i
    }

    private func submenu(_ title: String, options: [(String, CGFloat)], current: CGFloat, action: Selector) -> NSMenuItem {
        let parent = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for (idx, opt) in options.enumerated() {
            let i = NSMenuItem(title: opt.0, action: action, keyEquivalent: "")
            i.target = self
            i.tag = idx
            i.state = abs(opt.1 - current) < 0.001 ? .on : .off
            sub.addItem(i)
        }
        parent.submenu = sub
        return parent
    }

    @objc private func toggleSnow() { sim.settings.snowing.toggle(); saveSettings() }
    @objc private func setIntensity(_ sender: NSMenuItem) { sim.settings.intensity = intensities[sender.tag].1; saveSettings() }
    @objc private func setAccumulation(_ sender: NSMenuItem) { sim.settings.accumulation = accumulations[sender.tag].1; saveSettings() }
    @objc private func setWind(_ sender: NSMenuItem) { sim.settings.wind = winds[sender.tag].1; saveSettings() }
    @objc private func toggleMouse() { sim.settings.mouse.toggle(); saveSettings() }
    @objc private func toggleSnowman() { sim.settings.snowman.toggle(); saveSettings() }
    @objc private func makeSnowman() { sim.requestSnowman() }
    @objc private func callPlow() { sim.requestPlow() }
    @objc private func shakeAll() { sim.shakeAll() }
    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Não foi possível alterar a abertura automática"
            alert.informativeText = "Rode o Nevasca a partir do Nevasca.app (de preferência em /Applications).\n\n\(error.localizedDescription)"
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }
}
