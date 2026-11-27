#!/usr/bin/env python3
"""Local multi-profile controller. Never connects during launch/list/status."""
import base64,fcntl,hashlib,ipaddress,json,os,pathlib,re,socket,ssl,subprocess,sys,time,uuid
sys.dont_write_bytecode=True
sys.path.insert(0,str(pathlib.Path(__file__).resolve().parent))
from host_network import HostNetwork,validate_routes
ROOT=pathlib.Path.home()/'Library/Application Support/Netinfo VPN'
DOCKER=['/opt/homebrew/bin/docker','--context','colima-netinfo-vpn']
os.environ['PATH']='/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin'
def container(p):return 'huawei-'+p['id']
def atomic(path,data):
 temp=path.with_suffix('.tmp');fd=os.open(temp,os.O_WRONLY|os.O_CREAT|os.O_TRUNC,0o600)
 with os.fdopen(fd,'w') as f:json.dump(data,f,ensure_ascii=False,indent=2)
 os.replace(temp,path)
def endpoint(p):
 host=p.get('host','').strip();port=p.get('port',0)
 if not re.fullmatch(r'[A-Za-z0-9](?:[A-Za-z0-9.-]{0,251}[A-Za-z0-9])?',host):raise ValueError('请输入有效的 IPv4 地址或服务器域名。')
 if re.fullmatch(r'[0-9.]+',host):ipaddress.IPv4Address(host)
 if type(port)!=int or not 1<=port<=65535:raise ValueError('端口必须在 1–65535 之间。')
 return host,port
