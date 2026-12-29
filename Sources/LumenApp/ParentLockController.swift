import AppKit
import LocalAuthentication
import LumenCore

final class ParentLockController {
    private let smoke: Bool
    var smokeAuthHandler: ((String) -> Bool)?
    var onSuspendBreakOverlay: ((Bool) -> Void)?
    private var activePanel: NSPanel?
    private var setupPanel: NSPanel?
    private var isAuthenticating = false

    init(smoke: Bool) {
        self.smoke = smoke
    }

    func authenticate(
        reason: String,
        config: ParentLockConfig,
        duringBreak: Bool = false,
        completion: @escaping (Bool) -> Void
    ) {
        guard config.isEffectivelyActive else {
            completion(true)
            return
        }
        if smoke {
            completion(smokeAuthHandler?(reason) ?? true)
            return
        }
        guard !isAuthenticating else {
            activePanel?.makeKeyAndOrderFront(nil)
            completion(false)
            return
        }

        isAuthenticating = true
        var completed = false
        let finish: (Bool) -> Void = { [weak self] approved in
            DispatchQueue.main.async {
                guard !completed else { return }
                completed = true
                if let panel = self?.activePanel {
                    panel.orderOut(nil)
                    panel.close()
                    self?.activePanel = nil
                }
                self?.onSuspendBreakOverlay?(false)
                self?.isAuthenticating = false
                completion(approved)
            }
        }

        switch config.authMethod {
        case .systemAuthOnly:
            evaluateSystemAuth(
                reason: reason,
                duringBreak: duringBreak,
                fallbackToPin: false,
                config: config,
                finish: finish
            )
        case .pinOnly:
            presentPinPrompt(
                reason: reason,
                config: config,
                duringBreak: duringBreak,
                allowSystemAuth: false,
                finish: finish
            )
        case .pinOrSystemAuth:
            if config.hasPinConfigured {
                presentPinPrompt(
                    reason: reason,
                    config: config,
                    duringBreak: duringBreak,
                    allowSystemAuth: true,
                    finish: finish
                )
            } else {
                evaluateSystemAuth(
                    reason: reason,
                    duringBreak: duringBreak,
                    fallbackToPin: false,
                    config: config,
                    finish: finish
                )
            }
        }
    }

    private func presentPinPrompt(
        reason: String,
        config: ParentLockConfig,
        duringBreak: Bool,
        allowSystemAuth: Bool,
        finish: @escaping (Bool) -> Void
    ) {
        onSuspendBreakOverlay?(false)
        if let existing = activePanel {
            existing.orderOut(nil)
            existing.close()
            activePanel = nil
        }

        let panel = ParentPinPanel(
            reason: reason,
            duringBreak: duringBreak,
            allowSystemAuth: allowSystemAuth,
            verify: { config.verifyPin($0) },
            onSystemAuth: { [weak self] in
                self?.activePanel?.orderOut(nil)
                self?.activePanel?.close()
                self?.activePanel = nil
                self?.evaluateSystemAuth(
                    reason: reason,
                    duringBreak: duringBreak,
                    fallbackToPin: true,
                    config: config,
                    finish: finish
                )
            },
            onResult: finish
        )
        activePanel = panel
        NSApp.activate(ignoringOtherApps: true)
        panel.center()
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
        panel.focusField()
    }

    private func evaluateSystemAuth(
        reason: String,
        duringBreak: Bool,
        fallbackToPin: Bool,
        config: ParentLockConfig,
        finish: @escaping (Bool) -> Void
    ) {
        if duringBreak {
            onSuspendBreakOverlay?(true)
        }
        let context = LAContext()
        var authError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &authError) else {
            DispatchQueue.main.async { [weak self] in
                self?.onSuspendBreakOverlay?(false)
                if fallbackToPin && config.hasPinConfigured {
                    self?.presentPinPrompt(
                        reason: reason,
                        config: config,
                        duringBreak: duringBreak,
                        allowSystemAuth: true,
                        finish: finish
                    )
                } else {
                    finish(false)
                }
            }
            return
        }

        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { [weak self] success, _ in
            DispatchQueue.main.async {
                if success {
                    finish(true)
                } else if fallbackToPin && config.hasPinConfigured {
                    self?.onSuspendBreakOverlay?(false)
                    self?.presentPinPrompt(
                        reason: reason,
                        config: config,
                        duringBreak: duringBreak,
                        allowSystemAuth: true,
                        finish: finish
                    )
                } else {
                    finish(false)
                }
            }
        }
    }

    func presentPinSetup(from parentWindow: NSWindow?, completion: @escaping (String?) -> Void) {
        if let existing = setupPanel {
            existing.makeKeyAndOrderFront(nil)
            completion(nil)
            return
        }
        let panel = ParentPinSetupPanel { [weak self] pin in
            self?.setupPanel = nil
            completion(pin)
        }
        setupPanel = panel
        if let parentWindow = parentWindow {
            parentWindow.beginSheet(panel) { _ in }
            panel.focusField()
        } else {
            NSApp.activate(ignoringOtherApps: true)
            panel.center()
            panel.makeKeyAndOrderFront(nil)
            panel.focusField()
        }
    }
}

