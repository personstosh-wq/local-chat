"""Wake on LAN: the packet, the address check, and the real service sending one (to this computer only)."""
import json,sys,time,socket,urllib.request,urllib.error,tempfile,subprocess
from pathlib import Path
SVC=sys.argv[1]; sys.path.insert(0,SVC)
import wake
ok=bad=0
def check(n,c,info=''):
    global ok,bad; ok+=bool(c); bad+=not c; print(('PASS ' if c else 'FAIL ')+n,str(info)[:160])
p=wake.packet('aa-bb-cc-dd-ee-0f')
check('packet is six FF then the address sixteen times',len(p)==102 and p[:6]==b'\xff'*6 and p[6:]==bytes.fromhex('aabbccddee0f')*16)
check('address tidied',wake.tidy(' aa-bb-cc-dd-ee-0f ')=='AA:BB:CC:DD:EE:0F')
check('not an address refused',[wake.tidy(x) for x in ('','hello','AA:BB:CC:DD:EE','AA:BB:CC:DD:EE:FF:00','ZZ:BB:CC:DD:EE:FF','00:00:00:00:00:00','FF:FF:FF:FF:FF:FF',None,5)]==['']*9)
own=wake._read(); check('own card addresses read, each well formed',isinstance(own,list) and all(wake.tidy(m)==m for m in own),len(own))
check('no loopback or Tailscale address to send from',all(not a.startswith('127.') and not (a.startswith('100.') and 64<=int(a.split('.')[1])<=127) for a in wake._house_addresses()),len(wake._house_addresses()))
ear=socket.socket(socket.AF_INET,socket.SOCK_DGRAM); ear.bind(('127.0.0.1',0)); ear.settimeout(5); eport=ear.getsockname()[1]
PORT=8597; D=Path(tempfile.mkdtemp(prefix='lcwake'))
code_=f"import sys; sys.path.insert(0,{SVC!r}); import wake, server; wake.TEST_TO=('127.0.0.1',{eport}); sys.argv=['server.py','--port','{PORT}','--data',{str(D)!r}]; sys.exit(server.main())"
proc=subprocess.Popen([sys.executable,'-c',code_],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
def call(code,verb,path,body=None):
    data=json.dumps(body).encode() if body is not None else (b'' if verb=='POST' else None)
    r=urllib.request.Request(f'http://127.0.0.1:{PORT}/v1'+path,data=data,method=verb,headers={'Authorization':'Bearer '+code,'Content-Type':'application/json'})
    try:
        with urllib.request.urlopen(r,timeout=30) as x: return x.status,json.loads(x.read())
    except urllib.error.HTTPError as e: return e.code,json.loads(e.read())
try:
    for _ in range(80):
        if (D/'service.json').exists(): break
        time.sleep(.1)
    time.sleep(.6); code=json.loads((D/'service.json').read_text())['code']
    st,s=call(code,'GET','/status'); check('version 1.9 or later',st==200 and float(s['version'])>=1.9,s.get('version'))
    time.sleep(1.5); st,s=call(code,'GET','/status'); check('status lists its own card addresses',isinstance(s.get('wake'),list) and s['wake']==own,len(s.get('wake') or []))
    st,r=call(code,'POST','/wake',{'mac':['AA:BB:CC:DD:EE:0F']}); check('wake taken',st==200 and r['sent']==1,(st,r))
    got=ear.recvfrom(200)[0]; check('the packet that went out is the right one',got==p)
    st,r=call(code,'POST','/wake',{'mac':'aa-bb-cc-dd-ee-0f'}); got=ear.recvfrom(200)[0]; check('one address as plain text works too',st==200 and got==p,(st,r))
    st,r=call(code,'POST','/wake',{'mac':['AA:BB:CC:DD:EE:01','11:22:33:44:55:66']}); a=ear.recvfrom(200)[0]; b=ear.recvfrom(200)[0]
    check('two addresses, two packets',st==200 and r['sent']==2 and a[6:12]==bytes.fromhex('aabbccddee01') and b[6:12]==bytes.fromhex('112233445566'),(st,r))
    st,r=call(code,'POST','/wake',{'mac':['hello']}); check('not an address is refused in words',st==400 and 'address' in r['error'],(st,r))
    st,r=call(code,'POST','/wake',{}); check('nothing given is refused',st==400,(st,r))
    st,r=call(code,'POST','/wake',{'mac':['AA:BB:CC:DD:EE:%02X'%i for i in range(40)]}); n=0
    try:
        while True: ear.settimeout(1); ear.recvfrom(200); n+=1
    except socket.timeout: pass
    check('never more than six at once',st==200 and r['sent']==6 and n==6,(st,r,n))
    st,r=call('WRONGCODE','POST','/wake',{'mac':['AA:BB:CC:DD:EE:0F']}); check('no code, no wake',st==401,st)
    ear.settimeout(1)
    try: ear.recvfrom(200); leaked=True
    except socket.timeout: leaked=False
    check('and nothing was sent for it',not leaked)
finally:
    proc.terminate()
print(ok,'passed,',bad,'failed')
