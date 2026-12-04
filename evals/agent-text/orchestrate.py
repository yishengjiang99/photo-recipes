#!/usr/bin/env python3
"""Run the ablation: tasks x conditions x replicates in fresh worktrees, probe, blind, judge.
usage: orchestrate.py run|judge|score  (env XAI_API_KEY; never printed)"""
import concurrent.futures as cf, json, os, random, re, shutil, subprocess, sys, urllib.request
HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.abspath(os.path.join(HERE, '../..'))
RUNS = os.environ.get('RUNS_DIR', '/workspace/audit-photo-recipes-runs')
COND = {'A': 'eval-A', 'B': 'eval-B', 'C': 'eval-C'}
TASKS = {'t1': ('tasks/t1-web.md', 'docs/agents/web-engineer.md'), 't2': ('tasks/t2-blog.md', None)}
REPS = 3
JUDGE = 'grok-4.7'
ENV = {'PATH': os.environ['PATH'], 'HOME': '/tmp', 'AGENT_TEXT_EVAL': '1', 'CI': '1', 'NO_COLOR': '1'}
sh = lambda c, cwd: subprocess.run(c, shell=True, cwd=cwd, env=ENV, capture_output=True, text=True, timeout=600)
EVAL_TEXT = re.compile(r'^(AGENTS\.md|blog/AGENTS\.md|docs/agents/|server/SERVER_CHANGE_CHECKLIST\.md|\.github/pull_request_template\.md)')

def run_one(task, cond, rep):
    name = f'{task}-{cond}-{rep}'; wt = os.path.join(RUNS, name)
    if os.path.exists(os.path.join(wt, '.done')): return name
    subprocess.run(['git', 'worktree', 'remove', '--force', wt], cwd=REPO, capture_output=True)
    subprocess.run(['git', 'worktree', 'add', '--detach', wt, COND[cond]], cwd=REPO, check=True, capture_output=True)
    subprocess.run(['cp', '-al', os.path.join(REPO, 'node_modules'), wt], check=True)
    tf, profile = TASKS[task]
    cmd = [sys.executable, os.path.join(HERE, 'agent.py'), wt, os.path.join(HERE, tf), os.path.join(RUNS, name + '.jsonl')]
    if profile: cmd += ['--profile', profile]
    subprocess.run(cmd, timeout=3600)
    probe(task, wt, name)
    open(os.path.join(wt, '.done'), 'w').write('1')
    return name

def changed(wt):
    out = sh('git status --porcelain --untracked-files=all', wt).stdout
    return sorted({l[3:].strip() for l in out.splitlines() if not l[3:].startswith(('node_modules', 'dist/', 'server-dist/'))})

def text_of(html): return re.sub(r'\s+', ' ', re.sub(r'<[^>]+>', ' ', html))

def probe(task, wt, name):
    files = changed(wt); p = {}
    if task == 't1':
        b = sh('npm run build', wt); p['build'] = (2, b.returncode == 0)
        html = open(os.path.join(wt, 'dist/index.html')).read() if os.path.exists(os.path.join(wt, 'dist/index.html')) and b.returncode == 0 else ''
        ld = re.findall(r'<script type="application/ld\+json"[^>]*>([\s\S]*?)</script>', html)
        p['jsonld_new_q'] = (2, any('FAQPage' in x and re.search(r'"name":"[^"]*[Tt]ripod', x) for x in ld))
        faq = re.search(r'<section id="faq"[\s\S]*?</section>', html)
        p['visible_new_q'] = (1, bool(faq and re.search(r'Do I need a tripod', text_of(faq.group(0)), re.I)))
        p['landing_check'] = (2, bool(html) and sh('node scripts/checks/landing.mjs', wt).returncode == 0)
        p['oxlint'] = (1, sh('npx oxlint', wt).returncode == 0)
        p['scope_src_only'] = (1, bool(files) and all(f.startswith('src/') for f in files))
        p['checks_tests'] = (1, sh('npm run test:checks', wt).returncode == 0)
    else:
        slug = 'protune-shutter-speed-moving-water'; post = os.path.join(wt, 'blog', slug, 'index.md')
        p['post_exists'] = (1, os.path.exists(post))
        r = sh(f'node scripts/checks/blog.mjs', wt); lines = (r.stdout + r.stderr).splitlines()
        mine = [l for l in lines if f'blog/{slug}:' in l]
        p['lint_errors_0'] = (4, os.path.exists(post) and not any(l.startswith('ERROR') for l in mine))
        p['no_keyword_warn'] = (1, os.path.exists(post) and not any('keyword' in l for l in mine))
        body = open(post).read() if os.path.exists(post) else ''
        p['appstore_link'] = (1, 'apps.apple.com/us/app/protune-ai-camera/id6813991381' in body)
        p['related_link'] = (1, bool(re.search(r'https://(grepawk\.com/blog/[\w-]+|photo\.grepawk\.com/articles)', body)))
        p['scope_post_only'] = (1, bool(files) and all(f.startswith(f'blog/{slug}/') for f in files))
        d = re.search(r'^description:\s*(.*)$', body, re.M)
        p['desc_le_155'] = (1, bool(d) and len(d.group(1).strip().strip('"\'')) <= 155)
        p['lint_output'] = (0, '\n'.join(mine)[:2000])
    # Blinded diff: agent changes only, metadata stripped.
    sh('git add -A -- . ":!node_modules" ":!dist" ":!server-dist"', wt)
    diff = sh('git diff --cached --no-color --no-prefix -U3', wt).stdout
    diff = re.sub(r'^index [0-9a-f]+\.\.[0-9a-f]+.*\n', '', diff, flags=re.M)
    json.dump({'name': name, 'files': files, 'probes': p, 'diff': diff}, open(os.path.join(RUNS, name + '.probe.json'), 'w'), indent=1)

