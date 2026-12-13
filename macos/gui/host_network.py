"""Scoped Mac -> VZ guest -> VPN routing, with a leased privileged cleanup worker."""
import ipaddress,json,os,pathlib,re,shlex,socket,subprocess,sys,time,uuid
sys.dont_write_bytecode=True
PRIVATE=[ipaddress.ip_network(n) for n in ['10.0.0.0/8','172.16.0.0/12','192.168.0.0/16']]
COLIMA=[str(pathlib.Path.home()/'Library/Application Support/Netinfo VPN/Dependencies/runtime-1/bin/colima'),'-p','netinfo-offline','ssh','--']
def validate_routes(routes):
 if not isinstance(routes,list) or len(routes)>64:raise ValueError('内网路由最多填写 64 条。')
 result=[]
 for value in routes:
  try:net=ipaddress.ip_network(value.strip(),strict=False)
  except Exception:raise ValueError('无效的内网网段：'+str(value))
  if net.version!=4 or not any(net.subnet_of(n) for n in PRIVATE):raise ValueError('本机分流仅接受 IPv4 私有内网网段，不接受默认路由或公网地址。')
  if str(net) not in result:result.append(str(net))
 return result

def mac_network(value):
 if value=='default':return None
 address,sep,prefix=value.partition('/')
 octets=address.split('.')
 if len(octets)>4:return None
 address='.'.join(octets+['0']*(4-len(octets)))
 return ipaddress.ip_network(address+'/'+(prefix if sep else str(len(octets)*8)),strict=False)

def check_conflicts(routes,table):
 desired=[ipaddress.ip_network(n) for n in validate_routes(routes)]
 for line in table.splitlines():
  cols=line.split()
  if len(cols)<4 or cols[0]=='default':continue
  try:net=mac_network(cols[0])
  except Exception:continue
  if net is None or 'W' in cols[2]:continue # Ignore derived neighbor/cache entries.
  for n in desired:
   if not n.overlaps(net):continue
   # A narrower explicit route can coexist with a routed parent. Preserve
   # directly attached LANs, active VPN interfaces and our shared VPN gateway.
   routed_parent=('G' in cols[2] and n.subnet_of(net) and n!=net
                  and not cols[3].startswith(('utun','tun','ppp'))
                  and not cols[1].startswith('192.168.64.'))
   if routed_parent:continue
   raise ValueError('内网网段与本机现有路由冲突：'+cols[0]+'。请缩小网段或先断开另一条相关网络。')

def root_script(routes,gateway,lease,token):
 routes=validate_routes(routes);token=str(uuid.UUID(token))
 gw=ipaddress.ip_address(gateway)
 if gw.version!=4 or gw not in ipaddress.ip_network('192.168.64.0/24'):raise ValueError('虚拟机网关不是预期的本机共享网络地址。')
 ready='/var/run/huawei-vpn-'+token+'.ready'
 label='local.huawei-vpn.route.'+token
 ready_write='umask 022\n/usr/bin/printf %s '+shlex.quote(json.dumps({'routes':routes,'gateway':str(gw),'token':token}))+' > '+shlex.quote(ready)+'\n'
 common='''cleanup() {
 for net in $installed; do
  current=$(/sbin/route -n get -net "$net" 2>/dev/null | /usr/bin/awk '/gateway:/{print $2}')
  if [ "$current" = GATEWAY ]; then /sbin/route -n delete -net "$net" GATEWAY >/dev/null 2>&1 || true; fi
 done
 /bin/rm -f READY
 /bin/launchctl remove LABEL >/dev/null 2>&1 || true
}
'''.replace('GATEWAY',shlex.quote(str(gw))).replace('READY',shlex.quote(ready)).replace('LABEL',shlex.quote(label))
 watch='installed='+shlex.quote(' '.join(routes))+'\n'+common+ready_write+'''trap cleanup EXIT
trap 'exit 0' HUP INT TERM
while [ -f LEASE ]; do
 modified=$(/usr/bin/stat -f %m LEASE 2>/dev/null) || break
 now=$(/bin/date +%s)
 [ $((now - modified)) -lt 20 ] || break
 /bin/sleep 2
done
'''.replace('LEASE',shlex.quote(str(lease)))
 script='set -eu\ninstalled=""\n'+common+"trap cleanup EXIT\n"
 script+='[ -f '+shlex.quote(str(lease))+' ] || exit 1\n'
 for net in routes:
  script+='/sbin/route -n add -net '+shlex.quote(net)+' '+str(gw)+' >/dev/null\ninstalled="$installed '+net+'"\n'
 script+='/bin/launchctl submit -l '+label+' -o /var/run/huawei-vpn-'+token+'.log -e /var/run/huawei-vpn-'+token+'.log -- /bin/sh -c '+shlex.quote(watch)+'\n'
 script+='for attempt in 1 2 3 4 5; do [ -f '+shlex.quote(ready)+' ] && break; /bin/sleep 1; done\n'
 script+='[ -f '+shlex.quote(ready)+' ] || exit 1\ntrap - EXIT\n'
 return script

