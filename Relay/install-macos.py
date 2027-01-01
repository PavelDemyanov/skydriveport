#!/usr/bin/env python3
"""Install from an unpacked, private SkyPortRelay directory, with npm dependencies in place."""
from pathlib import Path
import os, plistlib, subprocess, sys, shutil, re, secrets, ipaddress
os.umask(0o077)
base=Path(__file__).resolve().parent
os.chdir(base)
assert len(sys.argv)==4, 'install-macos.py <name> <LAN address> <absolute path to node>'
name=sys.argv[1]
assert re.fullmatch('[a-z0-9.-]{3,88}',name)
bind=str(ipaddress.IPv4Address(sys.argv[2]))
assert ipaddress.IPv4Address(bind).is_private
node=str(Path(sys.argv[3]).expanduser().resolve(strict=True))
label='org.skydriveport.relay'
dest=Path.home()/'Library/LaunchAgents'/(label+'.plist')
dest.parent.mkdir(exist_ok=True,parents=True)
private=base/'private'
private.mkdir(mode=0o700,exist_ok=True)
if not (private/'token').exists():
    (private/'token').write_text(secrets.token_hex(32)+'\n')
if not (private/'key.pem').exists():
    openssl='/opt/homebrew/opt/openssl@3/bin/openssl'
    subprocess.run([openssl,'req','-x509','-newkey','rsa:2048','-sha256','-nodes','-days','730',
        '-subj','/CN='+name,'-addext','subjectAltName=DNS:'+name+',IP:'+bind,
        '-keyout','private/key.pem','-out','private/cert.pem'],check=True,stderr=subprocess.DEVNULL)
agent={'Label':label,'ProgramArguments':[node,str(base/'src/main.ts')],'WorkingDirectory':str(base),
      'EnvironmentVariables':{'PORT':'47921','BIND_ADDRESS':bind,'SKYPORT_TLS':'1'},
      'RunAtLoad':True,'KeepAlive':True,'ThrottleInterval':8,'ProcessType':'Background'}
if dest.exists() and plistlib.loads(dest.read_bytes())['WorkingDirectory']!=str(base):
    raise SystemExit('Existing service in a different location')
subprocess.run([node,'--check','src/main.ts'],check=True)
domain='gui/'+str(os.getuid())
if dest.exists(): subprocess.run(['launchctl','bootout',domain+'/'+label],stderr=subprocess.DEVNULL)
dest.write_bytes(plistlib.dumps(agent))
subprocess.run(['launchctl','bootstrap',domain,str(dest)],check=True)
