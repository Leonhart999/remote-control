#!/usr/bin/env python3
"""Stand-in for remote-control.exe in the tests (copied under that name). Behaviour comes from $FAKE_RC_DIR/mode.json; every call is
appended to $FAKE_RC_DIR/calls.jsonl."""
import json
import os
import sys

d = os.environ['FAKE_RC_DIR']
with open(os.path.join(d, 'calls.jsonl'), 'a', encoding='utf-8') as f:
    f.write(json.dumps(sys.argv[1:]) + '\n')
try:
    with open(os.path.join(d, 'mode.json'), encoding='utf-8') as f:
        mode = json.load(f)
except OSError:
    mode = {}

ME = 'b' * 64
PHONE = 'f' * 64
args = sys.argv[1:]
cmd = args[0] if args else ''

if cmd == '--version':
    print('remote-control ' + mode.get('version', '0.3.5'))
elif cmd == 'id':
    print(ME)
elif cmd == 'service-status':
    print('service: ' + mode.get('service', 'Running'))
    print('command: D:\\AI\\remote-control.exe service --key C:\\x\\device.key')
elif cmd == 'ctl' and args[1:2] == ['peek']:
    if not mode.get('node', True):
        print('remote-control: Remote Control is not running', file=sys.stderr)
        sys.exit(1)
    lines = [
        f'ok\tme\t{ME}\t1',
        'settings\tLEONHART\t\t1\t1\t0\t1\t1\tauto\t0',
        'relay\thttps://relay.example:7843/\thome\t',
        f'dev\t{PHONE}\t1\t1\t-\tonline\t69.2\t2\t0\tHUAWEI ICL-AL20\tin',
        f'dev\t{"c" * 64}\t1\t0\t-\toffline\t0.0\t0\t0\tPETER\t-',
    ]
    if mode.get('code'):
        lines.append(f'code\t0123456789abcdef\t60\t{mode["code"]}')
    print('\n'.join(lines))
elif cmd == 'ctl' and args[1:2] == ['code']:
    if not mode.get('node', True):
        print('remote-control: not running', file=sys.stderr)
        sys.exit(1)
    print('ok\t' + mode.get('code', 'rc1TESTCODE'))
elif cmd == 'ctl' and args[1:2] == ['revoke']:
    print('ok\t')
elif cmd == 'devices':
    print('HUAWEI ICL-AL20  offline      ' + PHONE)
    print('PETER            online       ' + 'c' * 64)
elif cmd == 'set':
    if mode.get('set_fail'):
        print('\x1b[31mremote-control: bad setting\x1b[0m', file=sys.stderr)
        sys.exit(2)
    for i in range(1, len(args), 2):
        print(f'{args[i]}: ok')
elif cmd == 'update':
    print('updated to 0.3.6')
else:
    print('unknown command', file=sys.stderr)
    sys.exit(2)
