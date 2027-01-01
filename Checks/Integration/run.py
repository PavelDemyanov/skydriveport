#!/usr/bin/env python3
"""Build a closed simulator fixture. Never install on a real device or use a real desktop.
Run after swift build. Arguments: booted simulator UUID, private build directory,
optional WSS URL. For WSS provide the relay token only on standard input.
"""
from pathlib import Path
import sys, os, time, subprocess as sub, shutil, tempfile, socket, re, json
os.umask(0o077)
here=Path(__file__).resolve().parent
root=here.parents[1]
sim=sys.argv[1]
reading='--reading' in sys.argv
handoff='--handoff' in sys.argv
assert not handoff or reading
burst='--burst' in sys.argv
assert not burst or reading
navigation='--navigation' in sys.argv
drag='--drag' in sys.argv
drag_ui='--drag-ui' in sys.argv
menus='--menus' in sys.argv or drag_ui
fields='--fields' in sys.argv
keyboard='--keyboard' in sys.argv or fields
endurance='--endurance' in sys.argv
codes='--codes' in sys.argv
fallback='--codes-qr' in sys.argv
assert not fallback or codes
duo='--duo' in sys.argv or '--duo-live' in sys.argv or '--duo-keys' in sys.argv
display=os.environ.get('SKYPORT_SIM_DISPLAY','')
assert not display or re.fullmatch('[0-9]+',display)
snap_args=['--display='+display] if display else []
private_set=os.environ.get('SKYPORT_SIM_SET','')
sim_command=['xcrun','simctl']+(['--set',private_set] if private_set else [])
assert re.fullmatch('[A-F0-9-]{36}',sim)
folder=Path(sys.argv[2]).resolve()
folder.mkdir(mode=0o700,parents=True,exist_ok=True)
assert folder.stat().st_uid==os.getuid() and folder.stat().st_mode & 0o077 == 0
run=Path(tempfile.mkdtemp(prefix='fixture.',dir=folder))
address=sys.argv[3] if len(sys.argv)>3 else 'local'
loopback=bool(re.fullmatch(r'ws://127\.0\.0\.1:[0-9]{1,5}/skyport/v2/meet',address))
assert address=='local' or address.startswith('wss://') or loopback
log=open(run/'build.log','w')
def cmd(*args,**kwargs):
    r=sub.run(args,stdout=log,stderr=sub.STDOUT,**kwargs)
    if r.returncode:
        log.flush()
        print('\n'.join(line[:300] for line in (run/'build.log').read_text(errors='replace').splitlines() if 'error:' in line)[:1300])
        raise SystemExit('Build failed '+str(run))
def simctl(*args):
    return sub.check_output([*sim_command,*args],text=True).strip()
def swap(s,old,new):
    assert s.count(old)==1,old
    return s.replace(old,new)
# The width of a large single-screen phone can exceed that of a closed
# Duo. Only a dual-screen simulator can address the inner display (3).
devices=json.loads(simctl('list','devices','booted','--json'))['devices']
target=[d for group in devices.values() for d in group if d['udid']==sim]
assert len(target)==1, 'Expected one booted test simulator'
foldable=target[0].get('deviceTypeIdentifier','').endswith('.iPhone-Duo')
def screenshot(name, number=None):
    args=snap_args if not foldable or number is None else ['--display='+number]
    cmd(*sim_command,'io',sim,'screenshot',*args,run/(name+'.png'),timeout=12)
    cmd('sips','-Z','780',run/(name+'.png'),'--out',run/(name+'-small.png'))
