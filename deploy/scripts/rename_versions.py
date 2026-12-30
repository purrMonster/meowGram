#!/usr/bin/env python3
"""Rename meowGram's old release pages and images to 0.x, then remove the old tags.

Run by .github/workflows/rename-versions.yml; without --apply it only shows the plan.
One-off (runbook section 20): delete both files once it is done.

The new Git tags must exist already: GitHub doesn't let a workflow tag old commits
whose workflow files differ from main's. If they are missing, this prints the command.

Every new name is made and checked before its old name goes. No image is deleted:
each keeps its digest, so a server pinned by digest can still pull it. Safe to run
again: finished steps are skipped.
"""
import base64, hashlib, json, os, re, subprocess, sys, urllib.error, urllib.request

REPO = os.environ.get('GITHUB_REPOSITORY', 'purrMonster/meowGram')
OWNER = REPO.split('/')[0]
REGISTRY = os.environ.get('MEOW_REGISTRY', 'https://ghcr.io')
IMAGES = ['purrmonster/meowgram-server', 'purrmonster/meowgram-web']
# old: (new, commit). 3.0.0 and 3.0.1 would both be 0.3.0; the later one gets it.
NAMES = {
    '1.1.0': ('0.1.1', '6269dcdba49e07ee422218a3792ed625be9b2a64'),
    '2.0.0': ('0.2.0', 'be15cec6ceed2cb4a21b69cfe5e4548d2bfd818c'),
    '3.0.0': ('0.3.0-rc.1', '1f30125b22fc6f26b2c97b4b31ed2c2ae6253136'),
    '3.0.1': ('0.3.0', 'a8c498ff43bef8ed4c43761438278587c22dbf55'),
    '3.1.0': ('0.3.1', '447c4cb1ec2f3243c337ee3863ffc01b1193cd1b'),
    '3.2.0': ('0.3.2', '24ef8ac2a7bf9fa77bb03848e6c2bddbdf767a2d'),
}
INDEX = 'application/vnd.oci.image.index.v1+json'
MANIFEST = 'application/vnd.oci.image.manifest.v1+json'
EMPTY = 'application/vnd.oci.empty.v1+json'
ACCEPT = ', '.join([INDEX, MANIFEST, 'application/vnd.docker.distribution.manifest.list.v2+json',
                    'application/vnd.docker.distribution.manifest.v2+json'])
BLOB = b'{}'
sha = lambda b: 'sha256:' + hashlib.sha256(b).hexdigest()
EMPTY_DESC = {'mediaType': EMPTY, 'digest': sha(BLOB), 'size': len(BLOB)}
# What an old image name points at for a moment, so that deleting it can't touch a real image.
PLACEHOLDER = json.dumps({
    'schemaVersion': 2, 'mediaType': MANIFEST, 'artifactType': 'application/vnd.purrbrews.renamed',
    'config': EMPTY_DESC, 'layers': [EMPTY_DESC],
    'annotations': {'org.opencontainers.image.description': 'Placeholder: this version was renamed to 0.x'},
}, sort_keys=True).encode()


def run(*cmd, **kw):
    done = subprocess.run(cmd, capture_output=True, text=True, **kw)
    if done.returncode:
        sys.exit(f'Stopped at: {" ".join(cmd[:6])} ...\n{done.stderr.strip()}\n{done.stdout.strip()[:500]}')
    return done.stdout.strip()


def api(path, method='GET', **fields):
    cmd = ['gh', 'api', '-X', method, path]
    if fields:
        return json.loads(run(*cmd, '--input', '-', input=json.dumps(fields)) or 'null')
    return json.loads(run(*cmd) or 'null')


# --- Git tags ---------------------------------------------------------------
def remote_tags():
    tags = {}
    for line in run('git', 'ls-remote', '--tags', os.environ.get('MEOW_GIT_URL', 'origin')).splitlines():
        commit, ref = line.split('\t')
        name = ref.removeprefix('refs/tags/')
        if name.endswith('^{}'):
            tags[name[:-3]] = commit   # an annotated tag: this is its commit
        else:
            tags.setdefault(name, commit)
    return tags


