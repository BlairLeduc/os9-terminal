"""Run with dbus-run-session and pass the GTK executable as the only argument.

Requires Xvfb, xdotool and xclip. Uses a private display and config directory.
"""

import os
from pathlib import Path
import pty
import select
import subprocess as sp
import sys
import tempfile
import time

app = Path(sys.argv[1]).resolve()
with tempfile.TemporaryDirectory() as directory:
    base = Path(directory)
    master, slave = pty.openpty()
    link = base/'serial'
    link.symlink_to(os.ttyname(slave))
    config = base/'os9-terminal'
    config.mkdir()
    (config/'settings.ini').write_text(f'[terminal]\nport={link}\nmanual=true\nspeed=115200\nconnect-at-launch=true\n')
    os.environ.update(XDG_CONFIG_HOME=directory, GDK_BACKEND='x11', GSK_RENDERER='cairo',
                      G_DEBUG='fatal-criticals', GTK_A11Y='none', GIO_USE_VFS='local')
    with sp.Popen(['Xvfb','-displayfd','1','-screen','0','1280x800x24'],
                  stdout=sp.PIPE, text=True) as xvfb:
        os.environ['DISPLAY'] = ':' + xvfb.stdout.readline().strip()
        proc = sp.Popen([app],stdout=sp.PIPE,stderr=sp.PIPE,text=True)
        clip = None
        def action(name):
            sp.run(['gdbus','call','--session','--dest','org.os9terminal.Terminal',
                    '--object-path','/org/os9terminal/Terminal','--method','org.gtk.Actions.Activate',
                    name,'[]','{}'],check=True,stdout=sp.DEVNULL)
        def keys(*names):
            sp.run(['xdotool','key','--clearmodifiers',*names],check=True)
        def read_bytes(want,fd=master,timeout=2):
            received=b''
            stop=time.monotonic()+timeout
            while len(received)<len(want) and time.monotonic()<stop:
                if select.select([fd],[],[],max(0,stop-time.monotonic()))[0]:
                    received+=os.read(fd,4096)
            assert received==want,(received,want)
        try:
            for _ in range(100):
                search=sp.run(['xdotool','search','--onlyvisible','--name','^OS-9 Terminal$'],
                              capture_output=True,text=True)
                if search.returncode==0:
                    wid=search.stdout.splitlines()[0]
                    break
                assert proc.poll() is None,proc.stderr.read()
                time.sleep(.05)
            else:
                raise AssertionError('No GTK window')
            sp.run(['xdotool','windowfocus','--sync',wid],check=True)
            time.sleep(.2)
            assert not select.select([master],[],[],.1)[0], 'Unexpected probe'
            keys('Return','BackSpace','Delete','ctrl+2','ctrl+c','ctrl+e','Escape','shift+Escape','F1','F2','alt+a','shift+Up')
            read_bytes(bytes([13,8,127,0,3,5,27,5,177,178,225,28]))
            os.write(master,b'\x0cHELLO\r\nWORLD')
            time.sleep(.2)
            action('select-all')
            keys('ctrl+shift+c')
            copied=sp.check_output(['xclip','-selection','clipboard','-out'])
            assert copied.startswith(b'HELLO\nWORLD\n'), copied
            clip=sp.Popen(['xclip','-selection','clipboard','-in','-quiet'],
                          stdin=sp.PIPE,stdout=sp.DEVNULL,stderr=sp.DEVNULL)
            clip.stdin.write('café e\u0301 ﬁ ’— 😀 👩‍💻\tX\r\nY'.encode())
            clip.stdin.close()
            time.sleep(.2)
            keys('ctrl+shift+v')
            read_bytes(b"cafe e fi '- ? ?        X\rY")
            clip.terminate()
            clip.wait()
            clip=sp.Popen(['xclip','-selection','clipboard','-in','-quiet'],
                          stdin=sp.PIPE,stdout=sp.DEVNULL,stderr=sp.DEVNULL)
            first=b'a'*70+b'\r'; second=b'b'*70+b'\r'; last=b'XYZ'
            clip.stdin.write(first+second+last)
            clip.stdin.close()
            time.sleep(.2)
            keys('ctrl+shift+v')
            read_bytes(first)
            os.write(master,first+second)
            read_bytes(second)
            assert not select.select([master],[],[],.25)[0], 'Two pieces released from one read'
            os.write(master,second)
            read_bytes(last)
            keys('ctrl+shift+v')
            read_bytes(first)
            assert not select.select([master],[],[],5.3)[0], 'Paste continued without consent'
            keys('ctrl+c')
            read_bytes(b'\x03')
            os.write(master,first)
            assert not select.select([master],[],[],.25)[0], 'Paste resumed after interrupt'
            keys('ctrl+shift+v')
            read_bytes(first)
            os.write(master,b'\x02\x23')
            os.close(master)
            os.close(slave)
            master,slave=pty.openpty()
            replacement=base/'replacement'
            replacement.symlink_to(os.ttyname(slave))
            replacement.replace(link)
            time.sleep(2.5)
            keys('Return')
            read_bytes(b'\r',master)
            assert not select.select([master],[],[],.1)[0], 'Unexpected write after reconnect'
            action('connect')
            time.sleep(1.3)
            keys('Return')
            assert not select.select([master],[],[],.1)[0], 'Write after disconnect'
            action('quit')
            out,err=proc.communicate(timeout=5)
            assert proc.returncode==0,(out,err)
            print('GTK smoke passed: keys, copy, Unicode paste, echo pacing, timeout, cancel, reconnect and quit')
        finally:
            if clip and clip.poll() is None:
                clip.terminate()
                clip.wait()
            if proc.poll() is None:
                proc.terminate()
                out,err=proc.communicate(timeout=5)
                print(err,file=sys.stderr)
            xvfb.terminate()