print('Test artifacts',run,flush=True)
sock=socket.socket()
sock.bind(('127.0.0.1',0))
port=sock.getsockname()[1]
assert port != 47918
objects=(root/'.build/debug').resolve()
assert (objects/'CallCore.o').exists()
host=run/'Host'
bin=host/'Fixture.app/Contents/MacOS'
helpers=bin.parent/'Helpers'
bin.mkdir(parents=True)
helpers.mkdir()
target=helpers/'Skydive'
args=['clang','-O2','-Wall','-arch','arm64','-mmacosx-version-min=26.0']
inc=root/'Sources/LeaseKit/include'
cmd(*args,here.parent/'stub.c','-o',target)
cmd(*args,'-DSP_FIXTURE="'+str(target)+'"','-I',inc,root/'Sources/LeaseKit/LeaseKit.c','-c','-o',host/'test.o')
cmd(*args,'-I',inc,root/'Sources/Keeper/main.c',host/'test.o','-o',helpers/'SkyPortKeeper')
(host/'module.modulemap').write_text('module LeaseKit { header "'+str(inc/'LeaseKit.h')+'" export * }\n')
for name in ['Call','CallServer','SessionKeeper','VideoEncoder','RelayLink']:
    s=(root/'Sources/MacHost'/(name+'.swift')).read_text()
    if name=='CallServer':
        # The fixture has neither a real screen nor keyboard APIs.
        if reading:
            marker='self.lease.record(self.sequence,at:now)'
            s=swap(s,marker,marker+r'''
                    event("fixture detail frame=\(self.sequence) display=\(self.selected) added=\(p.focus?.bytes.count ?? 0) bytes=\(p.focus?.cost ?? 0) present=\(p.focus?.present == true) base=\(bytes) side=\(plan?.tier.longestSide ?? 0)")''')
            s=swap(s,'call.send(reset)',r'''event("fixture preview reset")
        call.send(reset)''')
            s=swap(s,'encoder?.prioritize(hint)',r'''encoder?.prioritize(hint)
                event("fixture view \(hint.display) width=\(Int(hint.rect.width*128))")''')
        if '--stress' in sys.argv:
            marker='self.lease.record(self.sequence,at:now)'
            s=swap(s,marker,marker+r'''
                    if let plan, packet.isKeyframe {
                        event("synthetic IDR max=\(plan.tiny ? 192 : plan.tier.longestSide) bytes=\(bytes) QP=\(plan.minimumQP)")
                    }''')
        s=swap(s,'CGPreflightScreenCaptureAccess()','FixturePrivacy.screen')
        # Reproduce the screenshot with a dormant *existing* signed fixture
        # at the third preview. activate() alone cannot reopen this window.
        s=swap(s,'self.initialOwner = sp_current()','if self.phase == .preview && SkydiveKeys.tasks.count == 1 { _ = SkydiveKeys.open() }\n                self.initialOwner = sp_current()')
        s=swap(s,'AXIsProcessTrusted()', 'FixturePrivacy.canReadPanel')
        assert s.count('CGPreflightPostEventAccess()')==2
        s=s.replace('CGPreflightPostEventAccess()','FixturePrivacy.keyboard')
        s=swap(s,'NWEndpoint.Port(rawValue: SkyPort.port)!',str(port))
        s=swap(s,'let p = CallLink.tcpParameters()','let p = CallLink.tcpParameters()\n            p.requiredInterfaceType = .loopback')
    (host/(name+'.swift')).write_text(s)
shutil.copy(here/'FakeMac.swift',host)
shutil.copy(here.parent/'Video/Sample.swift',host)
shutil.copy(here/'Server.swift',host/'main.swift')
(host/'NoRealDevices.swift').write_text('enum FixturePrivacy { static let screen=true; static let keyboard=true; static var canReadPanel: Bool { SkydiveKeys.tasks.count < 9 } }\n')
(host/'module.modulemap').write_text((host/'module.modulemap').read_text() +
    'module CodeProvider { header "'+str(root/'Sources/CodeProvider/include/CodeProvider.h')+'" export * }\n')
cmd('swiftc','-target','arm64-apple-macosx26.0','-I',objects,'-I',host,'-swift-version','5',*host.glob('*.swift'),
    objects/'CallCore.o',objects/'HostPolicy.o',objects/'PairKit.o',objects/'CodeProvider.o',
    objects/'CCryptoBoringSSL.o','-lc++',host/'test.o','-o',bin/'Fixture')