def check_tags(apply):
    """Stops unless every tag, old or new, is where it should be and the new ones exist."""
    have, missing = remote_tags(), []
    for old, (new, commit) in NAMES.items():
        for name in ('v' + old, 'v' + new):
            if have.get(name, commit) != commit:
                sys.exit(f'Stopped, nothing changed: {name} is not at the expected commit {commit}.')
        if 'v' + new not in have:
            missing.append(f'{commit}:refs/tags/v{new}')
    if missing:
        # In one push: GitHub starts no workflows for a push of more than three tags.
        print('The new tags are missing. Run this once in a meowGram checkout:\n\n  git fetch origin && git push origin '
              + ' '.join(missing) + '\n')
        if apply:
            sys.exit('Stopped, nothing changed: push the new tags first.')


def drop_tags(apply):
    have = remote_tags()
    for old, (new, _) in NAMES.items():
        if 'v' + old not in have:
            continue
        print(f'untag    v{old}')
        if apply:
            assert 'v' + new in have, f'v{new} is missing'
            api(f'repos/{REPO}/git/refs/tags/v{old}', 'DELETE')


# --- Release pages ----------------------------------------------------------
def renamed(text, old, new):
    text = re.sub(rf'(meowGram-|meowgram-(?:server|web):){re.escape(old)}(?![\d.]*\d)', rf'\g<1>{new}', text or '')
    for o, (n, _) in NAMES.items():   # links that compare two tags
        text = re.sub(rf'(/compare/(?:v[\w.-]+?\.\.\.)?|/commits/)v{re.escape(o)}(?!\d)', rf'\g<1>v{n}', text)
    return text


def rename_releases(apply):
    for rel in api(f'repos/{REPO}/releases?per_page=100'):
        old = rel['tag_name'].removeprefix('v')
        if old not in NAMES:
            fixed = renamed(rel['body'], old, old)   # 0.3.3's notes link to a comparison with v3.2.0
            if fixed != (rel['body'] or ''):
                print(f"links    {rel['name']}")
                if apply:
                    api(f"repos/{REPO}/releases/{rel['id']}", 'PATCH', body=fixed)
            continue
        new = NAMES[old][0]
        print(f"release  {rel['name']} -> meowGram {new} ({len(rel['assets'])} files{', draft' if rel['draft'] else ''})")
        if not apply:
            continue
        base = f'repos/{REPO}/releases'
        for a in rel['assets']:
            if a['name'] == 'SHA256SUMS.txt':
                fix_sums(rel, a, old, new)
            elif renamed(a['name'], old, new) != a['name']:
                api(f"{base}/assets/{a['id']}", 'PATCH', name=renamed(a['name'], old, new))
        # Last, so that a run that stops halfway finds this page again.
        body = renamed(rel['body'], old, new).rstrip() + f'\n\nFirst released as {old}. The app inside still shows {old}.'
        api(f"{base}/{rel['id']}", 'PATCH', tag_name='v' + new, name=f'meowGram {new}', body=body.strip())


def fix_sums(rel, asset, old, new):
    """The checksum list names the files, so it needs their new names. Written before the old one goes."""
    text = run('gh', 'api', '-H', 'Accept: application/octet-stream', f"repos/{REPO}/releases/assets/{asset['id']}")
    fixed = renamed(text, old, new)
    if fixed == text:
        return
    for a in rel['assets']:
        if a['name'] == 'SHA256SUMS-new.txt':   # left by a run that stopped
            api(f"repos/{REPO}/releases/assets/{a['id']}", 'DELETE')
    url = f"https://uploads.github.com/repos/{REPO}/releases/{rel['id']}/assets?name=SHA256SUMS-new.txt"
    up = json.loads(run('gh', 'api', '-X', 'POST', url, '-H', 'Content-Type: text/plain', '--input', '-', input=fixed + '\n'))
    api(f"repos/{REPO}/releases/assets/{asset['id']}", 'DELETE')
    api(f"repos/{REPO}/releases/assets/{up['id']}", 'PATCH', name='SHA256SUMS.txt')


