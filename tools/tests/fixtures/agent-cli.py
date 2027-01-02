#!/usr/bin/python3
"""Offline peers for Claude Code stream-json and OpenCode ACP. No shell or model."""
import sys, json

def recv():
    return json.loads(input())

def send(**data):
    print(json.dumps(data), flush=True)

def rpc(i, **data):
    send(jsonrpc='2.0', id=i, result=data)

def acp(method):
    msg = recv()
    assert msg['method'] == method and msg['jsonrpc'] == '2.0'
    return msg['params']

def should_fail(text):
    assert '\nCurrent request:\n' in text
    if 'test-recovery' not in text:
        return 'test-error' in text
    assert text.count('test-error') == 1
    assert 'Conversation history' in text and '> User: test-error' in text
    assert text.count('> [') == 1 and '[Ended ' not in text and text.count(': [Failed: Login needed]') == 1
    assert text.endswith('Current request:\ntest-recovery')
    return False

session = '44ed2cd2-5383-4e05-9a74-6a9054991400'
if 'acp' in sys.argv:
    assert acp('initialize')['protocolVersion'] == 1
    rpc(1, protocolVersion=1, agentCapabilities={'loadSession':True})
    req = recv()
    bridge = req['params']['mcpServers']
    resumed = req['method'] == 'session/load'
    def update(text):
        send(jsonrpc='2.0', method='session/update', params={'sessionId':session,
             'update':{'sessionUpdate':'agent_message_chunk','content':{'type':'text','text':text}}})
    if resumed:
        assert req['params']['sessionId'] == session
        update('ignored replay')
    else:
        assert req['method'] == 'session/new'
    rpc(2, sessionId=session)
    assert acp('session/set_model')['modelId'] == 'fixture/test'
    rpc(3)
    prompt = acp('session/prompt')
    text = prompt['prompt'][0]['text']
    if 'test-first' in text:
        assert bridge[0]['name'] == 'richer_task' and bridge[0]['command'] == '/usr/bin/nc'
        assert bridge[0]['args'][0] == '-U' and 'richer_skill' in text
    assert 'test-' in text and 'Answer' not in text
    if should_fail(text):
        send(jsonrpc='2.0', id=4,error={'code':-1,'message':'Login needed'})
        sys.exit()
    if 'test-live' in text:
        extra = recv()
        assert extra['method'] == 'session/prompt' and extra['params']['sessionId'] == session
        assert extra['params']['prompt'][0]['text'] == 'addition'
        if 'reject' in text:
            send(jsonrpc='2.0',id=extra['id'],error={'code':-1,'message':'busy'})
            update('first')
            rpc(4,stopReason='end_turn')
            sys.exit()
        update('first')
        rpc(4,stopReason='end_turn')
        update(' plus')
        rpc(extra['id'],stopReason='end_turn')
        sys.exit()
    update('Ans')
    if not resumed:
        send(jsonrpc='2.0',id=33,method='session/request_permission',params={
          'sessionId':session,'toolCall':{'title':'fixture','rawInput':{'command':'sample'}},
          'options':[{'kind':'allow_always','optionId':'all'},{'kind':'allow_once','optionId':'once'}]})
        assert recv()['result']['outcome']['optionId'] == 'once'
    update('wer')
    rpc(4,stopReason='end_turn')
else:
    assert '--model=fixture/test' in sys.argv and '--permission-prompt-tool' in sys.argv
    assert recv()['request']['subtype'] == 'initialize'
    send(type='control_response',response={'subtype':'success','request_id':'init','response':{}})
    msg = recv()
    text = msg['message']['content'][0]['text']
    if 'test-first' in text:
        config = json.loads(sys.argv[sys.argv.index('--mcp-config') + 1])
        bridge = config['mcpServers']['richer_task']
        assert bridge['command'] == '/usr/bin/nc' and bridge['args'][0] == '-U' and 'richer_skill' in text
    assert 'test-' in text and 'Answer' not in text
    if should_fail(text):
        send(type='result', subtype='success',is_error=True,result='Login needed')
        sys.exit()
    send(type='system',subtype='init',session_id=session,model='claude-resolved')
    if 'test-live' in text:
        extra = recv()
        assert '--replay-user-messages' in sys.argv
        assert extra['type']=='user' and extra['message']['content'][0]['text']=='addition'
        if 'reject' in text:
            send(type='result',subtype='success',result='first',session_id=session)
            sys.exit()
        send(type='user',uuid=extra['uuid'],message=extra['message'],isReplay=True)
        send(type='result',subtype='success',result='first plus',session_id=session)
        sys.exit()
    send(type='stream_event',event={'type':'content_block_delta','delta':{'type':'text_delta','text':'Ans'}})
    if '--resume' in sys.argv:
        assert session in sys.argv
    else:
        send(type='control_request',request_id='x',request={'subtype':'can_use_tool','tool_name':'fixture','input':{'command':'sample'}})
        if recv()['response']['response']['behavior'] != 'allow': sys.exit(1)
    send(type='result',subtype='success',result='Answer',session_id=session)
