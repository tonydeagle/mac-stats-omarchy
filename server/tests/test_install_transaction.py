"""Linux-only regression test: python3 server/tests/test_install_transaction.py.

All installers run against a temporary HOME, stub payload, and mock launchctl.
No real LaunchAgent is touched; a live macOS restart still needs manual testing.
"""
import os, pathlib as p, tempfile, subprocess, plistlib, sys
if sys.platform != "linux":
    sys.exit("Run these mocked regression tests on Linux.")
server = p.Path(__file__).resolve().parents[1]
SCRIPTS = [(server / name).read_text() for name in ("install.sh", "uninstall.sh", "common.sh")]
def put(path,body,executable=False):
    path.write_text(body)
    if executable: path.chmod(0o755)
for mode in ['upgrade-ok','bootstrap-fail','health-fail','stop-fail','uninstall-stop-fail','fresh-fail','inactive-fail','rollback-stop-fail','empty-dir-fail']:
    with tempfile.TemporaryDirectory(prefix='macstats-test-') as tmp:
        root=p.Path(tmp); home=root/'home'; support=home/'Library'/'Application Support'; agents=home/'Library'/'LaunchAgents'; dest=support/'Mac Stats'; plist=agents/'local.mac-stats.plist'
        agents.mkdir(parents=True); support.mkdir(); bin=root/'bin'; bin.mkdir(); src=root/'src'; src.mkdir(); state=root/'loaded'
        for name,data in zip(['install.sh','uninstall.sh','common.sh'],SCRIPTS):put(src/name,data)
        put(src/'server.py','"""Mac Stats: new"""\nprint("http://100.1.2.3:8787")\n')
        put(src/'index.html','new index')
        prior=mode not in ('fresh-fail','empty-dir-fail')
        if prior or mode=='empty-dir-fail': dest.mkdir()
        if prior:
            put(dest/'server.py','"""Mac Stats: old"""\n')
            put(dest/'index.html','old index'); put(dest/'config.json','{"port":8787,"hosts":[]}\n'); put(dest/'history.db','history'); put(dest/'server.log','logs')
            put(dest/'.installed-by-mac-stats','old marker'); put(dest/'personal.txt','other')
            with plist.open('wb') as f: plistlib.dump({'Label':'local.mac-stats','ProgramArguments':['/usr/bin/python3','-I',str(dest/'server.py')]},f)
            if mode!='inactive-fail': put(state,'old')
        before={x.name:x.read_bytes() for x in dest.iterdir()} if dest.exists() else {}
        prior_plist=plist.read_bytes() if plist.exists() else None
        for name, body in {'uname':'echo Darwin','id':'echo 1001','xcode-select':'exit 0','nc':'exit 1','sleep':'exit 0',
            'curl':'[[ "$(cat "$MOCK_STATE" 2>/dev/null)" == old || "$MODE" == upgrade-ok ]] && echo \'{"cpu":1}\' || exit 1',
            'launchctl':'''case "$1" in
print) [[ -f "$MOCK_STATE" ]] || exit 1; printf '\\tpath = %s\\nstate = running\\n' "$HOME/Library/LaunchAgents/local.mac-stats.plist";;
bootout) [[ "$MODE" != stop-fail && "$MODE" != uninstall-stop-fail ]] || exit 1
  if [[ "$MODE" == rollback-stop-fail && "$(cat "$MOCK_STATE")" == new ]]; then exit 1; fi
  rm -f "$MOCK_STATE";;
bootstrap) if grep -q 'Mac Stats: old' "$HOME/Library/Application Support/Mac Stats/server.py"; then echo old > "$MOCK_STATE"; exit 0; fi
  if [[ "$MODE" == bootstrap-fail || "$MODE" == fresh-fail || "$MODE" == inactive-fail || "$MODE" == empty-dir-fail ]]; then exit 1; fi
  echo new > "$MOCK_STATE";;
*) exit 1;;
esac'''}.items():put(bin/name,'#!/bin/bash\n'+body+'\n',True)
        env={**os.environ,'HOME':str(home),'PATH':str(bin)+':'+os.environ['PATH'],'MOCK_STATE':str(state),'MODE':mode}
        for name in ['install.sh','uninstall.sh','common.sh']: subprocess.run(['bash','-n',str(src/name)],check=True)
        result=subprocess.run(['bash',str(src/('uninstall.sh' if mode.startswith('uninstall') else 'install.sh'))],env=env,text=True,capture_output=True)
        try:
            if mode=='upgrade-ok':
                assert result.returncode==0 and state.read_text().strip()=='new' and (dest/'index.html').read_text()=='new index'
                assert (dest/'history.db').read_text()=='history' and (dest/'config.json').read_bytes()==before['config.json']
            elif mode=='rollback-stop-fail':
                assert result.returncode!=0 and state.read_text().strip()=='new' and 'automatic recovery failed' in result.stderr
                assert any((d/'previous'/'server.py').read_bytes()==before['server.py'] for d in support.glob('.mac-stats.*'))
            else:
                assert result.returncode!=0 and 'Mac Stats is removed.' not in result.stdout and 'Mac Stats is running:' not in result.stdout
                assert (dict((x.name,x.read_bytes()) for x in dest.iterdir()) if dest.exists() else {})==before
                assert (plist.read_bytes() if plist.exists() else None)==prior_plist
                if mode in ('fresh-fail','inactive-fail','empty-dir-fail'): assert not state.exists()
                else: assert state.read_text().strip()=='old'
                if mode=='fresh-fail': assert not dest.exists()
                if mode=='empty-dir-fail': assert dest.is_dir()
            print('PASS',mode)
        except AssertionError:
            print('FAIL',mode,result.returncode,result.stdout,result.stderr)
            raise