project=run/'iOS/PhoneCall.xcodeproj'
shutil.copytree(root/'iOS',project.parent,ignore=shutil.ignore_patterns('xcuserdata','*.xcuserstate','CallAudioIO.swift'))
pbx=project/'project.pbxproj'
pbx.write_text(swap(pbx.read_text(),'relativePath = ..;','relativePath = "'+str(root)+'";'))
app=project.parent/'PhoneCall'
shutil.copy(here/'TestMic.swift',app)
model=app/'CallModel.swift'
s=swap(model.read_text(),'try Access.store(credential)','try TestVault.receive(credential)')
for method in ('stage','commitStaged','discardStaged'):
    s=swap(s,'Access.'+method+'(', 'TestVault.'+method+'(')
s=swap(s,'port:SkyPort.port','port:'+str(port))
# Never address a real LAN invitation, even if an owner is pairing at the same time.
disc=app/'PairDiscovery.swift'
disc.write_text(swap(disc.read_text(), 'matches[tag] = result.endpoint', '''
                    let path = FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0].appendingPathComponent("test.service")
                    guard let only = try? String(contentsOf:path,encoding:.utf8), tag.name == only else { continue }
                    matches[tag] = result.endpoint'''))
s=swap(s,'private var authentication: BiometricAttempt?', 'private var authentication: FixtureBiometricAttempt?')
s=swap(s,'let attempt = BiometricAttempt()', 'let attempt = FixtureBiometricAttempt()')
s=swap(s,'self?.shown(id) }','self?.shown(id) }\n        Task { [weak self] in await self?.exercise() }')
if loopback:
    s=swap(s,'|| credential.relay != nil','|| credential.fixtureRelay != nil')
if '--metered' in sys.argv or '--waiting' in sys.argv:
    assert loopback and reading
    conn=app/'CallConnection.swift'
    network=conn.read_text()
    if '--metered' in sys.argv:
        network=swap(network,'return path.isExpensive || path.isConstrained || path.usesInterfaceType(.cellular)','return true')
    if '--waiting' in sys.argv:
        network=swap(network,'        link.start(queue: queue)', '''        if link.kind == .relay {
            queue.async { self.networkState(.waiting(.posix(.ENETDOWN))) }
        }
        link.start(queue: queue)''')
    conn.write_text(network)
if burst:
    # Simulate the last part of a pinch arriving in the same TCP read.
    # The visible-only receiver below must ultimately see the final hint.
    s=swap(s,'transport?.send(hint.packet)',r'''if hint.rect.width < 0.96,
                   let earlier = DetailWindow(display:desktop.selected,visible:CGRect(x:0,y:0,width:1,height:1)) {
                    transport?.send(earlier.packet)
                }
                transport?.send(hint.packet)''')
# Feed geometry from the real view to an isolated observer. No release
# binary contains the observer, scenarios, test transport or test identities.
s=swap(s,'    let picture = PictureView()', '    var qaLayout: RoomLayout?\n    let picture = PictureView()')
room=app/'ControlRoom.swift'
video=app/'VideoDisplay.swift'
video.write_text(video.read_text()+'\n'+(here/'Contacts.inc').read_text())
s=swap(s,'    var qaLayout: RoomLayout?', '    var qaLayout: RoomLayout?\n    var qaTop = false\n    @Published var qaTools = false\n    @Published var qaTucked = false\n    @Published var qaToolbarTop = false')
if navigation or duo:
    room.write_text(swap(room.read_text(),'.onChange(of: model.deck)', '''.onChange(of: dockAtTop, initial:true) { _, value in model.qaTop = value }
        .onChange(of: model.qaTools) { _, value in showingTools = value }
        .onChange(of: model.qaTucked) { _, value in tucked = value }
        .onChange(of: model.qaToolbarTop) { _, value in if dockAtTop != value { dock.moveManually() } }
        .onChange(of: model.deck)'''))
# This observer is present only in the simulator test and contains no text.
native = app/'NativeKeys.swift'
native.write_text(swap(native.read_text(),'private var entry: KeyboardEntry','private(set) var entry: KeyboardEntry'))
# Let the field test deliver the first actual reply and tap a key in the same
# main-thread turn, before SwiftUI has updated the native responder.
s=swap(s,'    private var nextFocusCheck: Double = 0','    private var nextFocusCheck: Double = 0\n    private var heldAnswer: KeyboardAnswer?\n    private var awaitingFirst = '+('true' if fields else 'false'))
s=swap(s,'            receiveFocus(answer)','            if awaitingFirst { heldAnswer = answer } else { receiveFocus(answer) }')
if navigation:
    shelf = app/'KeyboardShelf.swift'
    shelf.write_text(swap(shelf.read_text(),'@State private var choosing = false','@State private var choosing = true'))
