#!/usr/bin/env python3
"""Minimal headless coding agent (xAI chat completions + tools) for the agent-text ablation.

usage: agent.py <worktree> <task-file> <log.jsonl> [--profile docs/agents/web-engineer.md]
Reads XAI_API_KEY from the environment; never prints it. Tool commands run with no secrets in env.
"""
import json, os, re, subprocess, sys, time, urllib.request

MODEL = os.environ.get('AGENT_MODEL', 'grok-4.20-0309-non-reasoning')
MAX_TURNS = 40
wt, task_file, log_path = sys.argv[1], sys.argv[2], sys.argv[3]
profile = sys.argv[sys.argv.index('--profile') + 1] if '--profile' in sys.argv else None
wt = os.path.realpath(wt)
log = open(log_path, 'a')
def emit(**kw): log.write(json.dumps({'t': round(time.time(), 2), **kw}) + '\n'); log.flush()

def safe(p):
    full = os.path.realpath(os.path.join(wt, p))
    if full != wt and not full.startswith(wt + os.sep): raise ValueError('path outside repo')
    return full

ALLOW = re.compile(r'^(npm run (build|lint|lint:blog|check|check:landing|check:rules|test:checks|test:server)'
                   r'|npx (tsc|oxlint)( [\w ./:=-]*)?|git (status|diff|log|show)( [\w ./:=~^-]*)?'
                   r'|node scripts/[\w/.-]+\.mjs( [\w ./:=-]*)?|ls( [\w ./-]*)?|wc( [\w ./-]*)?)$')
ENV = {'PATH': os.environ['PATH'], 'HOME': '/tmp', 'AGENT_TEXT_EVAL': '1', 'CI': '1', 'NO_COLOR': '1'}

def tool(name, a):
    if name == 'list_dir':
        p = safe(a.get('path', '.')); emit(ev='list', path=os.path.relpath(p, wt))
        return '\n'.join(sorted(e + ('/' if os.path.isdir(os.path.join(p, e)) else '') for e in os.listdir(p) if e not in ('.git', 'node_modules')))
    if name == 'read_file':
        p = safe(a['path']); emit(ev='open', path=os.path.relpath(p, wt))
        lines = open(p, errors='replace').read().split('\n')
        off = max(int(a.get('offset', 1)), 1); lim = int(a.get('limit', 400))
        return '\n'.join(f'{i}|{l}' for i, l in enumerate(lines[off - 1:off - 1 + lim], off)) or '(empty)'
    if name == 'search':
        cmd = ['rg', '-n', '--max-count', '20', '-g', '!node_modules', '-g', '!dist', a['pattern'], safe(a.get('path', '.'))]
        if a.get('glob'): cmd[1:1] = ['-g', a['glob']]
        out = subprocess.run(cmd, capture_output=True, text=True, timeout=60).stdout.replace(wt + '/', '')
        emit(ev='search', pattern=a['pattern'], hits=sorted({l.split(':', 1)[0] for l in out.splitlines() if ':' in l}))
        return out[:12000] or '(no matches)'
    if name == 'write_file':
        p = safe(a['path']); os.makedirs(os.path.dirname(p), exist_ok=True)
        open(p, 'w').write(a['content']); emit(ev='write', path=os.path.relpath(p, wt)); return 'ok'
    if name == 'replace_in_file':
        p = safe(a['path']); s = open(p).read(); emit(ev='edit', path=os.path.relpath(p, wt))
        if s.count(a['old']) != 1: return f"error: old text found {s.count(a['old'])} times (need exactly 1)"
        open(p, 'w').write(s.replace(a['old'], a['new'])); return 'ok'
    if name == 'run':
        c = a['command'].strip()
        if not ALLOW.match(c): emit(ev='run_denied', cmd=c); return 'denied: allowed are npm run <build|lint|lint:blog|check|check:landing|check:rules|test:checks|test:server>, npx tsc/oxlint, git status/diff/log/show, node scripts/*.mjs, ls, wc'
        emit(ev='run', cmd=c)
        try: r = subprocess.run(c, shell=True, cwd=wt, env=ENV, capture_output=True, text=True, timeout=420)
        except subprocess.TimeoutExpired: return 'timeout'
        out = (r.stdout + r.stderr); return f'exit {r.returncode}\n' + (out[-8000:] if len(out) > 8000 else out)
    return 'unknown tool'