class Manager:
 def __init__(self,root=ROOT,seed=True):
  self.root=root;root.mkdir(parents=True,exist_ok=True);root.chmod(0o700)
  if seed and not (root/'profiles.json').exists():
   template=json.loads(pathlib.Path(__file__).with_name('default-profile.json').read_text())
   template.update(id=str(uuid.uuid4()),account=str(uuid.uuid4()),username='')
   with (root/'bootstrap.lock').open('a') as lock:
    fcntl.flock(lock,fcntl.LOCK_EX)
    if not (root/'profiles.json').exists():atomic(root/'profiles.json',[template])
 def profiles(self):
  f=self.root/'profiles.json';items=json.loads(f.read_text()) if f.exists() else []
  for p in items:
   p.setdefault('routes',[]);p.setdefault('local_access',False)
  return items
 def get(self,id):
  for p in self.profiles():
   if p['id']==id:return p
  raise ValueError('连接不存在，请刷新列表。')
 def docker(self,*args,check=False,timeout=20):
  r=subprocess.run(DOCKER+list(args),capture_output=True,timeout=timeout)
  if check and r.returncode:raise ValueError('本机运行环境操作失败，请检查 Docker/Colima 状态。')
  return r
 def running(self,p):
  r=self.docker('inspect','--format','{{.State.Running}}',container(p))
  return r.returncode==0 and r.stdout.strip()==b'true'
 def status(self):
  result={}
  for p in self.profiles():
   r=self.docker('exec',container(p),'ip','link','show','cnem_vnic')
   result[p['id']]='connected' if r.returncode==0 else 'disconnected'
  return result
 def save(self,p):
  try:id=str(uuid.UUID(p['id']))
  except Exception:raise ValueError('连接标识无效。')
  host,port=endpoint(p);name=p.get('name','').strip();user=p.get('username','').strip()
  if not name or len(name)>100:raise ValueError('请输入连接名称（最多 100 字）。')
  if not user or len(user)>127 or '\n' in user or '\r' in user:raise ValueError('请输入有效用户名。')
  if not re.fullmatch(r'pin-sha256:[A-Za-z0-9+/]{43}=',p.get('pin','')):raise ValueError('请先核对并信任服务器证书指纹。')
  if p.get('service') not in ['org.univpn-connect.accounts','local.netinfo-vpn.accounts']:raise ValueError('钥匙串引用无效。')
  try:uuid.UUID(p['account'])
  except Exception:raise ValueError('钥匙串账号引用无效。')
  homepage=p.get('homepage','').strip()
  if homepage and not re.match(r'^https?://[^\s]+$',homepage):raise ValueError('内网首页必须为 http:// 或 https:// 地址。')
  all=self.profiles();old=next((x for x in all if x['id']==id),None)
  if old and self.running(old):raise ValueError('请先断开连接，再编辑配置。')
  if any(x['id']!=id and x['name'].casefold()==name.casefold() for x in all):raise ValueError('连接名称已存在。')
  ports={x['local_port'] for x in all};local=old['local_port'] if old else next((n for n in range(10890,10990) if n not in ports),None)
  if local is None:raise ValueError('连接数量已达上限。')
  routes=validate_routes(p.get('routes',[]));local_access=p.get('local_access',False) is True
  if local_access and not routes:raise ValueError('启用本机直连时，请至少填写一个内网 IP 或网段。')
  clean=dict(routes=routes,local_access=local_access,id=id,name=name,host=host,port=port,username=user,pin=p['pin'],service=p['service'],account=p['account'],homepage=homepage,local_port=local)
  atomic(self.root/'profiles.json',[clean if x['id']==id else x for x in all] if old else all+[clean]);return clean
 def delete(self,id):
  p=self.get(id)
  if self.running(p):raise ValueError('请先断开连接，再删除配置。')
  self.docker('rm',container(p));atomic(self.root/'profiles.json',[x for x in self.profiles() if x['id']!=id])
  return {'message':'连接配置已删除，原钥匙串密码未删除。'}
 def observe_pin(self,p):
  host,port=endpoint(p);c=ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT);c.check_hostname=False;c.verify_mode=ssl.CERT_NONE
  with socket.create_connection((host,port),timeout=10) as raw,c.wrap_socket(raw,server_hostname=host) as s:cert=s.getpeercert(binary_form=True)
  pub=subprocess.run(['/usr/bin/openssl','x509','-inform','DER','-pubkey','-noout'],input=cert,capture_output=True,check=True).stdout
  der=subprocess.run(['/usr/bin/openssl','pkey','-pubin','-outform','DER'],input=pub,capture_output=True,check=True).stdout
  return 'pin-sha256:'+base64.b64encode(hashlib.sha256(der).digest()).decode()
 def has_credentials(self,p):
  if not p.get('username','').strip():return False
  r=subprocess.run(['/usr/bin/security','find-generic-password','-s',p['service'],'-a',p['account']],capture_output=True,timeout=15)
  return r.returncode==0
 def password(self,p):
  r=subprocess.run(['/usr/bin/security','find-generic-password','-s',p['service'],'-a',p['account'],'-w'],capture_output=True,timeout=180)
  if r.returncode:raise ValueError('未能读取密码。请点击“配置账号”重新保存账号密码，或允许本机钥匙串授权。')
  password=r.stdout.rstrip(b'\n')
  if not password or b'\n' in password:raise ValueError('保存的密码格式无效，请重新保存。')
  return password
 def folder(self,p):
  f=self.root/p['id'];f.mkdir(mode=0o700,exist_ok=True);return f
 def stop(self,id):
  p=self.get(id)
  HostNetwork(self).disable(p)
  if self.running(p):
   self.docker('exec',container(p),'pkill','-USR1','-x','expect')
   for _ in range(12):
    if self.docker('exec',container(p),'ip','link','show','cnem_vnic').returncode:break
    time.sleep(1)
   self.docker('stop','-t','5',container(p),check=True)
  return {'message':p['name']+' 已断开。'}
 def connect(self,id):
  p=self.get(id)
  if not self.has_credentials(p):raise ValueError('请先点击“配置账号”配置账号和密码，再连接 Netinfo。')
  if self.status().get(id)=='connected':return self.connected_result(p)
  if self.observe_pin(p)!=p['pin']:raise ValueError('服务器证书指纹发生变化。已拒绝连接，请向网管核对后重新信任。')
  password=self.password(p)
  if self.docker('info').returncode:
   r=subprocess.run(['/opt/homebrew/bin/colima','start','netinfo-vpn','--activate=false'],capture_output=True,timeout=180)
   if r.returncode:raise ValueError('无法启动隔离运行环境。')
  # Do not silently disconnect legacy clients or other profiles.
  legacy='huawei-test-netinfo'
  if self.docker('exec',legacy,'ip','link','show','cnem_vnic').returncode==0:raise ValueError('旧入口仍有此连接在线，请先断开旧入口。')
  self.docker('rm','-f',container(p))
  try:
   self.docker('run','-d','--name',container(p),'--platform','linux/amd64','--restart=no',
    '--label','local.huawei-vpn.profile='+id,'--sysctl','net.ipv4.ip_forward=1','--cap-add','NET_ADMIN','--device','/dev/net/tun',
    '--tmpfs','/tmp:mode=1777','--tmpfs','/root/UniVPN:mode=700','--tmpfs','/root/.UniVPN:mode=700','--tmpfs','/usr/local/UniVPN/log:mode=700',
    '-p',f"127.0.0.1:{p['local_port']}:1080",'-e','USER=root','-e','TZ=Asia/Shanghai',
    '-e','VPN_GATEWAY='+p['host'],'-e','VPN_PORT='+str(p['port']),'-e','VPN_USERNAME='+p['username'],
    '--entrypoint','/bin/sh','netinfo-vpn:1','-c','exec sleep infinity',check=True)
   fd=os.open(self.folder(p)/'connection.log',os.O_CREAT|os.O_TRUNC|os.O_WRONLY,0o600)
   with os.fdopen(fd,'wb') as log:
    proc=subprocess.Popen(DOCKER+['exec','-i',container(p),'sh','-c','IFS= read -r VPN_PASSWORD; export VPN_PASSWORD; exec /entrypoint.single.sh'],stdin=subprocess.PIPE,stdout=log,stderr=subprocess.STDOUT,start_new_session=True)
    proc.stdin.write(password+b'\n');proc.stdin.close()
   del password
   for _ in range(100):
    if self.docker('exec',container(p),'ip','link','show','cnem_vnic').returncode==0:
     self.docker('exec','-d',container(p),'microsocks','-i','0.0.0.0','-p','1080',check=True);time.sleep(1)
     with socket.create_connection(('127.0.0.1',p['local_port']),timeout=5) as s:
      s.sendall(b'\x05\x01\x00')
      if s.recv(2)!=b'\x05\x00':raise ValueError('本机浏览器代理未正常启动。')
     return self.connected_result(p)
    if proc.poll() is not None:break
    time.sleep(1)
   diagnostic=self.docker('exec',container(p),'sh','-c',"grep -E 'auth master failed|select dispatch failed|NEM_CMD_KICKOUT' /usr/local/UniVPN/log/UniVPN_UniVPNCS_0.log").stdout
   if b'reason = 196613' in diagnostic:raise ValueError('网关已达到最大连接数。请等待旧会话释放，或请网管清理在线会话。')
   if b'reason = 196612' in diagnostic:raise ValueError('网关拒绝认证，请核对用户名和密码。')
   raise ValueError('连接未能建立。请查看连接记录并核对账号或网关状态。')
  except Exception:
   self.stop(id);raise
 def connected_result(self,p):
  if p.get('local_access'):
   try:return HostNetwork(self).enable(p)
   except Exception as e:return {'message':p['name']+' VPN 已连接，但本机直连未启用：'+(str(e) if isinstance(e,ValueError) else type(e).__name__)}
  return {'message':p['name']+' 已连接，可打开内网浏览器。'}
 def browser(self,id):
  p=self.get(id)
  if self.status().get(id)!='connected':raise ValueError('请先连接所选 VPN。')
  subprocess.run(['/usr/bin/open','-na','/Applications/Google Chrome.app','--args',
   '--user-data-dir='+str(self.folder(p)/'Browser'),'--proxy-server=socks5://127.0.0.1:'+str(p['local_port']),
   '--disable-quic','--no-first-run','--no-default-browser-check',p['homepage'] or 'about:blank'],check=True)
  return {'message':'已打开 '+p['name']+' 专用内网浏览器。'}
 def logs(self,id):
  p=self.get(id);f=self.folder(p)/'connection.log'
  return {'text':f.read_text(errors='replace')[-12000:] if f.exists() else '尚无连接记录。'}
