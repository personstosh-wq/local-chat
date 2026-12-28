"""The real service twice (two data folders, no Ollama): a whole chat handed out by one and taken in by the other."""
import json,sys,threading,time,urllib.request,urllib.error,tempfile,subprocess,os
from pathlib import Path
SVC=sys.argv[1]
def start(port):
    D=Path(tempfile.mkdtemp(prefix='lcsvc')); p=subprocess.Popen([sys.executable,os.path.join(SVC,'server.py'),'--port',str(port),'--data',str(D)],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
    for _ in range(50):
        if (D/'service.json').exists(): break
        time.sleep(.1)
    time.sleep(.5); return D,p,json.loads((D/'service.json').read_text())['code']
def call(port,code,verb,path,body=None,raw=None):
    data=raw if raw is not None else (json.dumps(body).encode() if body is not None else (b'' if verb in('POST','PUT') else None))
    r=urllib.request.Request(f'http://127.0.0.1:{port}/v1'+path,data=data,method=verb,headers={'Authorization':'Bearer '+code})
    try:
        with urllib.request.urlopen(r,timeout=30) as x:
            b=x.read(); return x.status,(json.loads(b) if x.headers.get('Content-Type','').startswith('application/json') else b)
    except urllib.error.HTTPError as e: return e.code,json.loads(e.read())
ok=bad=0
def check(n,c,info=''):
    global ok,bad; ok+=bool(c); bad+=not c; print(('PASS ' if c else 'FAIL ')+n,str(info)[:160])
D1,p1,c1=start(8591); D2,p2,c2=start(8592)
try:
    s=call(8591,c1,'GET','/status')[1]; check('version 1.6 or later',float(s['version'])>=1.6,s['version'])
    jpg=b'\xff\xd8\xff\xe0'+b'x'*200
    (D1/'images'/'pic0000001.jpg').write_bytes(jpg)
    chat={'id':'carry00001','title':'Tides','created':1.0,'updated':5.0,'model':'m1','ctx':16384,'web':False,'used':40,
          'messages':[{'role':'user','content':'When?','image_ids':['pic0000001']},{'role':'assistant','content':'At six.'}],
          'shown':[{'role':'user','text':'When?','notes':[],'files':[{'name':'a.jpg','kind':'Photo','note':'','images':['pic0000001']}]},{'role':'assistant','text':'At six.','notes':[]}],'urls':[]}
    (D1/'chats'/'carry00001.json').write_text(json.dumps(chat))
    st,w=call(8591,c1,'GET','/chats/carry00001/whole'); check('whole chat handed out',st==200 and len(w['chat']['messages'])==2 and w['pictures']==['pic0000001'],(st,w.get('pictures')))
    st,_=call(8591,'WRONGCODE','GET','/chats/carry00001/whole'); check('no code, no chat',st==401,st)
    st,img=call(8591,c1,'GET','/images/pic0000001'); check('picture handed out',st==200 and img==jpg)
    st,r=call(8592,c2,'PUT','/images/pic0000001',raw=jpg); check('picture taken',st==200 and (D2/'images'/'pic0000001.jpg').read_bytes()==jpg,r)
    st,r=call(8592,c2,'PUT','/images/pic0000002',raw=b'not a picture'); check('not a picture refused',st==400,r)
    st,r=call(8592,c2,'PUT','/images/..%2Fx',raw=jpg); check('bad picture name refused',st in(400,404),(st,r))
    st,r=call(8592,c2,'POST','/chats/import',{'chat':w['chat']}); check('chat taken, same id and time',st==200 and r['id']=='carry00001' and r['updated']==5.0 and r['missing']==[] and 'messages' not in r,r)
    kept=json.loads((D2/'chats'/'carry00001.json').read_text()); check('everything arrived',kept['messages']==chat['messages'] and kept['shown']==chat['shown'] and kept['used']==40)
    st,l=call(8592,c2,'GET','/chats'); check('listed there',[x['id'] for x in l['chats']]==['carry00001'],l)
    older=dict(w['chat'],updated=4.0,title='Old'); st,r=call(8592,c2,'POST','/chats/import',{'chat':older}); check('an older copy does not replace a newer one',st==409 and json.loads((D2/'chats'/'carry00001.json').read_text())['title']=='Tides',(st,r))
    st,r=call(8592,c2,'POST','/chats/import',{'chat':dict(w['chat'],id='../../x')}); check('bad id refused',st==400,r)
    st,r=call(8592,c2,'POST','/chats/import',{'chat':dict(w['chat'],messages='x')}); check('bad shape refused',st==400,r)
    st,r=call(8592,c2,'POST','/chats/import',{'chat':dict(w['chat'],id='carry00002',messages=[])}); st2,r2=call(8592,c2,'GET','/chats/carry00002'); check('a second chat comes in and opens',st==200 and st2==200 and r['missing']==[],(st,st2))
    st,r=call(8591,c1,'DELETE','/chats/carry00001'); check('copy left behind is put away, not destroyed',st==200 and (D1/'deleted'/'carry00001.json').exists() and not (D1/'chats'/'carry00001.json').exists())
finally:
    p1.terminate(); p2.terminate()
print(ok,'passed,',bad,'failed')