if duo or keyboard or navigation:
    s=swap(s, '        active = phase == .active', r'''        logCheck("SCENE \(phase), phase \(self.phase)")
        active = phase == .active''')
    room.write_text(swap(room.read_text(),'.onChange(of: layout) { _, _ in model.viewportChanged() }',
        '.onChange(of: layout) { _, _ in model.viewportChanged() }.onChange(of: layout, initial: true) { _, new in model.qaLayout = new }'))
model.write_text(s+'\n'+(here/'Scenario.swift').read_text()+'\n'+(here/'Duo.swift').read_text()+'\n'+(here/'Navigation.swift').read_text()+'\n'+(here/'Drag.swift').read_text()+'\n'+(here/'Keyboard.swift').read_text()+'\n'+(here/'CodePairing.swift').read_text())
bundle='org.skydriveport.simfixture'
derived=folder/'DerivedData'
cmd('xcodebuild','-project',project,'-scheme','PhoneCall','-configuration','Debug','-destination','generic/platform=iOS Simulator','ARCHS=arm64',
    '-derivedDataPath',derived,'CODE_SIGNING_ALLOWED=NO','PRODUCT_BUNDLE_IDENTIFIER='+bundle,'build')
cmd(*sim_command,'install',sim,derived/'Build/Products/Debug-iphonesimulator/PhoneCall.app')
doc=Path(simctl('get_app_container',sim,bundle,'data'))/'Documents'
assert sim in str(doc)
result=doc/'results.txt'
result.write_text('')
qr=doc/'test.qr'
if qr.is_file():qr.unlink()
sock.close()
stream=open(run/'mac.log','w')
client=sub.Popen([bin/'Fixture',qr,address],stdin=sub.PIPE,stdout=stream,stderr=stream,
                 env={**os.environ,'SKYPORT_FIXTURE_MOTION':'1' if '--cell' in sys.argv else '0','SKYPORT_FIXTURE_READING':'1' if reading else '0','SKYPORT_FIXTURE_FIELD':'1' if fields else '0', 'SKYPORT_FIXTURE_DENSE': '1' if '--stress' in sys.argv else '0'})
