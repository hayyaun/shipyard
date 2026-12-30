"""Shipyard optional IPC client tests; no Docker or real Dwork mutations."""
import json
from pathlib import Path
import shutil
import subprocess
import tomllib
import unittest

ROOT=Path(__file__).resolve().parents[1]
PANEL=(ROOT/'shipyard/panel.luau').read_text()

def section(a,b):
    return PANEL[PANEL.index(a):PANEL.index(b,PANEL.index(a))]

@unittest.skipUnless(shutil.which('luajit'), 'LuaJIT optional test runner')
class PanelIPC(unittest.TestCase):
    def lua(self,code):
        p=subprocess.run(['luajit','-'],input=code,text=True,capture_output=True,timeout=10)
        self.assertEqual(p.returncode,0,p.stdout+p.stderr)

    def test_reference_transport_checks_correlation_timeout_and_no_idle_reads(self):
        self.lua(r'''
local mode, now, callbacks, reads = "ok",0,0,0
local id="0123456789abcdef0123456789abcdef"
local response={version=1,id=id,ok=true,result={available=true}}
local noctalia={
 getenv=function() return "/run/user/1000" end,
 nowMs=function() return now end,
 fileExists=function() return mode~="timeout" end,
 removeFile=function() return true end,
 json={encode=function(req) assert(req.id==id and req.version==1);return "payload" end,decode=function() return response end},
 readFileAsync=function(path,cb) reads=reads+1;assert(path~="/proc/sys/kernel/random/uuid");cb("response");return true end,
 runAsync=function(args,cb) if args[1]=="cat" then assert(args[2]=="/proc/sys/kernel/random/uuid");cb({exitCode=0,stdout="01234567-89ab-cdef-0123-456789abcdef\n"});return true end;assert(args[1]=="noctalia" and args[3]=="plugin" and args[4]=="hayyaun/dwork:service");cb({exitCode=mode=="absent" and 1 or 0});return true end,
}
'''+section('local workspaceIpc =','-- Noctalia panels require')+r'''
local function callback(result,err)
 callbacks=callbacks+1
 if mode=="ok" then assert(result.available and not err)
 elseif mode=="absent" then assert(err.code=="unavailable")
 elseif mode=="invalid" then assert(err.code=="invalid_response")
 else assert(err.code=="timeout") end
end
assert(workspaceIpc.request("capabilities",{},callback));assert(callbacks==1 and not workspaceIpc.busy())
mode="absent"; workspaceIpc.request("capabilities",{},callback);assert(callbacks==2)
mode="invalid";response.id="wrong";workspaceIpc.request("capabilities",{},callback);assert(callbacks==3)
mode="timeout";workspaceIpc.request("capabilities",{},callback);assert(callbacks==3 and workspaceIpc.busy())
now=36000;workspaceIpc.tick();assert(callbacks==4 and not workspaceIpc.busy())
local before=reads;workspaceIpc.tick();assert(reads==before)
''')

    def test_capability_gate_and_optional_podman(self):
        self.lua(r'''
local engine, calls = "docker",0
local reply={plugin="hayyaun/dwork",version=1,available=true,external_enabled=true,
 methods={"workspaces.list","workspaces.scan","workspaces.add","operation.start","operation.status","operation.answer"},
 actions={"start","switch","stop","lock","unlock"}}
local err
local function getSnapshot() return {daemon=engine} end
local function tr(k) return k end
local function ipcError(e,k) return e.code end
local function ipcRequest(method,params,cb) assert(method=="capabilities");calls=calls+1;cb(reply,err) end
'''+section('local function probeDwork','local function sameWorkspace')+r'''
local function probe()
 local result
 probeDwork(function() result="ready" end,function(reason) result=reason end)
 return result
end
assert(probe()=="ready")
reply.external_enabled=false;assert(probe()=="workspaces.ipc_disabled")
reply.external_enabled=true;reply.available=false;assert(probe()=="workspaces.minimum_version")
reply.available=true;reply.methods={};assert(probe()=="workspaces.ipc_incompatible")
reply.version=2;assert(probe()=="workspaces.ipc_incompatible")
err={code="unavailable"};assert(probe()=="unavailable")
local previous=calls;engine="podman";assert(probe()=="workspaces.docker_only" and calls==previous)
''')

    def test_lifecycle_confirmations_and_recovery(self):
        self.lua(r'''
local workspaceNative, workspaceNativePolling, workspacePanelOpen = nil,false,true
local workspaceNotice, workspacePromptAnswering, workspaceNativeStarting
local workspaceSample, workspaceCompatible, workspaceOperationUnknown = false,true,false
local PREVIEW_ONLY, pending, calls, renders, refreshes, commands = false,nil,{},0,0,0
local function tr(key) return key end
local function ipcError(err,key) return err and err.code or key end
local function getSnapshot() return {daemon="docker",busy=false} end
local function ipcRequest(method,params,cb) table.insert(calls,{method,params});pending=cb;return true end
local function render() renders=renders+1 end
local function refreshWorkspaces(force) assert(force);refreshes=refreshes+1 end
local function sendCommand(action) assert(action=="refresh");commands=commands+1 end
'''+section('local ipcActions =','local function renderNativeOperation()')+r'''
local function respond(data,err) local cb=pending;pending=nil;cb(data,err) end
local function last() return calls[#calls][1],calls[#calls][2] end
startWorkspaceNative("up","demo")
local method,p=last();assert(method=="operation.start" and p.action=="start" and p.workspace=="demo" and p.confirmed==true)
respond({id="x",name="demo",action="start",running=true})
assert(workspaceNative.running and workspaceNative.action=="up" and last()=="operation.status")
respond({id="x",name="demo",action="start",running=true,prompt={id="consent",prompt="Review plan",pending=true}})
assert(workspaceNative.prompt.id=="consent" and workspaceNativePolling)
local status=pending; answerWorkspacePrompt(false); local answer=pending
method,p=last();assert(method=="operation.answer" and p.operation_id=="x" and p.prompt_id=="consent" and p.approve==false)
local n=#calls;answerWorkspacePrompt(true);assert(#calls==n)
answer({answered=true});status({id="x",name="demo",action="start",running=false,exit_code=0,output="Cancelled; nothing changed."})
assert(not workspaceNative.running and refreshes==1 and commands==1)
workspaceNative=nil;workspaceNativePolling=false
startWorkspaceNative("down","demo");method,p=last();assert(p.action=="stop")
respond(nil,{code="timeout"});assert(last()=="operation.status" and workspaceOperationUnknown)
local count=#calls;startWorkspaceNative("down","demo");assert(#calls==count)
respond({id="z",name="demo",action="stop",running=true});assert(workspaceNative.running and not workspaceOperationUnknown)
respond(nil,{code="timeout"});assert(not workspaceNative.running and workspaceNative.exit_code==nil and workspaceOperationUnknown)
workspaceNative=nil;pollWorkspaceNative();respond({running=false});assert(not workspaceOperationUnknown)
pollWorkspaceNative();respond({running=false,exit_code=1,error="Corrupt"});assert(workspaceOperationUnknown)
local count=#calls;startWorkspaceNative("up","demo");assert(#calls==count)
''')

    def test_scan_registration_and_stale_reply(self):
        self.lua(r'''
local workspaceScan, workspaceNative, workspaceSample, workspaceNativeStarting
local workspaceCompatible,workspaceNativePolling,workspaceOperationUnknown=true,false,false
local workspaceScanGeneration=0
local workspaceSearch, workspaceNotice = "old filter", nil
local pending, refreshes, renders = nil, 0, 0
local function tr(key) return key end
local function getSnapshot() return {daemon="docker",busy=false} end
local function ipcError(err,key) return err and err.message or key end
local function ipcRequest(method,params,cb) assert(method=="workspaces.add" and params.confirmed and params.path);pending=cb;return true end
local function refreshWorkspaces(force) assert(force);refreshes=refreshes+1 end
local function render() renders=renders+1 end
'''+section('local function addScanCandidate(path)','function onWorkspaceScanRoot')+r'''
local function begin(rows)
 workspaceScanGeneration=workspaceScanGeneration+1
 workspaceScan={rows=rows,loading=false}; pending=nil
end
begin({{path="/alpha"},{path="/beta"}})
addScanCandidate("/alpha");assert(workspaceScan.adding=="/alpha")
pending({registered=true});assert(workspaceScan and #workspaceScan.rows==1)
assert(workspaceScan.rows[1].path=="/beta" and refreshes==1 and workspaceSearch=="old filter")
addScanCandidate("/beta");pending(nil,{message="registration rejected"})
assert(#workspaceScan.rows==1 and workspaceScan.error=="registration rejected" and refreshes==1)
addScanCandidate("/beta");pending({registered=true})
assert(not workspaceScan and workspaceSearch=="" and workspaceNotice=="workspaces.added" and refreshes==2)
begin({{path="/gamma"}});addScanCandidate("/gamma");local stale=pending
begin({{path="/new"}});stale({registered=true});assert(workspaceScan.rows[1].path=="/new" and refreshes==2)
workspaceOperationUnknown=true;addScanCandidate("/new");assert(not pending)
''')
    def test_workspace_icon_uses_optional_metadata(self):
        self.lua(r'''
local ui={image=function(p)return {kind="image"}end,glyph=function(p)return {kind="glyph"}end}
local noctalia={fileExists=function()return true end}
'''+section('local function workspaceIcon(w)','local function workspaceCard')+r'''
assert(workspaceIcon({path="/w"}).kind=="glyph")
assert(workspaceIcon({path="/w",display={icon="/w/icon.svg"}}).kind=="image")
assert(workspaceIcon({path="/w",display={icon="/other/icon.svg"}}).kind=="glyph")
assert(workspaceIcon({path="/w",display={icon="/w/../icon.svg"}}).kind=="glyph")
''')


    def test_full_panel_cache_fast_list_metrics_and_unavailable_fallback(self):
        # The panel uses only simple Luau interpolation and += notation beyond
        # this LuaJIT harness; mechanically translate those syntax forms.
        import re
        def interpolation(match):
            pieces=re.split(r'(\{[^{}]+\})',match[1])
            return '('+' .. '.join('tostring('+p[1:-1]+')' if p.startswith('{') else json.dumps(p,ensure_ascii=False) for p in pieces if p)+')'
        code=re.sub(r'`([^`]+)`',interpolation,PANEL)
        code=re.sub(r'\b(\w+)\s*\+=\s*1',r'\1 = \1 + 1',code)
        self.lua(r'''
local queue, files, payloads, response, tree = {}, {}, {}, {}, nil
local requests, nextid, daemon, available = 0,0,"docker",true
local function row(name,running)
 return {name=name,path="/projects/"..name,status="containers",directory_available=true,
   temporary_locked=false,containers={running=running,total=1},tasks={running=0,unresolved=0},members={}}
end
local function snapshot(rows) return {schema_version=1,scope="registered",workspaces=rows,docker={available=true}} end
local cache={workspace_status_cache=snapshot({row("cached",0)})}
function table.clone(x) local y={}; for k,v in pairs(x) do y[k]=v end;return y end
local function capability(enabled)
 return {plugin="hayyaun/dwork",version=1,available=true,external_enabled=enabled,
  methods={"workspaces.list","workspaces.scan","workspaces.add","operation.start","operation.status","operation.answer"},
  actions={"start","switch","stop","lock","unlock"}}
end
noctalia={
 tr=function(k,p) if k=="workspaces.container_usage" then return p.cpu.." "..p.ram end;return k end,
 getSetting=function()return true end,getConfig=function()return {}end,
 getenv=function()return "/runtime" end, nowMs=function()return 1000 end,
 setUpdateInterval=function()end,
 string={trim=function(s)return s:match("^%s*(.-)%s*$")end},
 json={encode=function(req) payloads[req.id]=req;return req.id end,
  decode=function(raw)return response[raw] end},
 readFileAsync=function(path,cb)
  assert(path~="/proc/sys/kernel/random/uuid");cb(files[path])
  return true
 end,
 runAsync=function(args,cb)
  if args[1]=="cat" then assert(args[2]=="/proc/sys/kernel/random/uuid");nextid=nextid+1;cb({exitCode=0,stdout=string.format("%032x",nextid)});return true end
  assert(args[1]=="noctalia" and args[4]=="hayyaun/dwork:service")
  requests=requests+1
  if not available then cb({exitCode=1});return true end
  local req=payloads[args[7]];assert(req and req.version==1)
  queue[#queue+1]=req
  cb({exitCode=0});return true
 end,
 fileExists=function(path)return files[path]~=nil end,
 removeFile=function(path)files[path]=nil;return true end,
 state={get=function(k)if k=="shipyard_snapshot" and daemon=="podman" then return {daemon="podman",available=true,active=true,busy=false,globalStats={},pods={},stacks={},containers={},images={},volumes={},networks={}} end;return cache[k] end,
 set=function(k,v)cache[k]=v end,watch=function()end},
}
ui=setmetatable({}, {__index=function(_,kind)
 return function(props,children)return {kind=kind,props=props,children=children or {}}end
end})
local frameTicks,secondTicks=false,false
panel={render=function(root)tree=root end,close=function()end,setWantsSecondTicks=function(v)secondTicks=v end,setNeedsFrameTick=function(v)frameTicks=v end}
local function find(node,kind,field,value)
 if node.kind==kind and node.props[field]==value then return node end
 for _,child in ipairs(node.children) do local f=find(child,kind,field,value);if f then return f end end
end
local function take(method)
 for i,job in ipairs(queue)do if job.method==method then table.remove(queue,i);return job end end
 error("Missing request: "..method)
end
local function reply(job,result)
 response[job.id]={version=1,id=job.id,ok=true,result=result}
 files["/runtime/hayyaun-dwork-ipc-v1/"..job.id..".json"]=job.id
 assert(frameTicks and secondTicks);update()
end
assert(loadstring('''+json.dumps(code,ensure_ascii=False)+r'''))()
onOpen("sample");assert(#queue==0)
onClose();onOpen("workspaces")
assert(find(tree,"label","text","cached"))
reply(take("capabilities"),capability(true))
reply(take("operation.status"),{running=false})
local inventory=take("workspaces.list");assert(inventory.params.metrics==false)
reply(inventory,snapshot({row("actual",1)}))
assert(find(tree,"label","text","actual"))
local metrics=take("workspaces.list");assert(metrics.params.metrics==true)
local measured=row("actual",1);measured.container_metrics={sampled_containers=1,cpu_percent=2,memory_bytes=1048576}
reply(metrics,snapshot({measured}))
assert(find(tree,"label","text","2.0% 1.0 MiB"))
assert(not frameTicks and not secondTicks)
onClose(); local n=requests; onOpen("containers");assert(requests==n)
onClose();available=false;onOpen("workspaces");assert(find(tree,"label","text","workspaces.ipc_missing"))
onClose();daemon="podman";local n=requests;onOpen("pods");assert(requests==n)
''')

class Manifest(unittest.TestCase):
    def test_optional_dependencies_and_no_direct_transport(self):
        manifest=tomllib.loads((ROOT/'shipyard/plugin.toml').read_text())
        self.assertNotIn('dwork',manifest['dependencies'])
        self.assertNotIn('python3',manifest['dependencies'])
        self.assertEqual(manifest['plugin_api'],63)
        self.assertFalse((ROOT/'shipyard/workspace_runner.py').exists())
        for file in ('panel.luau','service.luau','plugin.toml'):
            code=(ROOT/'shipyard'/file).read_text()
            for forbidden in ('workspace_runner.py','dwork_source_entry','"python3"',' list --json',' scan --json'):
                self.assertNotIn(forbidden,code)
    def test_stock_service_and_config_remain_unchanged(self):
        # Stock service has no Dwork plugin dependency or IPC dispatch.
        self.assertNotIn('hayyaun/dwork',(ROOT/'shipyard/service.luau').read_text())
        manifest=tomllib.loads((ROOT/'shipyard/plugin.toml').read_text())
        self.assertEqual({s['key'] for s in manifest['setting']},
                         {'daemon_type','compose_scan_dirs','refresh_interval','confirm_destructive'})
