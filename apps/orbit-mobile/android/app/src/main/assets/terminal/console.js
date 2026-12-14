(() => {
    "use strict";
    // xterm's DOM renderer uses these even on older Android System WebViews.
    if (!Element.prototype.replaceChildren) {
        Element.prototype.replaceChildren = function (...nodes) {
            this.textContent = "";
            this.append(...nodes);
        };
    }
    if (!window.queueMicrotask) {
        window.queueMicrotask = callback => Promise.resolve().then(callback);
    }
    const node = document.getElementById("terminal");
    const terminal = new Terminal({
        fontSize: 13, fontFamily: 'monospace', scrollback: 5000,
        cursorBlink: true, theme: { foreground: '#fff', background: '#000' },
        allowProposedApi: false, allowTransparency: false, disableStdin: true,
        linkHandler: { activate: () => {} }
    });
    const fit = new FitAddon.FitAddon();
    terminal.loadAddon(fit);
    terminal.open(node);
    if (terminal.textarea) {
        terminal.textarea.setAttribute("autocapitalize", "off");
        terminal.textarea.setAttribute("autocorrect", "off");
        terminal.textarea.setAttribute("autocomplete", "off");
        terminal.textarea.setAttribute("spellcheck", "false");
    }
    // Remote titles and working directories are untrusted input. Keep them in
    // the terminal, never in Android navigation or intents.
    function setTerminalTitle() {
        document.title = "Orbit SSH";
    }
    function hostCurrentDirectoryUpdate() {
        // Consume OSC 7, including file:// and custom schemes.
        return true;
    }
    function scrolled(position) {
        const label = position < terminal.buffer.active.baseY ? "SSH 终端，正在浏览历史记录" : "SSH 终端";
        if (terminal.textarea && terminal.textarea.getAttribute("aria-label") !== label)
            terminal.textarea.setAttribute("aria-label", label);
    }
    function rangeChanged({end}) {
        if (end >= terminal.rows - 1) scrolled(terminal.buffer.active.viewportY);
    }
    let scrollMode = false;
    let touchY = null;
    let touchCarry = 0;
    node.addEventListener("touchstart", e => {
        if (!scrollMode || e.touches.length !== 1) return;
        touchY = e.touches[0].clientY;
        touchCarry = 0;
    }, { capture: true, passive: true });
    node.addEventListener("touchmove", e => {
        if (!scrollMode || touchY === null || e.touches.length !== 1) return;
        const y = e.touches[0].clientY;
        const delta = touchY - y;
        touchY = y;
        touchCarry += delta;
        const lineHeight = 18;
        const lines = Math.trunc(touchCarry / lineHeight);
        if (lines !== 0) {
            terminal.scrollLines(lines);
            touchCarry -= lines * lineHeight;
        }
        e.preventDefault();
        e.stopPropagation();
    }, { capture: true, passive: false });
    node.addEventListener("touchend", () => { touchY = null; touchCarry = 0; }, { capture: true, passive: true });
    node.addEventListener("touchcancel", () => { touchY = null; touchCarry = 0; }, { capture: true, passive: true });

    setTerminalTitle();
    terminal.onTitleChange(setTerminalTitle);
    terminal.parser.registerOscHandler(7, hostCurrentDirectoryUpdate);
    terminal.onScroll(scrolled);
    terminal.onRender(rangeChanged);
    terminal.onData(data => OrbitShell.send(data));
    terminal.onResize(({cols, rows}) => OrbitShell.sizeChanged(cols, rows));
    if (window.ResizeObserver) new ResizeObserver(() => fit.fit()).observe(node);
    else window.addEventListener("resize", () => fit.fit());
    fit.fit();
    window.connected = enabled => {
        terminal.options.disableStdin = !enabled;
        if (enabled) terminal.focus();
        else terminal.blur();
    };
    window.focusTerminal = () => {
        if (!terminal.options.disableStdin) terminal.focus();
    };
    window.feed = base64 => {
        const bytes = Uint8Array.from(atob(base64), c => c.charCodeAt(0));
        terminal.write(bytes, () => OrbitShell.rendered());
    };
    window.sendNav = kind => {
        const app = terminal.modes.applicationCursorKeysMode;
        const map = {
            up: app ? "\x1bOA" : "\x1b[A",
            down: app ? "\x1bOB" : "\x1b[B",
            left: app ? "\x1bOD" : "\x1b[D",
            right: app ? "\x1bOC" : "\x1b[C",
            home: app ? "\x1bOH" : "\x1b[H",
            end: app ? "\x1bOF" : "\x1b[F"
        };
        const seq = map[kind];
        if (seq) OrbitShell.sendRaw(seq);
    };
    window.pasteBase64 = base64 => {
        const bytes = Uint8Array.from(atob(base64), c => c.charCodeAt(0));
        let text = new TextDecoder().decode(bytes).replace(/\r?\n/g, "\r");
        if (terminal.modes.bracketedPasteMode) {
            text = "\x1b[200~" + text + "\x1b[201~";
        }
        OrbitShell.sendRaw(text);
    };
    window.copyPayload = () => {
        const sel = terminal.getSelection();
        if (sel && sel.length > 0) {
            terminal.clearSelection();
            return { kind: "selection", text: sel };
        }
        const buf = terminal.buffer.active;
        const start = buf.viewportY;
        const lines = [];
        for (let i = 0; i < terminal.rows; i++) {
            const line = buf.getLine(start + i);
            if (line) lines.push(line.translateToString(true));
        }
        return { kind: "screen", text: lines.join("\n").trimEnd() };
    };
    window.clearTerminal = () => {
        terminal.clear();
    };
    window.setScrollMode = enabled => {
        scrollMode = !!enabled;
    };
    OrbitShell.sizeChanged(terminal.cols, terminal.rows);
    OrbitShell.ready();
})();
