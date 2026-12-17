import AppKit
import SwiftUI
import Carbon.HIToolbox

final class CommandPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let agent = Session()
    let overlays = Overlays()
    let bar = CommandPanel(contentRect:NSRect(x:0,y:0,width:510,height:144),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
    var settingsWindow: NSWindow?
    var previousApp: NSRunningApplication?
    var statusItem: NSStatusItem!
    var globalMonitor: Any?
    var localMonitor: Any?
    var hotKey: EventHotKeyRef?
    var handler: EventHandlerRef?
    var escapeAt: TimeInterval = -2
    var shortcutLatch = ShortcutLatch()

    func applicationDidFinishLaunching(_ notification:Notification) {
        installMenus()
        bar.isReleasedWhenClosed = false
        bar.hidesOnDeactivate = false
        bar.isFloatingPanel = true
        bar.level = NSWindow.Level(rawValue:NSWindow.Level.floating.rawValue+1)
        bar.hasShadow = true
        bar.isOpaque = false
        bar.backgroundColor = .clear
        bar.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle]
        bar.title = "Glide"
        bar.delegate = self
        let root = Bar(agent:agent) { [weak self] h in self?.resize(h) }
        let host = NSHostingView(rootView:root)
        host.sizingOptions = []
        bar.contentView = host
        agent.hide = { [weak self] in self?.hideBar() }
        agent.openSettings = { [weak self] in self?.showSettings(access:false) }
        agent.openAccess = { [weak self] in self?.showSettings(access:true) }
        agent.releaseFocus = { [weak self] in
            guard let self else { return }
            self.bar.makeFirstResponder(nil)
            if self.bar.isKeyWindow { self.bar.resignKey() }
        }
        agent.clear = { [weak self] in self?.overlays.clear() }
        agent.movePanel = { [weak self] action,frame in self?.avoid(action,frame) }
        agent.draw = { [weak self] action,frame,preview in
            if !preview { self?.avoid(action,frame) }
            self?.overlays.show(action,frame:frame,preview:preview)
        }
        agent.settingsChanged = { [weak self] in self?.registerShortcut() }
        installMonitors()
        registerShortcut()
        showBar()
    }

    func installMenus() {
        let menu = NSMenu()
        let app = NSMenu()
        app.addItem(withTitle:"Glide Settings…",action:#selector(settingsAction),keyEquivalent:",").target = self
        app.addItem(withTitle:"Glide Access…",action:#selector(accessAction),keyEquivalent:"").target = self
        app.addItem(withTitle:"Quit Glide",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        menu.addItem(withTitle:"Glide",action:nil,keyEquivalent:"").submenu = app
        let edit = NSMenu(title:"Edit")
        for (title,action,key) in [("Undo","undo:","z"),("Cut","cut:","x"),("Copy","copy:","c"),("Paste","paste:","v"),("Select All","selectAll:","a")] {
            edit.addItem(withTitle:title,action:Selector(action),keyEquivalent:key)
        }
        menu.addItem(withTitle:"Edit",action:nil,keyEquivalent:"").submenu = edit
        NSApp.mainMenu = menu
        statusItem = NSStatusBar.system.statusItem(withLength:NSStatusItem.squareLength)
        let button = statusItem.button
        button?.image = NSImage(systemSymbolName:"paperplane.fill",accessibilityDescription:"Glide")
        button?.target = self
        button?.action = #selector(statusClick)
        button?.sendAction(on:[.leftMouseUp,.rightMouseUp])
        button?.toolTip = "Glide • Right-click for settings and quit"
    }
    @objc func statusClick() {
        if NSApp.currentEvent?.type == .rightMouseUp || NSApp.currentEvent?.modifierFlags.contains(.control) == true {
            let menu = NSMenu()
            for (title,action) in [("Show or hide Glide",#selector(toggle)),(agent.busy ? "Stop Glide" : "Start listening",#selector(toggleSession)),("Settings…",#selector(settingsAction)),("Access…",#selector(accessAction))] {
                menu.addItem(withTitle:title,action:action,keyEquivalent:"").target = self
            }
            menu.addItem(.separator())
            menu.addItem(withTitle:"Quit Glide",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
            statusItem.menu = menu
            statusItem.button?.performClick(nil)
            statusItem.menu = nil
        } else { toggle() }
    }
    @objc func accessAction() { showSettings(access:true) }
    @objc func toggleSession() {
        if !agent.busy {
            if let win = settingsWindow { win.makeKeyAndOrderFront(nil); NSApp.activate(); return }
            if !bar.isVisible { showBar(focus:false) }
        }
        agent.toggleSession()
    }
    @objc func settingsAction() { showSettings(access:false) }
    @objc func toggle() {
        if let win = settingsWindow { win.makeKeyAndOrderFront(nil); NSApp.activate(); return }
        if bar.isVisible { hideBar() } else { showBar() }
    }
    func showBar(focus: Bool = true) {
        guard let screen = NSScreen.pointerScreen else { return }
        let rect = screen.visibleFrame
        bar.setFrameTopLeftPoint(NSPoint(x:round(rect.midX-255),y:rect.maxY-12))
        bar.orderFrontRegardless()
        if focus {
            bar.makeKey()
            DispatchQueue.main.async { [weak self] in
                guard let self, self.bar.isKeyWindow, !self.agent.busy else { return }
                self.agent.focus += 1
            }
        }
    }
    func hideBar() {
        agent.stop()
        bar.orderOut(nil)
    }
    func resize(_ height:CGFloat) {
        guard height > 0, abs(ceil(height)-bar.frame.height) > 0.1 else { return }
        let available = (bar.screen ?? NSScreen.pointerScreen)?.visibleFrame
        var frame = bar.frame
        let top = frame.maxY
        frame.size.height = ceil(height)
        frame.origin.y = max(available?.minY ?? -10000,top-frame.height)
        if let available { frame.origin.y = min(frame.origin.y,available.maxY-frame.height) }
        bar.setFrame(frame,display:true)
        bar.invalidateShadow()
    }
    func avoid(_ a:Action,_ frame:Observation) {
        guard let x = a.x, let y = a.y, let screen = bar.screen, screen.displayID == frame.displayID else { return }
        let points = [frame.point(x,y).appKit,frame.point(a.x2 ?? x,a.y2 ?? y).appKit]
        guard points.contains(where:bar.frame.insetBy(dx:-40,dy:-40).contains) else { return }
        let safe = screen.visibleFrame.insetBy(dx:14,dy:14)
        for top in [safe.maxY,safe.minY+bar.frame.height] {
            for left in [safe.minX,safe.maxX-bar.frame.width,safe.midX-bar.frame.width/2] {
                let candidate = CGRect(x:left,y:top-bar.frame.height,width:bar.frame.width,height:bar.frame.height)
                if !points.contains(where:candidate.insetBy(dx:-42,dy:-42).contains) {
                    bar.setFrame(candidate,display:true)
                    return
                }
            }
        }
    }
    func showSettings(access:Bool) {
        if let win = settingsWindow { win.makeKeyAndOrderFront(nil); NSApp.activate(); return }
        agent.stop()
        previousApp = NSWorkspace.shared.frontmostApplication
        bar.orderOut(nil)
        let win = NSWindow(contentRect:NSRect(x:0,y:0,width:540,height:595),styleMask:[.titled,.closable,.fullSizeContentView],backing:.buffered,defer:false)
        win.title = "Glide Settings"
        win.titleVisibility = .hidden
        win.titlebarAppearsTransparent = true
        win.appearance = NSAppearance(named:.darkAqua)
        win.backgroundColor = NSColor(Color.panel)
        win.isReleasedWhenClosed = false
        win.delegate = self
        let root = SettingsView(agent:agent,access:access) { [weak win] in win?.close() }
        win.contentView = NSHostingView(rootView:root)
        win.center()
        settingsWindow = win
        NSApp.activate()
        win.makeKeyAndOrderFront(nil)
    }
    func windowWillClose(_ notification: Notification) {
        if let win = notification.object as? NSWindow, win === settingsWindow {
            settingsWindow = nil
            if NSApp.isActive, let previousApp, previousApp.processIdentifier != getpid() { previousApp.activate() }
            previousApp = nil
            DispatchQueue.main.async { [weak self] in self?.showBar() }
        }
    }
    func applicationShouldHandleReopen(_ sender:NSApplication,hasVisibleWindows flag:Bool) -> Bool {
        if settingsWindow == nil { showBar() }
        return true
    }
    func registerShortcut() {
        if let hotKey { UnregisterEventHotKey(hotKey); self.hotKey = nil }
        shortcutLatch = ShortcutLatch()
        if handler == nil {
            var specs = [kEventHotKeyPressed,kEventHotKeyReleased].map {
                EventTypeSpec(eventClass:OSType(kEventClassKeyboard),eventKind:UInt32($0))
            }
            let result = InstallEventHandler(GetApplicationEventTarget(),{ _,event,ref in
                guard let ref, let event else { return OSStatus(eventNotHandledErr) }
                var id = EventHotKeyID()
                guard GetEventParameter(event,EventParamName(kEventParamDirectObject),EventParamType(typeEventHotKeyID),
                                        nil,MemoryLayout<EventHotKeyID>.size,nil,&id) == noErr,
                      id.signature == 0x474C4445, id.id == 1 else { return OSStatus(eventNotHandledErr) }
                let delegate = Unmanaged<AppDelegate>.fromOpaque(ref).takeUnretainedValue()
                let down = GetEventKind(event) == UInt32(kEventHotKeyPressed)
                DispatchQueue.main.async {
                    if delegate.shortcutLatch.update(pressed:down) { delegate.toggleSession() }
                }
                return noErr
            },specs.count,&specs,Unmanaged.passUnretained(self).toOpaque(),&handler)
            guard result == noErr else {
                agent.shortcutWarning = "Shortcut unavailable. Use the menu bar or microphone."
                return
            }
        }
        let hotkeyID = EventHotKeyID(signature:0x474C4445,id:1)
        let shortcut = agent.settings.shortcut
        let err = RegisterEventHotKey(UInt32(shortcut.key),UInt32(shortcut.modifiers),hotkeyID,GetApplicationEventTarget(),0,&hotKey)
        agent.shortcutWarning = err == noErr ? "" : "This shortcut is in use. Choose another or use the menu bar."
        statusItem.button?.toolTip = "Glide  •  \(err == noErr ? shortcut.rawValue + " to start or stop" : "Shortcut unavailable")  •  Right-click for settings"
    }

    func installMonitors() {
        // The global shortcut owns start/stop. Pointer and scroll input never pause a task.
        localMonitor = NSEvent.addLocalMonitorForEvents(matching:.keyDown) { [weak self] event in
            guard let self, self.bar.isVisible, self.settingsWindow == nil else { return event }
            // Some key events are delivered directly to the focused panel, skipping Carbon.
            if self.agent.settings.shortcut.matches(event), self.agent.shortcutWarning.isEmpty,
               event.cgEvent?.getIntegerValueField(.eventSourceUserData) != Desktop.eventTag {
                if !event.isARepeat { self.toggleSession() }
                return nil
            }
            if event.type == .keyDown && event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command && event.keyCode == kVK_ANSI_D {
                if !event.isARepeat { self.agent.toggleMic() }
                return nil
            }
            if self.handleEscape(event) { return nil }
            return event
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching:.keyDown) { [weak self] event in
            guard let self, self.bar.isVisible, self.agent.busy,
                  event.cgEvent?.getIntegerValueField(.eventSourceUserData) != Desktop.eventTag else { return }
            _ = self.handleEscape(event)
        }
    }
    func handleEscape(_ event:NSEvent) -> Bool {
        guard event.type == .keyDown && event.keyCode == kVK_Escape && !event.isARepeat else { return false }
        if event.timestamp - escapeAt < 1 {
            escapeAt = -2
            agent.stop()
        } else { escapeAt = event.timestamp }
        return true
    }
    func applicationWillTerminate(_ notification:Notification) {
        agent.stop()
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
    }
}

@main enum GlideMain {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
