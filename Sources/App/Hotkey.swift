import AppKit
import Carbon.HIToolbox

/// 全局快捷键（Carbon RegisterEventHotKey，零依赖）
enum Hotkey {
    private static var refs: [EventHotKeyRef] = []
    private static var handlers: [UInt32: () -> Void] = [:]
    private static var handlerRef: EventHandlerRef?

    /// 注册全局热键；返回是否成功（组合冲突/按键非法时失败）
    @discardableResult
    static func install(keyCode: UInt32, flags: UInt, id: UInt32, handler: @escaping () -> Void) -> Bool {
        if handlerRef == nil {
            var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                          eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { (_, event, _) -> OSStatus in
                var hkID = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                  EventParamType(typeEventHotKeyID), nil,
                                  MemoryLayout<EventHotKeyID>.size, nil, &hkID)
                if let fn = Hotkey.handlers[hkID.id] { fn() }
                return noErr
            }, 1, &eventType, nil, &handlerRef)
        }
        let mods = carbonModifiers(flags)
        var hotKeyRef: EventHotKeyRef?
        let hkID = EventHotKeyID(signature: OSType(fourCharCode("CLPR")), id: id)
        let status = RegisterEventHotKey(keyCode, mods, hkID, GetApplicationEventTarget(), 0, &hotKeyRef)
        guard status == noErr, let ref = hotKeyRef else { return false }
        refs.append(ref)
        handlers[id] = handler
        return true
    }

    static func uninstallAll() {
        for r in refs { UnregisterEventHotKey(r) }
        refs.removeAll()
        handlers.removeAll()
    }

    /// NSEvent flags → Carbon 修饰键掩码
    static func carbonModifiers(_ f: UInt) -> UInt32 {
        var m: UInt32 = 0
        if f & NSEventModifierFlagsCommand != 0 { m |= UInt32(cmdKey) }
        if f & NSEventModifierFlagsShift != 0 { m |= UInt32(shiftKey) }
        if f & NSEventModifierFlagsControl != 0 { m |= UInt32(controlKey) }
        if f & NSEventModifierFlagsOption != 0 { m |= UInt32(optionKey) }
        return m
    }
}

private func fourCharCode(_ s: String) -> UInt32 {
    s.utf8.reduce(0) { ($0 << 8) + UInt32($1) }
}
