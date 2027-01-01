#!/usr/bin/env python3
"""Integration checks with a throwaway dummy named Skydive. Never target the installed app."""
from pathlib import Path
import tempfile, subprocess, time, os, select, signal

root=Path(__file__).resolve().parents[1]
def run(*a): subprocess.run(a,check=True)
with tempfile.TemporaryDirectory() as tmp:
    path=Path(tmp).resolve()
    app=path/'Skydive'
    keeper=path/'Keeper'
    run('clang','-Wall','-O2',root/'Checks/stub.c','-o',app)
    run('clang','-Wall','-O2',f'-DSP_FIXTURE="{app}"','-I',root/'Sources/LeaseKit/include',
        root/'Sources/LeaseKit/LeaseKit.c',root/'Sources/Keeper/main.c','-o',keeper)
    def start(limit=20):
        w=subprocess.Popen([keeper,str(limit),'0','0'],stdin=subprocess.PIPE,stdout=subprocess.PIPE,bufsize=0)
        assert select.select([w.stdout],[],[],4)[0] and w.stdout.read(1)==b'A',w.poll()
        return w
    def exercise(mode,force=False):
        w=start(1 if mode=='cap' else 20)
        w.stdin.write(b'O')
        if mode=='late': w.stdin.close()
        p=subprocess.Popen([app,'ignore'] if force else [app])
        try:
            time.sleep(.28)
            if mode != 'late': assert p.poll() is None
            before=time.monotonic()
            if mode=='stop': w.stdin.write(b'S')
            elif mode=='crash': w.stdin.close()
            elif mode=='cap':
                for _ in range(7):
                    if w.poll()!=None: break
                    try: w.stdin.write(b'R')
                    except BrokenPipeError: break
                    time.sleep(.15)
            elif mode=='renew':
                for _ in range(8):
                    time.sleep(.45)
                    w.stdin.write(b'R')
                assert p.poll() is None
                w.stdin.write(b'S')
            process_code=p.wait(timeout=6)
            code=w.wait(timeout=6)
            sec=time.monotonic()-before
            assert code==(1 if force else 0),(mode,code)
            assert p.wait(timeout=1)==(-signal.SIGKILL if force else -signal.SIGTERM)
            if mode=='expiry': assert 2.5<sec<3.6
            print(f'PASS {mode}, forced={force}, {sec:.2f}s')
        finally:
            if p.poll() is None: p.kill()
            p.wait()
            if w.poll() is None: w.kill()
            w.wait()
    w=start()
    w.stdin.close()
    assert w.wait(timeout=3)==4
    p=subprocess.Popen([app])
    time.sleep(.2)
    try:
        bad=subprocess.run([keeper,'1','0','0'],input=b'O',timeout=4)
        assert bad.returncode==4 and p.poll() is None
        print('PASS already running, unrelated process preserved')
    finally:
        p.kill();p.wait()
    # Transferring an already running fixture must require the exact birth stamp
    # and an explicit arm byte. No search outside the private test path is trusted.
    read=path/'read.c'
    read.write_text('#include "LeaseKit.h"\n#include <stdio.h>\nint main(void){SPIdentity i=sp_current(); printf("%d %llu",i.pid,(unsigned long long)i.birth);}\n')
    run('clang','-O2',f'-DSP_FIXTURE="{app}"','-I',root/'Sources/LeaseKit/include',
        root/'Sources/LeaseKit/LeaseKit.c',read,'-o',path/'identity')
    p=subprocess.Popen([app])
    try:
        time.sleep(.2)
        pid,birth=subprocess.check_output([path/'identity'],text=True).split()
        assert p.pid==int(pid)
        wrong=subprocess.run([keeper,'20',pid,str(int(birth)+1)],input=b'O',timeout=4)
        assert wrong.returncode==4 and p.poll() is None
        print('PASS wrong process birth rejected')
        unarmed=subprocess.run([keeper,'20',pid,birth],input=b'',stdout=subprocess.PIPE,timeout=4)
        assert unarmed.returncode==4 and unarmed.stdout==b'A' and p.poll() is None
        print('PASS handoff cancelled before arm, owner preserved')
        existing=subprocess.run([keeper,'20',pid,birth],input=b'ORS',stdout=subprocess.PIPE,timeout=4)
        observed=p.poll()
        assert existing.returncode==0 and existing.stdout==b'A' and p.wait(timeout=2)==-signal.SIGTERM,(existing.returncode,existing.stdout,observed)
        print('PASS explicit handoff and confirmed exit')
    finally:
        if p.poll() is None:p.kill()
        p.wait()
    for mode in ('stop','crash','late','expiry','renew','cap'): exercise(mode)
    exercise('stop',True)
    exercise('crash',True)