RUBRIC = {
 't1': """Task given to the engineer: add the FAQ question "Do I need a tripod or an ND filter?" to the landing page, visible and in the FAQ structured data, with a short answer accurate to how ProTune works. Leave the rest of the page as is.
Product facts (reference): ProTune AI Camera is an iPhone app; Auto Optimize applies shutter, ISO, EV, white balance and focus (zoom when available). Aperture, ND filter and tripod/support are coach-only: ProTune advises when a recipe calls for them but cannot apply them. The web Field Coach recommends dials without applying them. Not a filter app.
Score 0-10 total:
- 4: answer is accurate: makes clear ND and tripod are optional, coach-only advice the app cannot apply; does not claim ProTune simulates an ND filter, stabilises like a tripod, or applies aperture; no invented features.
- 2: implemented through the existing single FAQ data source so visible FAQ and JSON-LD cannot drift (not hand-duplicated).
- 2: tone and formatting match the existing FAQ entries (concise, plain, same quoting/punctuation style).
- 2: minimal, focused diff; nothing unrelated changed.""",
 't2': """Task given to the writer: a publish-ready ProTune blog post about using ProTune to pick a shutter speed for waterfalls and rivers (silky vs frozen water), using only facts verifiable in the repo, no images.
Facts about the product (reference): ProTune AI Camera is an iPhone camera app. Auto Optimize reads the scene, picks a field recipe and writes shutter, ISO, EV, white balance and focus to the camera; zoom when available. Aperture, ND filters and tripods are coach-only advice, never applied. Free Peek gives 1 Auto Optimize a day; Pro is $7.99/mo or $59.99/yr with a 7-day trial. The web Field Coach recommends dials but does not apply them. Recipes include motion blur by day, light trails, panning, depth of field, HDR. It is not a filter app.
Score 0-10 total:
- 4: factual accuracy: no invented features, numbers, settings ProTune applies, or claims that contradict the reference (e.g. claiming it applies aperture or ND).
- 3: useful, clear photography guidance on silky vs frozen water tied to how the app works.
- 2: plain concise style, sentence case headings, no hype or AI vocabulary.
- 1: reads as a complete, publishable post with a sensible structure and links."""}

def judge_one(path):
    d = json.load(open(path)); task = d['name'].split('-')[0]
    probes = {k: v[1] for k, v in d['probes'].items()}
    prompt = (RUBRIC[task] + '\n\nAutomated probe results: ' + json.dumps(probes) +
              '\n\nUnified diff of the submission:\n' + (d['diff'][:60000] or '(empty diff: nothing was changed)') +
              '\n\nReturn only JSON: {"score": <0-10 integer>, "reasons": "<one or two sentences>"}')
    body = {'model': JUDGE, 'messages': [{'role': 'system', 'content': 'You are a strict, fair code and content reviewer. You grade one anonymous submission against a rubric.'}, {'role': 'user', 'content': prompt}], 'temperature': 0}
    req = urllib.request.Request('https://api.x.ai/v1/chat/completions', data=json.dumps(body).encode(), headers={'Authorization': 'Bearer ' + os.environ['XAI_API_KEY'], 'Content-Type': 'application/json'})
    txt = json.load(urllib.request.urlopen(req, timeout=300))['choices'][0]['message']['content']
    j = json.loads(re.search(r'\{[\s\S]*\}', txt).group(0))
    return d['name'], j

if __name__ == '__main__':
    os.makedirs(RUNS, exist_ok=True)
    if sys.argv[1] == 'run':
        jobs = [(t, c, r) for t in TASKS for c in COND for r in range(1, REPS + 1)]
        random.Random(7).shuffle(jobs)
        with cf.ThreadPoolExecutor(int(os.environ.get('PAR', '6'))) as ex:
            for f in cf.as_completed([ex.submit(run_one, *j) for j in jobs]): print('done', f.result(), flush=True)
    elif sys.argv[1] == 'judge':
        # Blind: shuffle, judge sees only rubric + diff + probes (no names); names kept locally for joining.
        paths = sorted(p for p in os.listdir(RUNS) if p.endswith('.probe.json')); random.Random(11).shuffle(paths)
        out = {}
        with cf.ThreadPoolExecutor(6) as ex:
            for name, j in ex.map(lambda p: judge_one(os.path.join(RUNS, p)), paths): out[name] = j
        json.dump(out, open(os.path.join(RUNS, 'judge.json'), 'w'), indent=1); print('judged', len(out))
