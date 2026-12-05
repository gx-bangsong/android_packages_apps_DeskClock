#!/usr/bin/env python3
"""Publish UI screenshot PNGs as GitHub check-run output chunks via the REST API."""

import argparse
import base64
import hashlib
import json
import os
import sys
import urllib.error
import urllib.request
from pathlib import Path

CHUNK_SIZE = 55000


def post_check_run(repo, token, payload):
    url = f"https://api.github.com/repos/{repo}/check-runs"
    req = urllib.request.Request(
        url,
        data=json.dumps(payload).encode("utf-8"),
        headers={
            "Authorization": f"Bearer {token}",
            "Accept": "application/vnd.github+json",
            "X-GitHub-Api-Version": "2022-11-28",
            "Content-Type": "application/json",
        },
        method="POST",
    )
    with urllib.request.urlopen(req, timeout=30) as resp:
        return json.loads(resp.read().decode("utf-8"))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--repo", required=True)
    parser.add_argument("--sha", required=True)
    parser.add_argument("--dir", required=True)
    args = parser.parse_args()

    token = os.environ.get("GH_TOKEN") or os.environ.get("GITHUB_TOKEN")
    if not token:
        print("missing GH_TOKEN/GITHUB_TOKEN", file=sys.stderr)
        return 1

    shot_dir = Path(args.dir)
    pngs = sorted(shot_dir.glob("ui-*.png"))
    if not pngs:
        print(f"no ui-*.png files in {shot_dir}", file=sys.stderr)
        return 1

    for png in pngs:
        raw = png.read_bytes()
        digest = hashlib.sha256(raw).hexdigest()
        b64 = base64.b64encode(raw).decode("ascii")
        chunks = [b64[i:i + CHUNK_SIZE] for i in range(0, len(b64), CHUNK_SIZE)]
        total = len(chunks)
        for idx, chunk in enumerate(chunks, start=1):
            payload = {
                "name": f"ui-shot:{png.name}:{idx}/{total}",
                "head_sha": args.sha,
                "status": "completed",
                "conclusion": "success",
                "output": {
                    "title": f"{png.name} ({idx}/{total})",
                    "summary": f"bytes={len(raw)} sha256={digest}",
                    "text": chunk,
                },
            }
            try:
                created = post_check_run(args.repo, token, payload)
                print(f"published {png.name} {idx}/{total} -> check_run={created.get('id')}")
            except urllib.error.HTTPError as e:
                body = e.read().decode("utf-8", errors="replace")
                print(f"::error::publish_shots HTTP {e.code} for {png.name} {idx}/{total}: {body}")
                return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