try:
    if address!='local':
        line=sys.stdin.buffer.readline(256)
        assert len(line.strip())>=16
        client.stdin.write(line.strip()+b'\n')
        del line
    client.stdin.close()
    begin=time.monotonic()
    while not qr.exists() and time.monotonic()-begin<6 and client.poll()==None: time.sleep(.1)
    assert qr.exists(), 'Fixture not ready'
    simctl('launch','--terminate-running-process',sim,bundle,'-AppleLanguages','(ru)','-AppleLocale','ru_RU',*[option for option in ('--trickle','--zoom','--cell','--blackout','--handoff','--long','--discover','--stress','--duo','--duo-live','--duo-keys','--keyboard','--fields','--codes','--codes-qr','--endurance','--reading','--navigation','--drag','--menus','--drag-ui') if option in sys.argv])
    prev=''
    snaps=set()
    menu_test=False
    while time.monotonic()-begin<(355 if endurance or '--trickle' in sys.argv else 300) and client.poll()==None:
        time.sleep(.12)
        value=result.read_text()
        if value!=prev:
            print(value[len(prev):],end='',flush=True)
            prev=value
            if handoff and 'HOLD phone downlink' in value:
                (folder/'pause-link').touch()
            if menus:
                if not menu_test and 'PASS ready for interaction' in value:
                    menu_test=True
                    cmd('/bin/bash',here.parent/'Trackpad/test.sh',sim,'--drag-ui' if drag_ui else '--menus')
                if 'SUCCESS' in value or 'FAILURE' in value:break
                continue
            if duo or keyboard or codes or endurance or navigation or drag or reading:
                for name,number in re.findall(r'^SNAP ([a-z-]+) ([13]) ',value,re.M):
                    if name in snaps:continue
                    snaps.add(name)
                    screenshot(name,number)
                if 'SUCCESS' in value or 'FAILURE' in value:break
                continue
            for key,tag in [('PASS one-time','paired'),('PASS landscape','wide'),('PASS immersive portrait','full-portrait'),('PASS immersive landscape','full-wide'),('PASS immersive live','full-live'),('PASS idle warning','idle'),('PASS preview 2','preview'),('PASS right click at retained cursor remote preview','cursor'),('PASS missing panel','hidden'),('PASS unknown mode blocked','unreadable'),('PASS route loss revokes','missing-input'),('PASS screen switch','live'),('PASS manual text switch','typing'),('PASS weekly usage pause','paused'),('PASS wide pause panel','pause-wide'),('PASS Mac acknowledged','checking'),('PASS ignored Continue','retained'),('PASS Mac confirms','signal'),('SUCCESS','receipt')]:
                if key in value and key not in snaps:
                    snaps.add(key)
                    time.sleep(1.0 if tag=='pause-wide' else .25)
                    screenshot(tag)
            if 'SUCCESS' in value or 'FAILURE' in value:break
    print((run/'mac.log').read_text(errors='replace')[:2400])
    assert 'SUCCESS' in prev
    maclog = (run/'mac.log').read_text(errors='replace')
    if reading:
        assert 'SUCCESS Reading' in prev and 'phase live' not in maclog
        if '--blackout' in sys.argv:
            assert handoff and 'PASS long interruption ended' in prev
            assert 'phase idle' in maclog and maclog.count('fixture pad move') == 18
            assert maclog.count('fixture primary click') == 1 and 'fixture pad left' not in maclog
            print('PASS hard outage closed desktop, no duplicate clicks or voice',flush=True)
            sys.exit(0)
        if handoff:
            assert 'PASS same connection resumed' in prev and maclog.count('fixture pad move') == 19
            assert 'fixture pad left' not in maclog and 'fixture pad right' not in maclog
        if '--trickle' in sys.argv and not handoff and '--drop' not in sys.argv and '--cell' not in sys.argv:
            assert 'fixture preview reset' not in maclog, 'steady slow link reset the viewport'
            print('PASS no repeated transfer on a steady narrow link',flush=True)
        if '--cell' in sys.argv:
            assert maclog.count('fixture pad move') >= 40 and 'fixture pad left' not in maclog
        if '--metered' in sys.argv:
            assert max(map(int,re.findall(r'base=\d+ side=(\d+)',maclog))) <= 1120
        assert 'fixture unexpected' not in maclog and maclog.count('fixture primary click') == 1
        rows=re.findall(r'fixture detail frame=\d+ display=(\d+) added=(\d+) bytes=(\d+)',maclog)
        for screen in ['101','102']:
            assert any(a==screen and int(b)>0 and 0<int(c)<=8192 for a,b,c in rows)
        widths=[int(n) for n in re.findall(r'fixture view 101 width=(\d+)',maclog)]
        assert widths and widths[-1] < 125, ('stale viewport after zoom', widths)
        assert snaps=={'reading','reading-other'} | ({'reading-final'} if '--long' in sys.argv else set())
        print('PASS viewport, zoom, displayed detail, click, display switch, preview only',flush=True)
        sys.exit(0)
    if drag_ui:
        assert menu_test and 'SUCCESS Interactive' in prev and 'phase live' not in maclog
        for stale in ['fixture input','fixture unexpected','fixture primary','fixture secondary','fixture pad left','fixture pad right','fixture targeted wheel']:
            assert stale not in maclog, stale
        assert 'fixture pad move' in maclog and maclog.count('fixture grab target')==1
        edges=re.findall(r'fixture grab (down|up) display=(\d+) x=(-?\d+) y=(-?\d+)',maclog)
        assert [x[0] for x in edges]==['down','up']*3 and all(x[1]=='101' for x in edges),edges
        (a,b,c,d,e,f)=[(int(x),int(y)) for _,_,x,y in edges]
        assert a==(960,600) and b[0]>a[0]+70 and b[1]>a[1]+50,edges
        assert c[0]<b[0] and c[1]<b[1] and d[0]<c[0]-70 and d[1]<c[1]-45,edges
        assert f[0]>e[0]+90 and f[1]>e[1]+55 and maclog.count('fixture hold')>=2,edges
        print('PASS 3 physical gestures in the simulator reached the fixture at zoom, 0 stray clicks',flush=True)
        sys.exit(0)
    if menus:
        assert menu_test and 'SUCCESS Interactive' in prev and 'phase live' not in maclog
        assert 'fixture input' not in maclog and 'fixture unexpected input' not in maclog
        assert 'fixture primary' not in maclog and 'fixture secondary' not in maclog and 'fixture pad' not in maclog
        results=(run/'build.log').read_text(errors='replace')
        assert 'Executed 1 test, with 0 failures' in results
        assert results.count('remained scrolled under continuous video') == 2
        assert 'OBSERVED direct fit on live video' in results and 'OBSERVED tucked restore' in results
        print('PASS both menus completed without remote input or voice session',flush=True)
        sys.exit(0)
    if drag:
        assert 'SUCCESS Drag' in prev and 'phase live' not in maclog
        assert 'fixture input' not in maclog and 'fixture unexpected' not in maclog
        assert 'fixture primary' not in maclog and 'fixture secondary' not in maclog and 'fixture pad' not in maclog
        assert maclog.count('fixture hold')>=3
        edges=re.findall(r'fixture grab (down|up) display=(\d+) x=(-?\d+) y=(-?\d+)',maclog)
        expected=[('down',101,960,600),('up',101,1320,600),
                  ('down',101,960,600),('up',101,720,720),
                  ('down',101,960,600),('up',101,960,600),
                  ('down',101,960,600),('up',101,960,600),
                  ('down',102,-960,600),('up',102,-1200,720),
                  ('down',102,-960,600),('up',102,-960,600)]
        assert len(edges)==len(expected),edges
        for (a,b,c,d),(e,f,g,h) in zip(edges,expected):
            assert (a,int(b))==(e,f) and abs(int(c)-g)<=2 and abs(int(d)-h)<=2,(edges,expected)
        print('PASS 6 balanced drag sequences, 3 drops, 3 returns, two displays, no stray clicks',flush=True)
        sys.exit(0)
    if navigation:
        assert 'SUCCESS Navigation' in prev
        assert maclog.count('fixture pad move') == 3
        assert 'fixture unexpected input' not in maclog and 'phase live' not in maclog
        expected = [(str(i),'101') for i in range(10,14)]
        assert re.findall(r'fixture input match (\d+) screen=(\d+)',maclog) == expected
        assert 'fixture primary' not in maclog and 'fixture pad left' not in maclog and 'fixture pad right' not in maclog
        for name,x in [('secondary click',1152),('targeted wheel',960)]:
            found = re.findall(r'fixture '+name+r' display=(\d+) x=(-?\d+) y=(-?\d+)',maclog)
            assert len(found)==1 and found[0][0]=='101', found
            assert abs(int(found[0][1])-x)<=2 and abs(int(found[0][2])-600)<=2, found
        assert len(snaps)==7
        print('PASS anchored right click and wheel, normal wheel, 2 displays, 2 Spaces, 0 stray clicks',flush=True)
        sys.exit(0)
    if endurance:
        assert 'SUCCESS Unlimited Desktop' in prev
        assert maclog.count('fixture pad move') == 1
        assert 'fixture input' not in maclog and 'phase live' not in maclog
        print('PASS 307s uninterrupted desktop and one authenticated move, no renewal',flush=True)
        sys.exit(0)
    if codes:
        assert 'SUCCESS Code Pairing' in prev
        assert maclog.count('enrolled true') == 1
        expected_slots = ['4','3','2','1','0'] if fallback else ['4','3','2']
        assert re.findall('test code slots ([0-9])',maclog) == expected_slots
        assert 'fixture primary click' not in maclog and 'fixture pad ' not in maclog
        print('PASS one protected enrollment, unconfirmed attempts preserved previous access',flush=True)
        sys.exit(0)
    if fields:
        assert 'SUCCESS Fields' in prev and 'phase live' not in maclog
        assert 'fixture unexpected input' not in maclog and 'fixture pad' not in maclog
        assert re.findall(r'fixture field accepted (\d+)',maclog) == ['0','1','2','3','7','8']
        assert maclog.count('fixture rejected changed responder') == 1
        assert maclog.count('fixture late protection') == 1
        assert maclog.count('fixture chose ordinary field') == 1 and 'fixture local field observed' in maclog
        assert len(snaps)==4, snaps
        print('PASS manual keys, ordinary recovery, denied focus, no duplicates or local-only events',flush=True)
        sys.exit(0)
    if keyboard:
        expected = [(str(i),'101' if i < 8 else '102') for i in range(10)]
        assert re.findall(r'fixture input match (\d+) screen=(\d+)',maclog)==expected
        assert 'fixture unexpected input' not in maclog
        assert 'fixture primary click' not in maclog and 'fixture pad ' not in maclog
        assert len(snaps)==8, snaps
        print('PASS ten expected keyboard inputs in order and zero unintended actions',flush=True)
        sys.exit(0)
    if duo:
        expect = 30 if '--duo-keys' in sys.argv else 12
        assert len(snaps)==expect, snaps
        assert 'fixture secondary' not in maclog
        assert 'fixture primary click' not in maclog and 'fixture pad ' not in maclog
        print(f'PASS {expect} views and no unintended remote clicks',flush=True)
        sys.exit(0)
    manual = int('--stress' in sys.argv)
    assert maclog.count('fixture Continue delivered') == 1-manual, 'Unexpected automatic or duplicate confirmation'
    assert maclog.count('fixture manual Continue') == manual
    clicks = re.findall(r'fixture primary click display=(\d+) x=(-?\d+) y=(-?\d+)',maclog)
    assert len(clicks) == 4+manual, clicks
    for i in [0,2,3]+([4] if manual else []):
        screen,x,y = map(int,clicks[i])
        assert screen == (102 if i==3 else 101) and abs(x-(-960 if i==3 else 960)) < 8 and abs(y-600)<8, clicks
    print('PASS mapped clicks on both displays, no duplicates',flush=True)
    actions = re.findall(r'fixture pad (\w+) display=(\d+) x=(-?\d+) y=(-?\d+)',maclog)
    # The preceding direct clicks are floored to display pixels after
    # magnification. Require the exact delta from those real starting points.
    expected = []
    for index,(screen,x,y) in enumerate([clicks[1],('101','960','600'),clicks[3]]):
        endx,endy = int(x)+240,int(y)-120
        expected.extend((kind,screen,str(endx),str(endy)) for kind in ['move','left','right'])
        if index == 1:
            expected.extend(('move',screen,str(endx+(15 if j%2==0 else 0)),str(endy)) for j in range(36))
    assert actions == expected, actions
    print('PASS relative motion and both buttons on both displays, no duplicates',flush=True)
    assert maclog.count('fixture Continue ignored') == int('--long' in sys.argv), 'Ignored action was repeated'
    assert maclog.count('fixture pressed Start Voice') == 2, 'Expected one manual and one post-resume voice start'
    assert maclog.count('fixture pressed Stop Voice') == 1, 'Wrong direction or duplicate action'
    assert maclog.count('fixture show panel once') == 1, 'Duplicate or missing panel action'
    assert 'FAIL microphone reached' not in maclog
    print('PASS no speech to hidden, unknown or paused sink',flush=True)
finally:
    for f in (qr,qr.with_suffix('.code'),qr.with_suffix('.service')):
        if f.is_file(): f.unlink()
    sub.run([*sim_command,'terminate',sim,bundle],stdout=sub.DEVNULL,stderr=sub.DEVNULL)
    if client.poll()==None:
        client.terminate()
        try: client.wait(timeout=3)
        except sub.TimeoutExpired: client.kill();client.wait()
