import pathlib,tempfile,unittest,json
from unittest.mock import patch
import sys
sys.path.insert(0,str(pathlib.Path(__file__).parents[1]))
from backend import Manager
class Distribution(unittest.TestCase):
 def test_fresh_install_has_only_blank_netinfo_and_unique_references(self):
  with tempfile.TemporaryDirectory() as a,tempfile.TemporaryDirectory() as c:
   m=Manager(pathlib.Path(a));n=Manager(pathlib.Path(c))
   p=m.profiles();self.assertEqual(len(p),1);self.assertEqual(p[0]['name'],'Netinfo')
   self.assertEqual(p[0]['username'],'');self.assertNotIn('password',p[0]);self.assertFalse(p[0]['local_access'])
   self.assertEqual((p[0]['host'],p[0]['pin'],p[0]['routes']), ('','',[]))
   self.assertNotEqual(p[0]['account'],n.profiles()[0]['account'])
 def test_blank_credentials_fail_before_network_or_runtime(self):
  with tempfile.TemporaryDirectory() as d:
   m=Manager(pathlib.Path(d));p=m.profiles()[0]
   with patch.object(m,'status',side_effect=AssertionError('runtime accessed')),patch.object(m,'observe_pin',side_effect=AssertionError('network accessed')):
    with self.assertRaisesRegex(ValueError,'配置账号和密码'):m.connect(p['id'])
 def test_missing_keychain_password_gives_configuration_prompt(self):
  with tempfile.TemporaryDirectory() as d:
   m=Manager(pathlib.Path(d));p=m.profiles()[0];p['username']='colleague'
   with patch.object(m,'get',return_value=p),patch.object(m,'has_credentials',return_value=False),patch.object(m,'status',side_effect=AssertionError('runtime accessed')):
    with self.assertRaisesRegex(ValueError,'配置账号和密码'):m.connect(p['id'])
