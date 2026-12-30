# 가짜 서버 : /rpc/<함수> 를 시험용 DB 의 실제 함수로 넘긴다 (앱 권한 anon 으로). python3 rpc_server.py <포트> <DB> <폴더>
import http.server,json,subprocess,sys,os,threading,time
sys.path.insert(0,os.path.dirname(os.path.abspath(__file__))); from _env import psql
PORT,DB,DIR=int(sys.argv[1]),sys.argv[2],sys.argv[3]; lk=threading.Lock()
def q(sql):
    p=psql(DB,'set role anon;'+sql)
    if p.returncode: raise Exception(p.stderr[:300])
    return p.stdout.strip()
def lit(v): return 'null' if v is None else ('true' if v is True else 'false' if v is False else str(v) if isinstance(v,(int,float)) else "$q$"+(v if isinstance(v,str) else json.dumps(v,ensure_ascii=False))+"$q$")
class H(http.server.BaseHTTPRequestHandler):
    protocol_version='HTTP/1.1'
    def log_message(self,*a): pass
    def out(self,c,b): b=b.encode(); self.send_response(c); self.send_header('Content-Type','application/json; charset=utf-8'); self.send_header('Content-Length',str(len(b))); self.end_headers(); self.wfile.write(b)
    def do_POST(self):
        b=json.loads(self.rfile.read(int(self.headers.get('Content-Length') or 0)) or b'{}'); fn=self.path.split('/')[-1]; flag=DIR+'/net.txt'; m=open(flag).read().strip() if os.path.exists(flag) else ''
        with lk: open(DIR+'/calls.txt','a').write(f"{time.time():.2f} {fn} {'(끊김) ' if m else ''}{json.dumps({k:v for k,v in b.items() if k!='p_imgs'},ensure_ascii=False)[:3000]}\n")
        if m=='down': self.close_connection=True; self.connection.close(); return
        if m=='500': return self.out(500,'{"message":"x"}')
        if m=='404': return self.out(404,'{"code":"PGRST202","message":"Could not find the function"}')
        if m.startswith('no ') and fn==m[3:]: self.close_connection=True; self.connection.close(); return
        if self.headers.get('apikey','')[:3]!='eyJ': return self.out(401,'{}')
        try:
            if fn=='kiosk_report':
                n=len([x for x in os.listdir(DIR) if x.startswith('rep')]); json.dump(b,open(f"{DIR}/rep{n:02d}_{b['p_kind']}.json",'w'),ensure_ascii=False); b=dict(b); b['p_imgs']=None
            r=q(f"select {fn}("+','.join(f'{k}=>{lit(v)}' for k,v in b.items())+')'); r={'t':'true','f':'false','':'null'}.get(r,r); self.out(200,r)
        except Exception as e: open(DIR+'/calls.txt','a').write('  오류 '+str(e)+'\n'); self.out(400,json.dumps({'message':str(e)}))
http.server.ThreadingHTTPServer(('127.0.0.1',PORT),H).serve_forever()
