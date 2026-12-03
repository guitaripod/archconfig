registerShortcut("glint-capture", "glint: capture a region", "Meta+Alt+C", function () {
    callDBus(
        "org.freedesktop.systemd1",
        "/org/freedesktop/systemd1",
        "org.freedesktop.systemd1.Manager",
        "StartUnit",
        "glint-capture.service",
        "replace"
    );
});
