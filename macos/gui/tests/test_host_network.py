import importlib.util,pathlib,unittest
spec=importlib.util.spec_from_file_location('host_network',pathlib.Path(__file__).parents[1]/'host_network.py')
h=importlib.util.module_from_spec(spec);spec.loader.exec_module(h)
class Routing(unittest.TestCase):
 def test_private_routes_normalized_and_deduplicated(self):
  self.assertEqual(h.validate_routes(['10.20.0.10','10.20.0.10/32','172.16.8.23/24']),['10.20.0.10/32','172.16.8.0/24'])
 def test_forbids_default_public_ipv6_and_shell_payload(self):
  for route in ['0.0.0.0/0','10.0.0.0/7','8.8.8.8','127.0.0.1','::/0','10.0.0.1; touch /tmp/bad']:
   with self.subTest(route=route),self.assertRaises(ValueError):h.validate_routes([route])
 def test_conflict_with_existing_vpn_or_physical_lan(self):
  table='''Destination Gateway Flags Netif
default 172.25.228.254 UGScg en0
172.16 192.168.7.1 UGSc bridge101
172.25.228/23 link#11 UCS en0
'''
  for routes in [['172.16.0.0/16'],['172.16.0.0/12'],['172.25.228.10/32']]:
   with self.assertRaisesRegex(ValueError,'冲突'):h.check_conflicts(routes,table)
  h.check_conflicts(['10.20.0.10/32'],table)
  h.check_conflicts(['172.16.8.0/24','172.18.0.15/32'],table)
 def test_specific_existing_route_is_not_overridden(self):
  with self.assertRaisesRegex(ValueError,'冲突'):
   h.check_conflicts(['172.16.8.0/24'],'172.16.8.42 192.168.7.1 UGHS bridge101')
 def test_connected_parent_and_other_vpn_parent_remain_protected(self):
  for line in ['172.16 link#11 UCS en0','172.16 192.168.64.2 UGSc bridge102','172.16 10.0.0.1 UGSc utun4']:
   with self.subTest(line=line),self.assertRaisesRegex(ValueError,'冲突'):
    h.check_conflicts(['172.16.8.0/24'],line)
 def test_root_script_has_only_explicit_routes_and_lease_cleanup(self):
  s=h.root_script(['10.20.0.10/32'],'192.168.64.2',pathlib.Path('/tmp/lease path'),'12345678-1234-1234-1234-123456789abc')
  self.assertIn('/sbin/route -n add -net 10.20.0.10/32 192.168.64.2',s)
  self.assertIn('cleanup',s);self.assertNotIn('networksetup',s);self.assertNotIn('0.0.0.0/0',s)
 def test_root_script_rejects_invalid_gateway_or_token(self):
  for gateway,token in [('1.1.1.1','12345678-1234-1234-1234-123456789abc'),('192.168.64.2','x;touch /tmp/bad')]:
   with self.assertRaises(ValueError):h.root_script(['10.1.1.1'],'%s'%gateway,pathlib.Path('/tmp/lease'),token)
if __name__=='__main__':unittest.main()

class LeaseLifecycle(unittest.TestCase):
 def setUp(self):
  import tempfile
  self.temp=tempfile.TemporaryDirectory();self.root=pathlib.Path(self.temp.name)
  self.state=self.root/'routes.json';self.state.write_text('{}')
  self.fake=self.root/'route'
  self.fake.write_text('''#!/Library/Frameworks/Python.framework/Versions/3.13/bin/python3
import sys,json,pathlib
p=pathlib.Path(__file__).with_name('routes.json');state=json.loads(p.read_text());a=sys.argv[1:];verb=a[1];net=a[3]
if verb=='add':
 if net in state:sys.exit(1)
 state[net]=a[4]
elif verb=='get':
 if net not in state:sys.exit(1)
 print('gateway: '+state[net]);sys.exit(0)
elif verb=='delete':state.pop(net,None)
p.write_text(json.dumps(state))
''');self.fake.chmod(0o700)
  self.launcher=self.root/'launchctl'
  self.launcher.write_text('''#!/Library/Frameworks/Python.framework/Versions/3.13/bin/python3
import subprocess,sys
if sys.argv[1]=='submit':
 cmd=sys.argv[sys.argv.index('--')+1:]
 subprocess.Popen(cmd,stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,start_new_session=True)
''');self.launcher.chmod(0o700)
  self.token='12345678-1234-1234-1234-123456789abc';self.lease=self.root/'lease';self.lease.touch();self.ready=self.root/'ready'
 def tearDown(self):self.lease.unlink(missing_ok=True);self.temp.cleanup()
 def script(self,routes):
  import shlex
  return h.root_script(routes,'192.168.64.2',self.lease,self.token).replace('/sbin/route',shlex.quote(str(self.fake))).replace('/bin/launchctl',shlex.quote(str(self.launcher))).replace('/var/run/huawei-vpn-'+self.token+'.ready',str(self.ready))
 def wait_cleanup(self):
  import time
  for _ in range(50):
   if not self.ready.exists():return
   time.sleep(.1)
  self.fail('lease cleanup did not finish')
 def test_normal_disconnect_cleans_only_owned_route(self):
  import subprocess,json
  self.state.write_text(json.dumps({'10.9.0.0/16':'192.168.7.1'}))
  subprocess.run(['/bin/sh','-c',self.script(['10.20.0.10/32'])],check=True,capture_output=True)
  self.assertTrue(self.ready.exists());self.lease.unlink();self.wait_cleanup()
  self.assertEqual(json.loads(self.state.read_text()),{'10.9.0.0/16':'192.168.7.1'})
 def test_partial_install_failure_rolls_back_without_deleting_conflict(self):
  import subprocess,json
  self.state.write_text(json.dumps({'10.20.22.0/24':'192.168.7.1'}))
  r=subprocess.run(['/bin/sh','-c',self.script(['10.20.0.10/32','10.20.22.0/24'])],capture_output=True)
  self.assertNotEqual(r.returncode,0)
  self.assertEqual(json.loads(self.state.read_text()),{'10.20.22.0/24':'192.168.7.1'})
 def test_cleanup_preserves_route_changed_by_other_application(self):
  import subprocess,json
  subprocess.run(['/bin/sh','-c',self.script(['10.20.0.10/32'])],check=True,capture_output=True)
  self.state.write_text(json.dumps({'10.20.0.10/32':'192.168.7.1'}))
  self.lease.unlink();self.wait_cleanup()
  self.assertEqual(json.loads(self.state.read_text()),{'10.20.0.10/32':'192.168.7.1'})