class HostNetwork:
 def __init__(self,manager):self.m=manager
 def vm(self,*args,check=True,timeout=20):
  r=subprocess.run(COLIMA+list(args),capture_output=True,timeout=timeout)
  if check and r.returncode:raise ValueError('虚拟机内网转发配置失败。')
  return r
 def info(self):
  r=subprocess.run([COLIMA[0],'list','-j'],capture_output=True,timeout=10,check=True)
  info=next(json.loads(x) for x in r.stdout.decode().splitlines() if json.loads(x)['name']=='netinfo-offline')
  gw=info.get('address','')
  if not gw or ipaddress.ip_address(gw) not in ipaddress.ip_network('192.168.64.0/24'):raise ValueError('尚未启用本机可达的共享网络，请启动带 network-address 的 VPN 环境。')
  with socket.socket(socket.AF_INET,socket.SOCK_DGRAM) as s:
   s.connect((gw,22));source=s.getsockname()[0]
  if source!='192.168.64.1':raise ValueError('本机到虚拟机的网络发生变化，请重新核对。')
  return gw,source
 def path(self,p):return self.m.folder(p)/'host-session.json'
 def session(self,p):
  try:return json.loads(self.path(p).read_text())
  except (FileNotFoundError,json.JSONDecodeError):return None
 def ready(self,p):
  state=self.session(p)
  if not state or state['routes']!=validate_routes(p.get('routes',[])):return False
  lease=pathlib.Path(state['lease'])
  return pathlib.Path(state['ready']).exists() and lease.exists() and time.time()-lease.stat().st_mtime<20
 def rule(self,s,net,returning=False):
  args=['-s',net,'-d',s['source']+'/32','-i','docker0','-o','col0','-m','conntrack','--ctstate','ESTABLISHED,RELATED'] if returning else ['-s',s['source']+'/32','-d',net,'-i','col0','-o','docker0']
  return args+['-m','comment','--comment','huawei-'+s['token'],'-j','ACCEPT']
 def container_rules(self,s):
  rules=[];source=s['source']+'/32'
  tag=['-m','comment','--comment','huawei-'+s['token']] if s.get('rule_tag') else []
  for net in s['routes']:
   rules.extend([
    ('filter','FORWARD',['-s',source,'-d',net,'-i','eth0','-o','cnem_vnic',*tag,'-j','ACCEPT']),
    ('filter','FORWARD',['-d',source,'-s',net,'-i','cnem_vnic','-o','eth0','-m','conntrack','--ctstate','ESTABLISHED,RELATED',*tag,'-j','ACCEPT']),
    ('nat','POSTROUTING',['-s',source,'-d',net,'-o','cnem_vnic',*tag,'-j','MASQUERADE'])])
  rules.append(('mangle','FORWARD',['-o','cnem_vnic','-p','tcp','--tcp-flags','SYN,RST','SYN',*tag,'-j','TCPMSS','--clamp-mss-to-pmtu']))
  return rules
 def vm_cleanup(self,s):
  for net in s['routes']:
   # Delete only routes bearing this session's gateway and unique metric.
   self.vm('sudo','ip','route','del',net,'via',s['container_ip'],'metric',str(s['metric']),check=False)
   for reverse in [False,True]:self.vm('sudo','iptables','-D','DOCKER-USER',*self.rule(s,net,reverse),check=False)
  for table,chain,args in self.container_rules(s):
   self.m.docker('exec','huawei-'+s['profile'],'iptables','-t',table,'-D',chain,*args)
 def disable(self,p):
  state=self.session(p)
  if not state:return
  pathlib.Path(state['lease']).unlink(missing_ok=True)
  for _ in range(12):
   if not pathlib.Path(state['ready']).exists():break
   time.sleep(1)
  if pathlib.Path(state['ready']).exists():raise ValueError('本机路由尚未清理，请稍后再次断开。')
  self.vm_cleanup(state)
  self.path(p).unlink(missing_ok=True)
 def enable(self,p):
  if self.ready(p):return {'message':p['name']+' 本机直连已启用。'}
  self.disable(p)
  routes=validate_routes(p.get('routes',[]))
  if not routes:raise ValueError('请先在编辑连接中填写内网 IP 或网段。')
  gateway,source=self.info()
  table=subprocess.run(['/usr/sbin/netstat','-rn','-f','inet'],capture_output=True,check=True).stdout.decode()
  check_conflicts(routes,table)
  name='huawei-'+p['id']
  if self.m.docker('exec',name,'ip','link','show','cnem_vnic').returncode:raise ValueError('VPN 隧道尚未建立。')
  data=json.loads(self.m.docker('inspect',name,check=True).stdout)
  container_ip=data[0]['NetworkSettings']['Networks']['bridge']['IPAddress']
  ipaddress.IPv4Address(container_ip)
  # Do not forward a target through the container's ordinary Internet route.
  for net in routes:
   addr=str(ipaddress.ip_network(net).network_address)
   r=self.m.docker('exec',name,'ip','-j','route','get',addr,check=True)
   if json.loads(r.stdout)[0].get('dev')!='cnem_vnic':raise ValueError('VPN 未提供通往 '+net+' 的路由，请核对内网网段。')
  token=str(uuid.uuid4());lease=self.m.folder(p)/('host-lease-'+token)
  state=dict(token=token,lease=str(lease),ready='/var/run/huawei-vpn-'+token+'.ready',gateway=gateway,source=source,container_ip=container_ip,routes=routes,metric=5000+int(token[:6],16),profile=p['id'],rule_tag=True)
  from backend import atomic
  atomic(self.path(p),state)
  try:
   self.m.docker('exec',name,'iptables','-P','FORWARD','DROP',check=True)
   for net in routes:
    existing=json.loads(self.vm('ip','-j','route','show','exact',net).stdout)
    if existing:raise ValueError('虚拟机存在冲突内网路由：'+net)
    self.vm('sudo','ip','route','add',net,'via',container_ip,'metric',str(state['metric']))
    for reverse in [False,True]:self.vm('sudo','iptables','-I','DOCKER-USER','1',*self.rule(state,net,reverse))
   for table,chain,args in self.container_rules(state):
    self.m.docker('exec',name,'iptables','-t',table,'-A',chain,*args,check=True)
   lease.touch(mode=0o600)
   subprocess.Popen([sys.executable,'-B',str(pathlib.Path(__file__).resolve()),'watch',str(self.m.root),p['id'],token],stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,start_new_session=True)
   command=root_script(routes,gateway,lease,token)
   result=subprocess.run(['/usr/bin/osascript','-e','on run argv\n do shell script (item 1 of argv) with administrator privileges\nend run',command],capture_output=True,timeout=240)
   if result.returncode:raise ValueError('未能启用本机路由。请在本机允许管理员授权，或检查路由冲突。')
   if not self.ready(p):raise ValueError('本机路由建立后未保持有效。')
   return {'message':p['name']+' 已支持本机客户端直接访问配置的内网网段。'}
  except Exception:
   self.disable(p);raise
 def watch(self,p,token):
  state=self.session(p)
  if not state or state['token']!=token:return
  lease=pathlib.Path(state['lease'])
  try:
   while lease.exists():
    if self.m.docker('exec','huawei-'+p['id'],'ip','link','show','cnem_vnic',timeout=8).returncode:break
    lease.touch();time.sleep(3)
  finally:
   lease.unlink(missing_ok=True)
   try:self.vm_cleanup(state)
   except Exception:pass
if __name__=='__main__':
 from backend import Manager
 m=Manager(pathlib.Path(sys.argv[2]));h=HostNetwork(m);h.watch(m.get(sys.argv[3]),sys.argv[4])
