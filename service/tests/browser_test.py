"""The text browser against a stand-in site on this computer, then its refusals."""
import sys,threading,http.server,urllib.parse
sys.path.insert(0,sys.argv[1])
import browser
LONG="".join(f"<p>Paragraph {i} about the harbor. {'Boats come and go. '*12}</p>" for i in range(60))
PAGES={
 '/':"""<html><head><title>Bay Tides</title><style>.x{color:red}</style><script>var a='SECRET SCRIPT';</script></head><body>
  <nav><a href="/">Home</a> <a href="/about">About us</a></nav>
  <h1>Bay Tides</h1><p>Welcome. See the <a href="/tables">Tide tables</a> or the <a href="/long#top">long read</a>.
  Same again: <a href="tables">tables once more</a>. <a href="#here">anchor</a> <a href="mailto:x@example.com">mail</a>
  <a href="javascript:void(0)">js</a> <a href="/img"><img alt="Chart picture" src="c.png"></a></p>
  <form action="/search"><input type="hidden" name="src" value="top"><input type="search" name="q" placeholder="Search tides"><button>Go</button></form>
  <form method="post" action="/login"><input name="user"><input type="password" name="pw"></form>
  <table><tr><th>Day</th><th>High</th></tr><tr><td>Monday</td><td>6:02 AM</td></tr></table>
  <ul><li>First item</li><li>Second item</li></ul>
  <p>"""+"Filler words to make the page long enough to count as readable. "*5+"""</p>
  <footer><a href="/contact">Contact</a></footer></body></html>""",
 '/tables':"<html><title>Tide tables</title><body><h2>Tables</h2><p>High tide is at 6:02 AM on Monday at the pass. "+"More table words follow here. "*10+"<a href='/'>Back home</a></p></body></html>",
 '/long':"<html><title>Long read</title><body>"+LONG+"<p>The code word is walnut.</p></body></html>",
 '/about':"<html><title>About</title><body><p>"+"About text. "*30+"</p></body></html>",
 '/empty':"<html><title>App</title><body><div id=root></div><script>render()</script></body></html>",
 '/pdf':None,
}
SEEN=[]
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self,*a): pass
    def do_GET(self):
        u=urllib.parse.urlsplit(self.path); SEEN.append(self.path)
        if u.path=='/hop': self.send_response(302); self.send_header('Location','/tables'); self.end_headers(); return
        if u.path=='/inward': self.send_response(302); self.send_header('Location','http://192.168.68.1/admin'); self.end_headers(); return
        if u.path=='/refuse': self.send_response(403); self.end_headers(); return
        if u.path=='/search':
            q=urllib.parse.parse_qs(u.query); body=f"<html><title>Results</title><body><p>Results for {q.get('q',[''])[0]} from {q.get('src',[''])[0]}. "+"Result words. "*20+"</p></body></html>"
        elif u.path=='/pdf':
            self.send_response(200); self.send_header('Content-Type','application/pdf'); self.end_headers(); self.wfile.write(b'%PDF'); return
        else: body=PAGES.get(u.path)
        if body is None: self.send_response(404); self.end_headers(); return
        b=body.encode(); self.send_response(200); self.send_header('Content-Type','text/html; charset=utf-8'); self.send_header('Content-Length',str(len(b))); self.end_headers(); self.wfile.write(b)
srv=http.server.ThreadingHTTPServer(('127.0.0.1',0),H); threading.Thread(target=srv.serve_forever,daemon=True).start()
B=f'http://127.0.0.1:{srv.server_address[1]}'
ok=bad=0
def check(n,c,info=''):
    global ok,bad; ok+=bool(c); bad+=not c; print(('PASS ' if c else 'FAIL ')+n,'' if c else str(info)[:400])
def refused(fn):
    try: fn(); return ''
    except browser.BrowseError as e: return str(e)
b=browser.Browser()
check('private address refused before the tests allow it','private network' in refused(lambda: b.open(B+'/')))
for u in ('http://127.0.0.1:8484/v1/status','http://localhost:11434/api/tags','http://192.168.68.1/','http://10.0.0.1/','http://100.71.253.77:8123/','http://[::1]/','http://169.254.169.254/latest'):
    check('refused: '+u,'private network' in refused(lambda: browser.check_public(u)))
