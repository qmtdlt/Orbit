(() => {
    "use strict";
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
        if (terminal.textarea?.getAttribute("aria-label") !== label)
            terminal.textarea?.setAttribute("aria-label", label);
    }
    function rangeChanged({end}) {
        if (end >= terminal.rows - 1) scrolled(terminal.buffer.active.viewportY);
    }
    setTerminalTitle();
    terminal.onTitleChange(setTerminalTitle);
    terminal.parser.registerOscHandler(7, hostCurrentDirectoryUpdate);
    terminal.onScroll(scrolled);
    terminal.onRender(rangeChanged);
    terminal.onData(data => OrbitShell.send(data));
    terminal.onResize(({cols, rows}) => OrbitShell.sizeChanged(cols, rows));
    new ResizeObserver(() => fit.fit()).observe(node);
    fit.fit();
    window.connected = enabled => {
        terminal.options.disableStdin = !enabled;
        if (enabled) terminal.focus();
        else terminal.blur();
    };
    window.feed = base64 => {
        const bytes = Uint8Array.from(atob(base64), c => c.charCodeAt(0));
        terminal.write(bytes, () => OrbitShell.rendered());
    };
    OrbitShell.sizeChanged(terminal.cols, terminal.rows);
    OrbitShell.ready();
})();