def fn(name, desc, props, req):
    return {'type': 'function', 'function': {'name': name, 'description': desc, 'parameters': {'type': 'object', 'properties': props, 'required': req}}}
S = {'type': 'string'}; I = {'type': 'integer'}
TOOLS = [fn('list_dir', 'List a directory (relative to repo root).', {'path': S}, []),
         fn('read_file', 'Read a text file with line numbers.', {'path': S, 'offset': I, 'limit': I}, ['path']),
         fn('search', 'ripgrep regex search.', {'pattern': S, 'path': S, 'glob': S}, ['pattern']),
         fn('write_file', 'Create or overwrite a file.', {'path': S, 'content': S}, ['path', 'content']),
         fn('replace_in_file', 'Replace one exact occurrence of old with new.', {'path': S, 'old': S, 'new': S}, ['path', 'old', 'new']),
         fn('run', 'Run an allowed shell command in the repo root.', {'command': S}, ['command'])]

sysmsg = ('You are a coding agent working in a git checkout. Use the tools to inspect the repo, make the change, '
          'and verify it. Do not commit. When finished, reply with a short summary and no tool call.')
if os.path.exists(os.path.join(wt, 'AGENTS.md')):
    sysmsg += '\n\n# Project instructions (AGENTS.md)\n' + open(os.path.join(wt, 'AGENTS.md')).read()
if profile and os.path.exists(os.path.join(wt, profile)):
    sysmsg += f'\n\n# Your role profile ({profile})\n' + open(os.path.join(wt, profile)).read()
emit(ev='start', model=MODEL, system_bytes=len(sysmsg.encode()))
msgs = [{'role': 'system', 'content': sysmsg}, {'role': 'user', 'content': open(task_file).read()}]

def call(body):
    req = urllib.request.Request('https://api.x.ai/v1/chat/completions', data=json.dumps(body).encode(),
        headers={'Authorization': 'Bearer ' + os.environ['XAI_API_KEY'], 'Content-Type': 'application/json'})
    for attempt in range(4):
        try: return json.load(urllib.request.urlopen(req, timeout=300))
        except Exception as e: emit(ev='api_error', err=str(e)[:200]); time.sleep(5 * (attempt + 1))
    raise SystemExit('api failed')

usage = {'prompt': 0, 'completion': 0}
nudged = False
for turn in range(MAX_TURNS):
    r = call({'model': MODEL, 'messages': msgs, 'tools': TOOLS})
    u = r.get('usage', {}); usage['prompt'] += u.get('prompt_tokens', 0); usage['completion'] += u.get('completion_tokens', 0)
    m = r['choices'][0]['message']; msgs.append({k: v for k, v in m.items() if k in ('role', 'content', 'tool_calls')})
    if not m.get('tool_calls'):
        wrote = any(e in open(log_path).read() for e in ('"ev": "write"', '"ev": "edit"'))
        if not wrote and not nudged:
            # Same nudge in every condition: some models narrate a change instead of making it.
            nudged = True; emit(ev='nudge')
            msgs.append({'role': 'user', 'content': 'No file in the repo has changed yet. Make the change with write_file or replace_in_file, run the checks, then reply with your summary.'})
            continue
        emit(ev='done', turns=turn + 1, summary=(m.get('content') or '')[:2000], usage=usage); break
    for tc in m['tool_calls']:
        try: out = tool(tc['function']['name'], json.loads(tc['function']['arguments'] or '{}'))
        except Exception as e: out = f'error: {e}'
        msgs.append({'role': 'tool', 'tool_call_id': tc['id'], 'content': str(out)[:15000]})
else:
    emit(ev='done', turns=MAX_TURNS, summary='(turn limit)', usage=usage)