check('file address refused','only http' in refused(lambda: browser.check_public('file:///etc/passwd')))
check('address with a login refused','login' in refused(lambda: browser.check_public('http://a:b@example.com/')))
browser.ALLOW_LOCAL=True
v,line=b.open(B+'/'); print(v); print('LINE:',line)
check('title and address',v.startswith('PAGE: Bay Tides\nADDRESS: '+B+'/'))
check('script and style gone','SECRET' not in v and 'color:red' not in v)
check('links numbered in order','Tide tables [2]' in v and 'long read [3]' in v)
check('same address keeps its number','tables once more [2]' in v)
check('anchor, mail and script links get no number','anchor [' not in v and 'mail [' not in v and 'js [' not in v)
check('picture link named by its alt text','Chart picture [4]' in v)
check('heading, list and table','# Bay Tides' in v and '- First item' in v and 'Monday | 6:02 AM\n' in v)
check('menu links apart, at the end','SITE MENU: ' in v and 'About us [' in v and 'Contact [' in v and v.index('SITE MENU')>v.index('First item'))
check('one search box offered, the login form not','SEARCH BOX 1' in v and 'Search tides' in v and 'SEARCH BOX 2' not in v)
v,line=b.follow(2); check('follow by number',v.startswith('PAGE: Tide tables') and 'Followed link 2, "Tide tables"' in line,line)
v,line=b.back(); check('back',v.startswith('PAGE: Bay Tides') and 'Went back' in line)
v,line=b.follow('[3]'); n=len(b.page.parts); check('long page in parts, number given as "[3]"',n>=4 and f'PART 1 of {n}' in v and 'read_more shows part 2' in v,(n,v[:200]))
check('each part within its size',all(len(p)<=3600 for p in b.page.parts),[len(p) for p in b.page.parts])
v,line=b.more(); check('next part','PART 2 of' in v and 'Read part 2' in line)
v,line=b.find('code word'); check('find across parts',f'part {n}:' in v and 'walnut' in v and '1 place' in line,v)
v,line=b.find('zebra'); check('find nothing says so','Nothing on this page' in v)
v,line=b.more(n); check('jump to a part, end marked',f'PART {n} of {n}' in v and '[End of the page.]' in v)
v,line=b.more(); check('past the end says so','no such part' in v)
v,line=b.follow(99); check('bad link number says so','no link 99' in v)
b.back(); v,line=b.fill(1,'high tide  monday'); check('search box filled, hidden field kept',v.startswith('PAGE: Results') and 'high tide monday from top' in v and any('q=high+tide+monday' in s and 'src=top' in s for s in SEEN),(v[:200],SEEN[-1]))
b.back(); v,line=b.fill(2,'x'); check('login form cannot be filled','no search box 2' in v)
check('redirect followed',b.open(B+'/hop')[0].startswith('PAGE: Tide tables'))
check('redirect to a private address refused',(browser.__setattr__('ALLOW_LOCAL',False),'private network' in refused(lambda: browser._Guard().redirect_request(None,None,302,'',{},'http://192.168.68.1/admin')),browser.__setattr__('ALLOW_LOCAL',True))[1])
check('script-built page says so','built by scripts' in refused(lambda: b.open(B+'/empty')))
check('a refusing site is reported, not retried','refused this browser' in refused(lambda: b.open(B+'/refuse')) and SEEN.count('/refuse')==1)
check('a PDF is reported','application/pdf' in refused(lambda: b.open(B+'/pdf')))
check('missing page reported','error 404' in refused(lambda: b.open(B+'/nope')))
browser.ALLOW_LOCAL=False; keep=browser.check_public; browser.check_public=lambda u: None
check('even past the first check, the connection itself refuses a private address','private network' in refused(lambda: b.open(B+'/tables')))
browser.check_public=keep; browser.ALLOW_LOCAL=True
check('parts read are counted',(b.open(B+'/long'),b.more(),b.more(4),sorted(b.page.read))[3]==[0,1,3])
b2=browser.Browser(); check('no page open says so','No page is open' in b2.follow(1)[0] and 'no earlier page' in b2.back()[0])
check('typed addresses found',[browser.tidy(u) for u in browser.typed('look at https://www.Example.com/a/ and noaa.gov/tides, please.')]==['example.com/a','noaa.gov/tides'],browser.typed('look at https://www.Example.com/a/ and noaa.gov/tides, please.'))
print(ok,'passed,',bad,'failed')