def main():
 m=Manager();action=sys.argv[1];payload=json.load(sys.stdin)
 if action in ['list','status','logs','probe','host-status']:
  if action=='list':return m.profiles()
  if action=='status':return m.status()
  if action=='host-status':return {p['id']:HostNetwork(m).ready(p) for p in m.profiles()}
  if action=='probe':return {'pin':m.observe_pin(payload)}
  return m.logs(payload['id'])
 with open(m.root/'operation.lock','w') as lock:
  try:fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
  except BlockingIOError:raise ValueError('另一项连接操作正在进行，请稍候。')
  if action=='save':return m.save(payload)
  if action=='delete':return m.delete(payload['id'])
  if action=='connect':return m.connect(payload['id'])
  if action=='host-enable':return HostNetwork(m).enable(m.get(payload['id']))
  if action=='stop':return m.stop(payload['id'])
  if action=='browser':return m.browser(payload['id'])
  raise ValueError('未知操作。')
if __name__=='__main__':
 try:print(json.dumps({'ok':True,'data':main()},ensure_ascii=False))
 except Exception as e:
  message=str(e) if isinstance(e,ValueError) else ('操作超时；如有钥匙串弹窗，请在本机完成授权。' if isinstance(e,subprocess.TimeoutExpired) else '操作失败：'+type(e).__name__)
  print(json.dumps({'ok':False,'error':message},ensure_ascii=False));sys.exit(1)
