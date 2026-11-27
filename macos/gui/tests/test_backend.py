import importlib.util,pathlib,tempfile,unittest,uuid,json
from unittest.mock import patch,MagicMock
spec=importlib.util.spec_from_file_location('backend',pathlib.Path(__file__).parents[1]/'backend.py')
b=importlib.util.module_from_spec(spec);spec.loader.exec_module(b)
class Profiles(unittest.TestCase):
 def setUp(self):
  self.tmp=tempfile.TemporaryDirectory();self.m=b.Manager(pathlib.Path(self.tmp.name),seed=False)
  self.credentials=patch.object(b.Manager,'has_credentials',return_value=True);self.credentials.start();self.addCleanup(self.credentials.stop)
  self.p=dict(id=str(uuid.uuid4()),name='MTWLY',host='vpn.example.com',port=443,username='alice',pin='pin-sha256:'+'A'*43+'=',service='org.univpn-connect.accounts',account=str(uuid.uuid4()),homepage='https://10.20.0.10/')
 def tearDown(self):self.tmp.cleanup()
 def save(self,p):
  with patch.object(self.m,'running',return_value=False):return self.m.save(p)
 def test_opening_list_never_connects_or_reads_password(self):
  self.save(self.p)
  with patch.object(b.subprocess,'run',side_effect=AssertionError('unexpected external action')):
   self.assertEqual(len(self.m.profiles()),1)
 def test_profiles_are_isolated(self):
  a=self.save(self.p);p=dict(self.p,id=str(uuid.uuid4()),name='Netinfo');c=self.save(p)
  self.assertNotEqual(a['local_port'],c['local_port']);self.assertNotEqual(b.container(a),b.container(c))
  self.assertEqual(len(self.m.profiles()),2)
 def test_edit_keeps_port_and_credentials_reference(self):
  a=self.save(self.p);a['name']='renamed';a['local_port']=99;c=self.save(a)
  self.assertEqual(c['local_port'],10890);self.assertEqual(c['account'],self.p['account'])
 def test_no_plaintext_password_persisted(self):
  self.save(dict(self.p,password='NEVER_WRITE_THIS'))
  self.assertNotIn('NEVER_WRITE_THIS',(self.m.root/'profiles.json').read_text())
  self.assertEqual((self.m.root/'profiles.json').stat().st_mode&0o777,0o600)
 def test_reject_host_template_injection_and_bad_port(self):
  for field,value in [('host','x|&foo'),('host','127.0.0.999'),('port',0),('port',70000),('pin',''),('homepage','javascript:alert(1)')]:
   with self.subTest(field=field),self.assertRaises(ValueError):self.save(dict(self.p,**{field:value}))
 def test_cannot_edit_or_delete_running_profile(self):
  p=self.save(self.p)
  with patch.object(self.m,'running',return_value=True):
   with self.assertRaises(ValueError):self.m.save(p)
   with self.assertRaises(ValueError):self.m.delete(p['id'])
 def test_deleting_one_keeps_other(self):
  a=self.save(self.p);c=self.save(dict(self.p,id=str(uuid.uuid4()),name='Netinfo'))
  with patch.object(self.m,'running',return_value=False),patch.object(self.m,'docker') as d:self.m.delete(a['id'])
  self.assertEqual([x['id'] for x in self.m.profiles()],[c['id']])
 def test_pin_mismatch_never_reads_password_or_starts_container(self):
  p=self.save(self.p)
  with patch.object(self.m,'status',return_value={p['id']:'disconnected'}),patch.object(self.m,'observe_pin',return_value='different'),patch.object(self.m,'password',side_effect=AssertionError('credential accessed')),patch.object(self.m,'docker',side_effect=AssertionError('container started')):
   with self.assertRaisesRegex(ValueError,'指纹'):self.m.connect(p['id'])
 def test_connect_only_selected_profile_and_secret_uses_stdin(self):
  p=self.save(self.p);other=self.save(dict(self.p,id=str(uuid.uuid4()),name='Netinfo'))
  calls=[]
  def docker(*args,**kwargs):
   calls.append(args)
   code=1 if args[:2]==('exec','huawei-test-netinfo') else 0
   return b.subprocess.CompletedProcess(args,code,b'',b'')
  proc=MagicMock();sock=MagicMock();sock.__enter__.return_value.recv.return_value=b'\x05\x00'
  with patch.object(self.m,'status',return_value={}),patch.object(self.m,'observe_pin',return_value=p['pin']),patch.object(self.m,'password',return_value=b'test-secret'),patch.object(self.m,'docker',side_effect=docker),patch.object(b.subprocess,'Popen',return_value=proc),patch.object(b.socket,'create_connection',return_value=sock),patch.object(b.time,'sleep'):
   result=self.m.connect(p['id'])
  self.assertIn('已连接',result['message'])
  self.assertFalse(any(b.container(other) in args for args in calls))
  self.assertFalse(any('test-secret' in str(args) for args in calls))
  proc.stdin.write.assert_called_once_with(b'test-secret\n')
 def test_stop_asks_client_to_logout_before_stopping_only_selected(self):
  p=self.save(self.p);calls=[]
  def docker(*args,**kwargs):
   calls.append(args);return b.subprocess.CompletedProcess(args,1 if 'link' in args else 0,b'',b'')
  with patch.object(self.m,'running',return_value=True),patch.object(self.m,'docker',side_effect=docker):self.m.stop(p['id'])
  self.assertEqual(calls[0],('exec',b.container(p),'pkill','-USR1','-x','expect'))
  self.assertEqual(calls[-1],('stop','-t','5',b.container(p)))
 def test_auth_capacity_failure_cleans_up_and_explains(self):
  p=self.save(self.p)
  def docker(*args,**kwargs):
   if args[0]=='exec' and 'ip' in args:return b.subprocess.CompletedProcess(args,1,b'',b'')
   data=b'[Auth recv][auth master failed][reason = 196613]' if args[0]=='exec' and 'grep' in str(args) else b''
   return b.subprocess.CompletedProcess(args,0,data,b'')
  proc=MagicMock();proc.poll.return_value=1
  with patch.object(self.m,'status',return_value={}),patch.object(self.m,'observe_pin',return_value=p['pin']),patch.object(self.m,'password',return_value=b'test-secret'),patch.object(self.m,'docker',side_effect=docker),patch.object(b.subprocess,'Popen',return_value=proc),patch.object(self.m,'stop') as stop:
   with self.assertRaisesRegex(ValueError,'最大连接数'):self.m.connect(p['id'])
   stop.assert_called_once_with(p['id'])
if __name__=='__main__':unittest.main()