private final class ParentPinPanel: NSPanel, NSTextFieldDelegate {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    private let pinField = NSSecureTextField()
    private let errorLabel = NSTextField(wrappingLabelWithString: "")
    private let verify: (String) -> Bool
    private let onSystemAuth: () -> Void
    private let onResult: (Bool) -> Void
    private var resolved = false

    init(
        reason: String,
        duringBreak: Bool,
        allowSystemAuth: Bool,
        verify: @escaping (String) -> Bool,
        onSystemAuth: @escaping () -> Void,
        onResult: @escaping (Bool) -> Void
    ) {
        self.verify = verify
        self.onSystemAuth = onSystemAuth
        self.onResult = onResult
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 186),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        title = L10n.parentAuthTitle
        isReleasedWhenClosed = false
        level = duringBreak
            ? NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()) + 1)
            : .modalPanel
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let root = NSView()
        contentView = root

        let reasonLabel = NSTextField(wrappingLabelWithString: reason)
        reasonLabel.font = .systemFont(ofSize: 13)

        pinField.placeholderString = L10n.parentPinPlaceholder
        pinField.delegate = self
        pinField.target = self
        pinField.action = #selector(submit)

        errorLabel.font = .systemFont(ofSize: 11)
        errorLabel.textColor = .systemRed
        errorLabel.isHidden = true

        let cancel = ActionButton(L10n.cancel) { [weak self] in
            self?.finish(false)
        }
        cancel.keyEquivalent = "\u{1b}"

        let confirm = ActionButton(L10n.parentAuthVerify) { [weak self] in
            self?.submit()
        }
        confirm.keyEquivalent = "\r"

        var footerViews: [NSView] = []
        if allowSystemAuth {
            let sysButton = ActionButton(L10n.parentAuthUseSystem) { [weak self] in
                guard let self = self, !self.resolved else { return }
                self.resolved = true
                self.onSystemAuth()
            }
            footerViews.append(sysButton)
        }
        footerViews.append(flexibleSpacer())
        footerViews.append(cancel)
        footerViews.append(confirm)

        let footer = stack(footerViews, axis: .horizontal, spacing: 8)
        let content = fullWidthStack([reasonLabel, pinField, errorLabel, footer], spacing: 10)
        pin(content, inside: root, horizontal: 18, vertical: 16)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func focusField() {
        makeFirstResponder(pinField)
    }

    override func cancelOperation(_ sender: Any?) {
        finish(false)
    }

    override func close() {
        if !resolved {
            resolved = true
            onResult(false)
        }
        super.close()
    }

    @objc private func submit() {
        let candidate = pinField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if verify(candidate) {
            finish(true)
        } else {
            errorLabel.stringValue = L10n.parentPinIncorrect
            errorLabel.isHidden = false
            NSSound.beep()
            pinField.stringValue = ""
            makeFirstResponder(pinField)
        }
    }

    private func finish(_ approved: Bool) {
        guard !resolved else { return }
        resolved = true
        onResult(approved)
    }
}

private final class ParentPinSetupPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    private let firstField = NSSecureTextField()
    private let confirmField = NSSecureTextField()
    private let errorLabel = NSTextField(wrappingLabelWithString: "")
    private let completion: (String?) -> Void
    private var resolved = false

    init(completion: @escaping (String?) -> Void) {
        self.completion = completion
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 340, height: 198),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        title = L10n.parentPinSetupTitle
        isReleasedWhenClosed = false

        let root = NSView()
        contentView = root

        firstField.placeholderString = L10n.parentPinEnterNew
        confirmField.placeholderString = L10n.parentPinConfirm
        confirmField.target = self
        confirmField.action = #selector(save)

        errorLabel.font = .systemFont(ofSize: 11)
        errorLabel.textColor = .systemRed
        errorLabel.isHidden = true

        let cancel = ActionButton(L10n.cancel) { [weak self] in
            self?.finish(nil)
        }
        cancel.keyEquivalent = "\u{1b}"

        let saveButton = ActionButton(L10n.save) { [weak self] in
            self?.save()
        }
        saveButton.keyEquivalent = "\r"

        let footer = stack([flexibleSpacer(), cancel, saveButton], axis: .horizontal, spacing: 8)
        let body = fullWidthStack([firstField, confirmField, errorLabel, footer], spacing: 10)
        pin(body, inside: root, horizontal: 18, vertical: 16)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    func focusField() {
        makeFirstResponder(firstField)
    }

    override func cancelOperation(_ sender: Any?) {
        finish(nil)
    }

    override func close() {
        if !resolved {
            finish(nil)
        }
        super.close()
    }

    @objc private func save() {
        let first = firstField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let second = confirmField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ParentLockConfig.isValidPinFormat(first) else {
            errorLabel.stringValue = L10n.parentPinFormatError
            errorLabel.isHidden = false
            NSSound.beep()
            makeFirstResponder(firstField)
            return
        }
        guard first == second else {
            errorLabel.stringValue = L10n.parentPinMismatch
            errorLabel.isHidden = false
            NSSound.beep()
            confirmField.stringValue = ""
            makeFirstResponder(confirmField)
            return
        }
        finish(first)
    }

    private func finish(_ pin: String?) {
        guard !resolved else { return }
        resolved = true
        if let parent = sheetParent {
            parent.endSheet(self)
        } else {
            orderOut(nil)
            close()
        }
        completion(pin)
    }
}
