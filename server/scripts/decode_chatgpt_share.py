"""Turn a saved ChatGPT share page into a Markdown transcript for answer evals (scripts/eval_answers.py).

    curl -s -A "Mozilla/5.0" -o chat.html https://chatgpt.com/share/<id>
    .venv/bin/python scripts/decode_chatgpt_share.py chat.html > evals/refs/<name>.md

The page embeds the conversation as a React Router "turbo-stream" array; this resolves its references, follows
the current branch of the conversation and prints each visible message under a "===== role [type] =====" line.
Uploaded images appear as [image_asset_pointer: …] lines (the files themselves aren't in the page).
"""
import json, re, sys
def load(path):
    """The largest turbo-stream array passed to streamController.enqueue("...") in the page."""
    s = open(path, encoding='utf-8').read()
    dec = json.JSONDecoder()
    data = None
    for m in re.finditer(r'streamController\.enqueue\(', s):
        try:
            txt, _ = dec.raw_decode(s, m.end())  # a JSON string literal; raw_decode stops at its closing quote
        except json.JSONDecodeError:
            continue
        if not isinstance(txt, str) or not txt.strip().startswith('['):
            continue
        try:
            arr = json.loads(txt.strip().split('\n')[0])
        except json.JSONDecodeError:
            continue
        if data is None or len(arr) > len(data):
            data = arr
    return data
SPECIAL = {-5: None, -7: None, -1: None, -2: None, -3: None, -4: None, -6: None}
def resolve(arr, i, memo, depth=0):
    if i in SPECIAL or i < 0: return None
    if i in memo: return memo[i]
    v = arr[i]
    if isinstance(v, dict):
        out = {}; memo[i] = out
        for k, vi in v.items():
            key = arr[int(k[1:])] if k.startswith('_') else k
            out[key] = resolve(arr, vi, memo, depth+1) if isinstance(vi, int) else vi
        return out
    if isinstance(v, list):
        out = []; memo[i] = out
        if v and isinstance(v[0], str) and v[0] in ('D','P','Y','U','S','M','R','E'):
            return v
        for vi in v: out.append(resolve(arr, vi, memo, depth+1) if isinstance(vi, int) else vi)
        return out
    return v
arr = load(sys.argv[1])
root = resolve(arr, 0, {})
def find(o, key, seen=None):
    seen = seen or set()
    if id(o) in seen: return None
    seen.add(id(o))
    if isinstance(o, dict):
        if key in o: return o[key]
        for v in o.values():
            r = find(v, key, seen)
            if r is not None: return r
    elif isinstance(o, list):
        for v in o:
            r = find(v, key, seen)
            if r is not None: return r
mapping = find(root, 'mapping')
cur = find(root, 'current_node')
title = find(root, 'title')
order = []
while cur and cur in mapping:
    order.append(mapping[cur]); cur = mapping[cur].get('parent')
order.reverse()
out = [f"# {title}\n"]
for n in order:
    m = n.get('message')
    if not m: continue
    role = (m.get('author') or {}).get('role'); c = m.get('content') or {}
    ct = c.get('content_type'); parts = c.get('parts') or []
    meta = m.get('metadata') or {}
    if role in ('system',) or (meta.get('is_visually_hidden_from_conversation')): continue
    texts = []
    for p in parts:
        if isinstance(p, str): texts.append(p)
        elif isinstance(p, dict):
            texts.append(f"[{p.get('content_type')}: {p.get('asset_pointer','')} {p.get('width','')}x{p.get('height','')}]")
    if ct in ('thoughts',):
        th = c.get('thoughts') or []
        texts = ["(thoughts) " + " / ".join((t.get('summary') or '') for t in th if isinstance(t, dict))]
    if ct in ('reasoning_recap',): texts = [f"(reasoning recap) {c.get('content')}"]
    if not any(t.strip() for t in texts if isinstance(t,str)): continue
    out.append(f"\n===== {role} [{ct}] model={meta.get('model_slug')} =====\n" + "\n".join(t for t in texts if isinstance(t,str)))
print("\n".join(out))
