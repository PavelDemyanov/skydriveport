#!/usr/bin/env python3
"""Offline check of the actual CG/AX observer against disposable AppKit panels.
Run on the unlocked Mac using a terminal already permitted to read AX and the
window list. No key events, voice actions, audio device changes or network.
"""
from pathlib import Path
import tempfile
import os
import subprocess as sub

os.umask(0o077)
here = Path(__file__).resolve().parent
repo = here.parents[1]
obj = repo / '.build' / 'debug'
lease = repo / 'Sources' / 'LeaseKit'
assert (obj / 'HostPolicy.o').is_file(), 'Run swift build first'
with tempfile.TemporaryDirectory(prefix='PanelProbe-') as name:
    folder = Path(name).resolve()
    app = folder / 'PanelFixture'
    observer = folder / 'Observer'

    def run(*cmd):
        sub.run(cmd, check=True, cwd=folder)

    # Narrow process discovery to the temporary executable. No installed
    # process can satisfy the exact path requirement in SP_FIXTURE.
    source = (lease / 'LeaseKit.c').read_text()
    assert source.count('strcmp(name, "Skydive")') == 1
    (folder / 'Probe.c').write_text(source.replace('strcmp(name, "Skydive")', 'strcmp(name, "PanelFixture")'))
    (folder / 'module.modulemap').write_text(
        f'module LeaseKit {{ header "{lease}/include/LeaseKit.h" export * }}\n')
    run('clang', '-O2', '-I', lease / 'include', f'-DSP_FIXTURE="{app}"', '-c', 'Probe.c', '-o', 'probe.o')
    keys = (repo / 'Sources/MacHost/SkydiveKeys.swift').read_text()
    keys = keys[:keys.index('    static let bundleID')] + """
    static var runningSkydive: NSRunningApplication? {
        NSRunningApplication(processIdentifier: sp_current().pid)
    }
    static let hasChatGPT = true
    """ + keys[keys.index('static var unlocked:'):]
    # The presentation shortcut is replaced at compile time. The fixture
    # observes the private marker only. Never invoke AXPress in this test.
    keys = keys[:keys.index('    private static func launchShortcut()')] + """
    private static func launchShortcut() -> Bool {
        guard !FileManager.default.fileExists(atPath: "show") else { return false }
        return FileManager.default.createFile(atPath: "show", contents: nil)
    }
}
"""
    assert 'CGEvent(' not in keys and '.post(' not in keys
    (folder / 'SkydiveKeys.swift').write_text(keys)
    run('swiftc', '-swift-version', '5', here / 'Window.swift', '-o', app)
    run('swiftc', '-swift-version', '5', '-I', folder, '-I', obj, here / 'main.swift',
        'SkydiveKeys.swift', obj / 'CallCore.o', obj / 'HostPolicy.o', 'probe.o', '-o', observer)
    with sub.Popen([app], cwd=folder) as fixture:
        try:
            run(observer, str(fixture.pid))
        finally:
            if fixture.poll() is None:
                fixture.terminate()
            fixture.wait(timeout=4)
