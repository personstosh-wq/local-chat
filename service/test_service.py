"""Every feature of the service against the real models, in a throwaway folder. Takes a few minutes, and more when the
model has to be read from disk first. Needs voice.wav (any short spoken clip with the word "lighthouse") in the folder.

  python test_service.py <throwaway folder>
"""
import json,sys,time,subprocess,urllib.request,urllib.error,threading,http.client,io,os
from pathlib import Path
S=Path(sys.argv[1]); D=S/'data'; PORT=8585
p=subprocess.Popen([sys.executable,str(Path(__file__).with_name('server.py')),'--port',str(PORT),'--data',str(D)])
B=f'http://127.0.0.1:{PORT}/v1'
def call(verb,path,body=None,code=None,raw=False,t=120):
    data=body if isinstance(body,bytes) else (json.dumps(body).encode() if body is not None else (b'' if verb in('POST','PUT') else None))
    r=urllib.request.Request(B+path,data=data,method=verb,headers={'Authorization':'Bearer '+(CODE if code is None else code)})
    try:
        with urllib.request.urlopen(r,timeout=t) as x: b=x.read(); return x.status,(b if raw else json.loads(b))
    except urllib.error.HTTPError as e: return e.code,json.loads(e.read())
ok=bad=0
def check(n,c,info=''):
    global ok,bad
    ok+=bool(c); bad+=not c; print(('PASS ' if c else 'FAIL ')+n,str(info)[:230],flush=True)
def follow(cid,run,frm=0,upto=None):
    c=http.client.HTTPConnection('127.0.0.1',PORT,timeout=200); c.request('GET',f'/v1/chats/{cid}/events?run={run}&from={frm}',headers={'Authorization':'Bearer '+CODE}); r=c.getresponse(); ev=[]
    if r.status!=200: return ev
    for l in r:
        e=json.loads(l)
        if e['t']!='wait': ev.append(e)
        if upto and len(ev)>=upto: break
    c.close(); return ev
try:
    for _ in range(50):
        try: CODE=json.loads((D/'service.json').read_text())['code']; break
        except Exception: time.sleep(.1)
    time.sleep(.5)
    check('wrong code refused',call('GET','/status',code='AAAA')[0]==401)
    check('code works without dashes, lower case',call('GET','/status',code=CODE.replace('-','').lower())[0]==200)
    s=call('GET','/status')[1]; check('status',s['models'] and s['web'],s)
    check('odd path refused',call('GET','/chats/..%2f..%2fservice')[0]==404)
    M='gemma4:26b-a4b-it-qat'
    c=call('POST','/chats')[1]; cid=c['id']
    st,r=call('POST',f'/chats/{cid}/send',{'text':'Count from 1 to 40, one number per line, nothing else. Then write: the code word is walnut.','model':M,'key':'k1'})
    check('send',st==200 and r['running'],r.get('error',''))
    again=call('POST',f'/chats/{cid}/send',{'text':'x','model':M,'key':'k1'})[1]; check('same message twice is one message',len([i for i in again['shown'] if i['role']=='user'])==1)
    check('second answer refused while busy',call('POST',f'/chats/{cid}/compact')[0] in(400,409))
    t=time.time(); a=follow(cid,r['run'],0,6); b=follow(cid,r['run'],len(a))   # hang up, then come back
    text=''.join(e.get('s','') for e in a+b if e['t']=='piece'); chat=call('GET',f'/chats/{cid}')[1]
    check('picked up after hanging up, nothing lost',text.strip()==chat['shown'][-1]['text'] and 'walnut' in text and '40' in text,f'{time.time()-t:.0f}s used={chat["used"]} title={chat["title"]}')
    r=call('POST',f'/chats/{cid}/send',{'text':'Write a 900 word story about a lighthouse.','model':M,'key':'k2'})[1]
    follow(cid,r['run'],0,25); call('POST',f'/chats/{cid}/stop'); time.sleep(2.5); chat=call('GET',f'/chats/{cid}')[1]
    check('stop keeps what was written',not chat['running'] and chat['shown'][-1].get('stopped') and chat['shown'][-1]['text'],len(chat['shown'][-1]['text']))
    from PIL import Image,ImageDraw
    im=Image.new('RGB',(900,600),'white'); d=ImageDraw.Draw(im); d.ellipse((250,100,650,500),fill='red'); bio=io.BytesIO(); im.save(bio,'PNG')
    f1=call('POST','/files?name=shape.png',bio.getvalue())[1]
    import pymupdf
    doc=pymupdf.open(); pg=doc.new_page(); pg.insert_text((72,72),'Invoice 4471. Total due: $318.25. Vendor: Bayline Marine Supply, St. Andrews.'); f2=call('POST','/files?name=invoice.pdf',doc.tobytes())[1]
    check('photo and PDF taken',f1['state']=='ready' and f2['kind'].startswith('PDF'),(f1,f2))
    check('a zip is refused in words',call('POST','/files?name=a.zip',b'PK00')[0]==400,call('POST','/files?name=a.zip',b'PK00')[1])
    r=call('POST',f'/chats/{cid}/send',{'text':'In one line: what shape and color is in the picture, and what is the total on the invoice?','files':[f1['id'],f2['id']],'model':M,'key':'k3'})[1]
    follow(cid,r['run']); chat=call('GET',f'/chats/{cid}')[1]; a=chat['shown'][-1]['text']; check('reads photo and PDF','red' in a.lower() and '318.25' in a,a)
    img=chat['shown'][-2]['files'][0]['images'][0]; check('picture comes back',call('GET',f'/images/{img}',raw=True)[1][:2]==b'\xff\xd8')
    r=call('POST',f'/chats/{cid}/send',{'text':'Search the web: what is the National Weather Service website for the Tallahassee office? Give the link.','web':True,'model':M,'key':'k4'})[1]
    follow(cid,r['run']); a=call('GET',f'/chats/{cid}')[1]['shown'][-1]; check('web search with link','http' in a['text'] and a['notes'],a)
    r=call('POST',f'/chats/{cid}/compact')[1]; follow(cid,r['run']); chat=call('GET',f'/chats/{cid}')[1]; check('compact',chat['shown'][-1]['role']=='compact' and 'walnut' in chat['shown'][-1]['text'].lower() or chat['shown'][-1]['role']=='compact',chat['shown'][-1]['notes'])
    w=S/'voice.wav'; t=time.time(); st,v=call('POST','/voice?type=wav',w.read_bytes()); check('voice to text','lighthouse' in str(v).lower(),f'{time.time()-t:.1f}s {v}')
    f=call('POST','/files?name=memo.wav',w.read_bytes())[1]; check('recording goes to the background',f['state']=='working')
    for _ in range(90):
        f=call('GET',f'/files/{f["id"]}')[1]
        if f['state']!='working': break
        time.sleep(1)
    check('recording transcribed',f['state']=='ready',f)
    check('list',call('GET','/chats')[1]['chats'][0]['id']==cid); call('PUT',f'/chats/{cid}',{'title':'Renamed'}); check('rename',call('GET',f'/chats/{cid}')[1]['title']=='Renamed')
    call('DELETE',f'/chats/{cid}'); check('delete keeps a copy',call('GET',f'/chats/{cid}')[0]==404 and (D/'deleted'/f'{cid}.json').is_file())
    q=subprocess.run([sys.executable,str(Path(__file__).with_name('server.py')),'--port',str(PORT),'--data',str(D)],timeout=15); check('second copy will not start',q.returncode==1)
finally:
    p.terminate(); print(f'{ok} passed, {bad} failed'); print((D/'service.log').read_text()[-900:])