# --- Images -----------------------------------------------------------------
class Registry:
    def __init__(self, image, write):
        self.image, self.auth = image, {}
        if REGISTRY != 'https://ghcr.io':
            return
        req = urllib.request.Request(f"{REGISTRY}/token?service=ghcr.io&scope=repository:{image}:{'pull,push' if write else 'pull'}")
        if write:
            pair = f"{os.environ['GITHUB_ACTOR']}:{os.environ['GH_TOKEN']}"
            req.add_header('Authorization', 'Basic ' + base64.b64encode(pair.encode()).decode())
        with urllib.request.urlopen(req) as r:
            self.auth = {'Authorization': 'Bearer ' + json.load(r)['token']}

    def call(self, method, path, data=None, ok404=False, **headers):
        url = path if path.startswith('http') else f'{REGISTRY}{path}'
        req = urllib.request.Request(url, data=data, method=method, headers={**self.auth, **headers})
        try:
            with urllib.request.urlopen(req) as r:
                return r.read(), r.headers
        except urllib.error.HTTPError as e:
            if ok404 and e.code == 404:
                return None, None
            sys.exit(f'Stopped: {method} {url.split("?")[0]} answered {e.code}: {e.read()[:300]!r}')

    def get(self, tag):
        """The exact bytes of what a tag points at, and their type."""
        body, h = self.call('GET', f'/v2/{self.image}/manifests/{tag}', ok404=True, Accept=ACCEPT)
        return (body, h['Content-Type']) if body is not None else (None, None)

    def put(self, tag, body, kind):
        self.call('PUT', f'/v2/{self.image}/manifests/{tag}', data=body, **{'Content-Type': kind})
        assert self.get(tag)[0] == body, f'{self.image}:{tag} does not hold what was sent'

    def put_empty_blob(self):
        _, h = self.call('POST', f'/v2/{self.image}/blobs/uploads/', data=b'')
        where = h['Location']
        where = where if where.startswith('http') else REGISTRY + where
        self.call('PUT', f"{where}{'&' if '?' in where else '?'}digest={sha(BLOB)}", data=BLOB,
                  **{'Content-Type': 'application/octet-stream'})


def rename_images(apply):
    for image in IMAGES:
        reg, moved = Registry(image, apply), []
        for old, (new, _) in NAMES.items():
            body, kind = reg.get(old)
            if body is None:
                continue
            if body == PLACEHOLDER:
                moved.append(old)
                continue
            there, _ = reg.get(new)
            if there not in (None, body):
                sys.exit(f'Stopped: {image}:{new} exists and is another image.')
            print(f"image    {image.split('/')[1]}:{old} -> {new} ({sha(body)[7:19]})")
            if apply and there is None:
                reg.put(new, body, kind)
            moved.append(old)
        if not apply or not moved:
            continue
        reg.put_empty_blob()
        for old in moved:
            body, _ = reg.get(old)
            if body != PLACEHOLDER:
                assert reg.get(NAMES[old][0])[0] == body
                reg.put(old, PLACEHOLDER, MANIFEST)
                assert reg.get(sha(body))[0] == body, 'the image can no longer be pulled by digest'
        drop_placeholder(image, set(moved))


def drop_placeholder(image, expected):
    name = image.split('/')[1]
    versions = api(f'users/{OWNER}/packages/container/{name}/versions?per_page=100')
    hit = [v for v in versions if v['name'] == sha(PLACEHOLDER)]
    if len(hit) != 1 or not set(hit[0]['metadata']['container']['tags']) <= expected:
        sys.exit(f'Stopped: the placeholder in {name} is not as expected; nothing deleted. Run again in a minute.')
    api(f"users/{OWNER}/packages/container/{name}/versions/{hit[0]['id']}", 'DELETE')
    print(f'untag    {name}: {", ".join(sorted(expected))}')


def main():
    apply = '--apply' in sys.argv[1:]
    check_tags(apply)
    rename_releases(apply)   # before the old tags go: a release without its tag turns into a draft
    rename_images(apply)
    drop_tags(apply)
    print('Done.' if apply else 'Nothing changed: this was only the plan.')


if __name__ == '__main__':
    main()
