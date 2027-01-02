#!/usr/bin/python3
"""Local JSONL peer. Never executes commands or opens a network connection."""
import json
import sys

thread = "richer-fixture"
turn = "test-turn"
scope = dict(threadId=thread, turnId=turn)
def send(**fields):
    print(json.dumps(fields), flush=True)

def event(name, **fields):
    send(method=name, params=dict(scope, **fields))

def approval():
    send(id=501, method="item/commandExecution/requestApproval",
         params=dict(scope, itemId="cmd", command="fixture command", cwd="demo"))

def complete():
    event("item/started", item={"type":"mcpToolCall","server":"Demo","tool":"read"})
    event("item/agentMessage/delta", itemId="final", delta="Result")
    event("item/completed", item={"type":"agentMessage","phase":"final_answer","text":"Result","id":"final"})
    event("turn/completed", turn={"id":turn,"status":"completed"})

for line in sys.stdin:
    msg = json.loads(line)
    method = msg.get("method")
    p = msg.get("params",{})
    if method == "initialize":
        send(id=msg["id"],result={})
    elif method in ("thread/start","thread/resume"):
        resume = method == "thread/resume"
        if resume:
            assert p["threadId"] == thread
        assert p["approvalPolicy"] == "on-request" and "approvalsReviewer" not in p
        assert p["sandbox"] in ("read-only","workspace-write")
        writable = p["sandbox"] == "workspace-write"
        ephemeral = p.get("ephemeral",False)
        send(id=msg["id"],result=dict(thread=dict(id=thread),model="codex-resolved",sandbox=dict(type="workspaceWrite" if writable else "readOnly"),
                                      approvalPolicy="on-request",approvalsReviewer="user" if resume else "auto_review"))
    elif method == "review/start":
        assert ephemeral and not writable and p["delivery"] == "inline"
        assert p["target"] == {"type":"custom","instructions":"changes"}
        send(id=msg["id"],result={"turn":{"id":turn}})
        event("item/completed", item={"type":"exitedReviewMode","review":"Reviewed","id":"review"})
        event("turn/completed", turn={"id":turn,"status":"completed"})
    elif method == "turn/start":
        text = p["input"][0]["text"]
        assert "\nCurrent request:\n" in text
        assert p["threadId"] == thread and "Result" not in text
        send(id=msg["id"],result={"turn":{"id":turn}})
        if "test-live" in text:
            continue
        if "fixture-one" in text:
            assert not resume and not ephemeral and not writable
            assert p["input"][-1]["type"] == "skill"
            approval()
        elif "fixture-two" in text:
            assert resume and "fixture-one" not in text and "Conversation history" not in text
            complete()
        elif "fixture-stop" in text:
            approval()
        elif "fixture-write" in text:
            assert not resume and ephemeral and writable
            event("item/started", item=dict(type="fileChange",id="patch",changes=[dict(path="file.txt",kind={"type":"update"},diff="+hello")]))
            send(id=502,method="item/fileChange/requestApproval",params=dict(scope,itemId="patch"))
        else:
            raise ValueError("Unexpected fixture")
    elif msg.get("id") in (501,502):
        assert msg["result"]["decision"] == "accept"
        complete()
    elif method == "turn/steer":
        assert p["threadId"] == thread and p["expectedTurnId"] == turn
        assert p["input"][0]["text"] == "addition"
        if "reject" in text:
            send(id=msg["id"],error={"code":-1,"message":"busy"})
        else:
            send(id=msg["id"],result={"turnId":turn})
        complete()
    elif method == "turn/interrupt":
        assert p == scope
        break
