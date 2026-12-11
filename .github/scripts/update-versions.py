#!/usr/bin/env python3
"""Updates all pinned versions, multi-arch image digests, and checksums in the repo.

Used by the weekly scheduled CI workflow (and manual workflow_dispatch runs) so
every container component is updated to its newest upstream release and scanned
with Grype and Trivy before anything is committed or published to Docker Hub.

Components updated:
  - Containerfile:
      * ghcr.io/astral-sh/uv:<ver>@sha256:<index-digest>
      * debian:trixie-slim@sha256:<index-digest>
      * NODE_VERSION (latest Node.js LTS) + NODE_SHA256_AMD64 / NODE_SHA256_ARM64
      * GH_VERSION + GH_SHA256_AMD64 / GH_SHA256_ARM64
      * GLAB_VERSION + GLAB_SHA256_AMD64 / GLAB_SHA256_ARM64
      * AGY_RELEASE + AGY_SHA512_AMD64 / AGY_SHA512_ARM64
      * HARNESS2_COMMIT
  - .github/trivy/Dockerfile:
      * aquasec/trivy:<ver>@sha256:<index-digest>
  - agents/package.json + agents/package-lock.json:
      * latest npm versions for each listed dependency, enforcing allowScripts

Writes a markdown summary of changed versions to $UPDATE_SUMMARY_FILE if set.
"""
from __future__ import annotations

import hashlib
import json
import os
import pathlib
import re
import subprocess
import sys
import urllib.parse
import urllib.request

ROOT = pathlib.Path(__file__).resolve().parents[2]
UA = "Harness-Container-Version-Updater/1.0"


def http_get(url: str, headers: dict[str, str] | None = None, timeout: int = 30) -> bytes:
    req_headers = {"User-Agent": UA}
    if headers:
        req_headers.update(headers)
    if url.startswith("https://api.github.com/"):
        token = os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN")
        if token and "Authorization" not in req_headers:
            req_headers["Authorization"] = f"Bearer {token}"
        req_headers.setdefault("Accept", "application/vnd.github+json")
    req = urllib.request.Request(url, headers=req_headers)
    with urllib.request.urlopen(req, timeout=timeout) as resp:
        return resp.read()


def http_json(url: str, headers: dict[str, str] | None = None):
    return json.loads(http_get(url, headers=headers).decode("utf-8"))


def parse_semver(ver: str) -> tuple[int, ...]:
    clean = ver.lstrip("v").split("-", 1)[0]
    parts = []
    for p in clean.split("."):
        try:
            parts.append(int(p))
        except ValueError:
            parts.append(0)
    return tuple(parts)


def oci_index_digest(registry: str, repo: str, tag: str, token_url: str) -> str:
    tok = http_json(token_url)["token"]
    headers = {
        "Authorization": f"Bearer {tok}",
        "Accept": ", ".join([
            "application/vnd.oci.image.index.v1+json",
            "application/vnd.docker.distribution.manifest.list.v2+json",
            "application/vnd.oci.image.manifest.v1+json",
            "application/vnd.docker.distribution.manifest.v2+json",
        ]),
    }
    body = http_get(f"https://{registry}/v2/{repo}/manifests/{tag}", headers=headers)
    meta = json.loads(body.decode("utf-8"))
    media_type = meta.get("mediaType", "")
    if "index" not in media_type and "manifest.list" not in media_type:
        raise RuntimeError(f"{registry}/{repo}:{tag} did not return a multi-arch index ({media_type})")
    return "sha256:" + hashlib.sha256(body).hexdigest()


def parse_checksum_file(text: str, filename: str) -> str:
    for line in text.splitlines():
        parts = line.strip().split()
        if len(parts) >= 2 and parts[1].lstrip("*") == filename:
            digest = parts[0].lower()
            if not re.fullmatch(r"[0-9a-f]{64,128}", digest):
                raise RuntimeError(f"Invalid checksum format for {filename}: {digest}")
            return digest
    raise RuntimeError(f"Checksum for {filename} not found")


def latest_node_lts() -> tuple[str, str, str]:
    index = http_json("https://nodejs.org/dist/index.json")
    lts_releases = [r for r in index if r.get("lts") and "-" not in r.get("version", "")]
    if not lts_releases:
        raise RuntimeError("No LTS releases found in nodejs.org/dist/index.json")
    best = max(lts_releases, key=lambda r: parse_semver(r["version"]))
    ver = best["version"].lstrip("v")
    shasums = http_get(f"https://nodejs.org/dist/v{ver}/SHASUMS256.txt").decode("utf-8")
    amd64 = parse_checksum_file(shasums, f"node-v{ver}-linux-x64.tar.xz")
    arm64 = parse_checksum_file(shasums, f"node-v{ver}-linux-arm64.tar.xz")
    return ver, amd64, arm64


def latest_gh() -> tuple[str, str, str]:
    rel = http_json("https://api.github.com/repos/cli/cli/releases/latest")
    ver = rel["tag_name"].lstrip("v")
    shasums = http_get(
        f"https://github.com/cli/cli/releases/download/v{ver}/gh_{ver}_checksums.txt"
    ).decode("utf-8")
    amd64 = parse_checksum_file(shasums, f"gh_{ver}_linux_amd64.deb")
    arm64 = parse_checksum_file(shasums, f"gh_{ver}_linux_arm64.deb")
    return ver, amd64, arm64


def latest_glab() -> tuple[str, str, str]:
    releases = http_json("https://gitlab.com/api/v4/projects/gitlab-org%2Fcli/releases")
    stable = [r for r in releases if re.fullmatch(r"v\d+\.\d+\.\d+", r.get("tag_name", ""))]
    if not stable:
        raise RuntimeError("No stable glab release found")
    ver = stable[0]["tag_name"].lstrip("v")
    shasums = http_get(
        f"https://gitlab.com/gitlab-org/cli/-/releases/v{ver}/downloads/checksums.txt"
    ).decode("utf-8")
    amd64 = parse_checksum_file(shasums, f"glab_{ver}_linux_amd64.deb")
    arm64 = parse_checksum_file(shasums, f"glab_{ver}_linux_arm64.deb")
    return ver, amd64, arm64


def latest_agy() -> tuple[str, str, str]:
    base = "https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests"
    m_amd = http_json(f"{base}/linux_amd64.json")
    m_arm = http_json(f"{base}/linux_arm64.json")
    match_amd = re.search(r"/antigravity-cli/([^/]+)/linux-x64/", m_amd["url"])
    match_arm = re.search(r"/antigravity-cli/([^/]+)/linux-arm/", m_arm["url"])
    if not match_amd or not match_arm or match_amd.group(1) != match_arm.group(1):
        raise RuntimeError(f"Mismatched agy manifest URLs: {m_amd['url']} vs {m_arm['url']}")
    release = match_amd.group(1)
    sha_amd = m_amd["sha512"].lower()
    sha_arm = m_arm["sha512"].lower()
    if not (re.fullmatch(r"[0-9a-f]{128}", sha_amd) and re.fullmatch(r"[0-9a-f]{128}", sha_arm)):
        raise RuntimeError("Invalid SHA-512 in agy manifest")
    return release, sha_amd, sha_arm


def latest_harness2() -> str:
    commits = http_json("https://api.github.com/repos/google-research/harness2/commits?per_page=1")
    sha = commits[0]["sha"].lower()
    if not re.fullmatch(r"[0-9a-f]{40}", sha):
        raise RuntimeError(f"Unexpected harness2 commit SHA: {sha}")
    return sha


def latest_hermes() -> tuple[str, str]:
    rel = http_json("https://api.github.com/repos/NousResearch/hermes-agent/releases/latest")
    ver = rel["tag_name"].lstrip("v")
    commits = http_json("https://api.github.com/repos/NousResearch/hermes-agent/commits?per_page=1")
    sha = commits[0]["sha"].lower()
    if not re.fullmatch(r"[0-9a-f]{40}", sha):
        raise RuntimeError(f"Unexpected hermes-agent commit SHA: {sha}")
    return ver, sha


def latest_python314() -> tuple[str, str, str, str]:
    rel = http_json("https://api.github.com/repos/astral-sh/python-build-standalone/releases/latest")
    tag = rel["tag_name"]
    rx = re.compile(
        rf"^cpython-(3\.14\.\d+)\+{re.escape(tag)}-(x86_64|aarch64)-unknown-linux-gnu-install_only_stripped\.tar\.gz$"
    )
    found: dict[str, tuple[str, str]] = {}
    for asset in rel.get("assets", []):
        m = rx.match(asset.get("name", ""))
        if not m:
            continue
        ver, arch = m.group(1), m.group(2)
        digest = (asset.get("digest") or "").removeprefix("sha256:").lower()
        if not re.fullmatch(r"[0-9a-f]{64}", digest):
            digest = http_get(asset["browser_download_url"] + ".sha256").decode("utf-8").strip().split()[0].lower()
        found[arch] = (ver, digest)
    if "x86_64" not in found or "aarch64" not in found or found["x86_64"][0] != found["aarch64"][0]:
        raise RuntimeError(f"Could not find matching x86_64/aarch64 Python 3.14 assets in release {tag}")
    return tag, found["x86_64"][0], found["x86_64"][1], found["aarch64"][1]


def latest_skill_scanner() -> tuple[str, str, str, str]:
    meta = http_json("https://pypi.org/pypi/cisco-ai-skill-scanner/json")
    ver = meta["info"]["version"]
    urls = meta["releases"].get(ver, [])
    amd64 = next(
        (u["digests"]["sha256"].lower() for u in urls if u["filename"].endswith("manylinux_2_17_x86_64.whl")),
        None,
    )
    arm64 = next(
        (u["digests"]["sha256"].lower() for u in urls if u["filename"].endswith("manylinux_2_17_aarch64.whl")),
        None,
    )
    sdist = next(
        (u["digests"]["sha256"].lower() for u in urls if u["filename"].endswith(".tar.gz")),
        None,
    )
    if not amd64 or not arm64 or not sdist:
        raise RuntimeError(f"Missing wheel or sdist for cisco-ai-skill-scanner {ver}")
    return ver, amd64, arm64, sdist


def latest_garak() -> tuple[str, str]:
    meta = http_json("https://pypi.org/pypi/garak/json")
    ver = meta["info"]["version"]
    urls = meta["releases"].get(ver, [])
    sha = next(
        (u["digests"]["sha256"].lower() for u in urls if u["filename"].endswith("-py3-none-any.whl")),
        None,
    )
    if not sha:
        raise RuntimeError(f"Missing universal wheel for garak {ver}")
    return ver, sha


def latest_uv() -> tuple[str, str]:
    rel = http_json("https://api.github.com/repos/astral-sh/uv/releases/latest")
    ver = rel["tag_name"].lstrip("v")
    digest = oci_index_digest(
        "ghcr.io",
        "astral-sh/uv",
        ver,
        "https://ghcr.io/token?scope=repository:astral-sh/uv:pull",
    )
    return ver, digest


def latest_golang_trixie() -> tuple[str, str]:
    # Tracks current Go 1.x-trixie multi-arch index digest on Docker Hub
    return "1.27-trixie", oci_index_digest(
        "registry-1.docker.io",
        "library/golang",
        "1.27-trixie",
        "https://auth.docker.io/token?service=registry.docker.io&scope=repository:library/golang:pull",
    )


def latest_debian_trixie_slim() -> str:
    return oci_index_digest(
        "registry-1.docker.io",
        "library/debian",
        "trixie-slim",
        "https://auth.docker.io/token?service=registry.docker.io&scope=repository:library/debian:pull",
    )


def latest_trivy() -> tuple[str, str]:
    rel = http_json("https://api.github.com/repos/aquasecurity/trivy/releases/latest")
    ver = rel["tag_name"].lstrip("v")
    digest = oci_index_digest(
        "registry-1.docker.io",
        "aquasec/trivy",
        ver,
        "https://auth.docker.io/token?service=registry.docker.io&scope=repository:aquasec/trivy:pull",
    )
    return ver, digest


def replace_arg(content: str, name: str, new_val: str, changes: list[str], label: str | None = None) -> str:
    pattern = re.compile(rf"^(ARG {re.escape(name)}=)(.+)$", re.MULTILINE)
    matches = list(pattern.finditer(content))
    if not matches:
        raise RuntimeError(f"ARG {name} not found in Containerfile")
    old_val = matches[0].group(2).strip()
    if any(m.group(2).strip() != new_val for m in matches):
        if label:
            changes.append(f"- {label}: `{old_val}` -> `{new_val}`")
        content = pattern.sub(rf"\g<1>{new_val}", content)
    return content


def update_containerfile(changes: list[str]) -> None:
    path = ROOT / "Containerfile"
    content = path.read_text(encoding="utf-8")

    uv_ver, uv_digest = latest_uv()
    uv_pat = re.compile(r"^FROM ghcr\.io/astral-sh/uv:([^\s@]+)@(sha256:[0-9a-f]{64}) AS uv$", re.MULTILINE)
    m = uv_pat.search(content)
    if not m:
        raise RuntimeError("uv FROM line not found in Containerfile")
    if m.group(1) != uv_ver or m.group(2) != uv_digest:
        changes.append(f"- uv: `{m.group(1)}` -> `{uv_ver}`")
        content = uv_pat.sub(f"FROM ghcr.io/astral-sh/uv:{uv_ver}@{uv_digest} AS uv", content)

    go_tag, go_digest = latest_golang_trixie()
    go_pat = re.compile(r"^FROM golang:([^\s@]+)@(sha256:[0-9a-f]{64}) AS cel-builder$", re.MULTILINE)
    gm = go_pat.search(content)
    if not gm:
        raise RuntimeError("golang FROM line not found in Containerfile")
    if gm.group(1) != go_tag or gm.group(2) != go_digest:
        changes.append(f"- golang builder ({go_tag}): `{gm.group(2)[:19]}...` -> `{go_digest[:19]}...`")
        content = go_pat.sub(f"FROM golang:{go_tag}@{go_digest} AS cel-builder", content)

    deb_digest = latest_debian_trixie_slim()
    deb_pat = re.compile(r"^(FROM debian:trixie-slim@)(sha256:[0-9a-f]{64})(.*)$", re.MULTILINE)
    deb_matches = list(deb_pat.finditer(content))
    if not deb_matches:
        raise RuntimeError("debian:trixie-slim FROM line not found in Containerfile")
    if any(dm.group(2) != deb_digest for dm in deb_matches):
        old_d = deb_matches[0].group(2)[:19]
        changes.append(f"- debian:trixie-slim: `{old_d}...` -> `{deb_digest[:19]}...`")
        content = deb_pat.sub(rf"\g<1>{deb_digest}\g<3>", content)

    node_ver, node_amd, node_arm = latest_node_lts()
    content = replace_arg(content, "NODE_VERSION", node_ver, changes, "Node.js LTS")
    content = replace_arg(content, "NODE_SHA256_AMD64", node_amd, changes)
    content = replace_arg(content, "NODE_SHA256_ARM64", node_arm, changes)

    gh_ver, gh_amd, gh_arm = latest_gh()
    content = replace_arg(content, "GH_VERSION", gh_ver, changes, "gh")
    content = replace_arg(content, "GH_SHA256_AMD64", gh_amd, changes)
    content = replace_arg(content, "GH_SHA256_ARM64", gh_arm, changes)

    glab_ver, glab_amd, glab_arm = latest_glab()
    content = replace_arg(content, "GLAB_VERSION", glab_ver, changes, "glab")
    content = replace_arg(content, "GLAB_SHA256_AMD64", glab_amd, changes)
    content = replace_arg(content, "GLAB_SHA256_ARM64", glab_arm, changes)

    agy_rel, agy_amd, agy_arm = latest_agy()
    content = replace_arg(content, "AGY_RELEASE", agy_rel, changes, "agy")
    content = replace_arg(content, "AGY_SHA512_AMD64", agy_amd, changes)
    content = replace_arg(content, "AGY_SHA512_ARM64", agy_arm, changes)

    h2_sha = latest_harness2()
    content = replace_arg(content, "HARNESS2_COMMIT", h2_sha, changes, "harness2")

    hm_ver, hm_sha = latest_hermes()
    content = replace_arg(content, "HERMES_VERSION", hm_ver, changes, "hermes-agent release")
    content = replace_arg(content, "HERMES_COMMIT", hm_sha, changes, "hermes-agent commit")

    py_tag, py_ver, py_amd, py_arm = latest_python314()
    content = replace_arg(content, "PYTHON314_TAG", py_tag, changes)
    content = replace_arg(content, "PYTHON314_VERSION", py_ver, changes, "Python 3.14 (Hermes)")
    content = replace_arg(content, "PYTHON314_SHA256_AMD64", py_amd, changes)
    content = replace_arg(content, "PYTHON314_SHA256_ARM64", py_arm, changes)

    ss_ver, ss_amd, ss_arm, ss_sdist = latest_skill_scanner()
    content = replace_arg(content, "SKILL_SCANNER_VERSION", ss_ver, changes, "skill-scanner")
    content = replace_arg(content, "SKILL_SCANNER_SDIST_SHA256", ss_sdist, changes)
    content = replace_arg(content, "SKILL_SCANNER_SHA256_AMD64", ss_amd, changes)
    content = replace_arg(content, "SKILL_SCANNER_SHA256_ARM64", ss_arm, changes)

    gk_ver, gk_sha = latest_garak()
    content = replace_arg(content, "GARAK_VERSION", gk_ver, changes, "garak")
    content = replace_arg(content, "GARAK_SHA256", gk_sha, changes)

    path.write_text(content, encoding="utf-8")


def update_trivy_dockerfile(changes: list[str]) -> None:
    path = ROOT / ".github" / "trivy" / "Dockerfile"
    content = path.read_text(encoding="utf-8")
    ver, digest = latest_trivy()
    pat = re.compile(r"^FROM aquasec/trivy:([^\s@]+)@(sha256:[0-9a-f]{64})$", re.MULTILINE)
    m = pat.search(content)
    if not m:
        raise RuntimeError("aquasec/trivy FROM line not found in .github/trivy/Dockerfile")
    if m.group(1) != ver or m.group(2) != digest:
        changes.append(f"- trivy scanner: `{m.group(1)}` -> `{ver}`")
        content = pat.sub(f"FROM aquasec/trivy:{ver}@{digest}", content)
        path.write_text(content, encoding="utf-8")


def update_npm_agents(changes: list[str]) -> None:
    agents_dir = ROOT / "agents"
    pj_path = agents_dir / "package.json"
    lock_path = agents_dir / "package-lock.json"
    orig_pj = pj_path.read_text(encoding="utf-8")
    orig_lock = lock_path.read_text(encoding="utf-8")

    pj = json.loads(orig_pj)
    deps = pj.get("dependencies", {})
    allowed_scripts = set(pj.get("allowScripts", {}).keys())
    bumped = False

    for pkg, old_ver in list(deps.items()):
        encoded = urllib.parse.quote(pkg, safe="@")
        meta = http_json(f"https://registry.npmjs.org/{encoded}/latest")
        new_ver = meta["version"]
        if new_ver != old_ver:
            changes.append(f"- {pkg}: `{old_ver}` -> `{new_ver}`")
            deps[pkg] = new_ver
            bumped = True

    if not bumped:
        return

    pj_path.write_text(json.dumps(pj, indent=2) + "\n", encoding="utf-8")
    try:
        subprocess.run(
            ["npm", "install", "--package-lock-only", "--ignore-scripts", "--no-audit", "--no-fund"],
            cwd=agents_dir,
            check=True,
        )
        lock = json.loads(lock_path.read_text(encoding="utf-8"))
        unexpected_scripts = []
        for pkg_path, info in lock.get("packages", {}).items():
            if not pkg_path or not info.get("hasInstallScript"):
                continue
            # Extract package name after last node_modules/
            pkg_name = pkg_path.split("node_modules/")[-1]
            if pkg_name not in allowed_scripts:
                unexpected_scripts.append(f"{pkg_name}@{info.get('version')}")
        if unexpected_scripts:
            raise RuntimeError(
                "Refusing update: new dependency install scripts not in allowScripts: "
                + ", ".join(unexpected_scripts)
            )
    except Exception:
        pj_path.write_text(orig_pj, encoding="utf-8")
        lock_path.write_text(orig_lock, encoding="utf-8")
        raise


def main() -> int:
    changes: list[str] = []
    update_containerfile(changes)
    update_trivy_dockerfile(changes)
    update_npm_agents(changes)

    if changes:
        print("Updated pinned versions:")
        for line in changes:
            print(" ", line)
    else:
        print("All pinned versions are already at latest upstream releases.")

    summary_file = os.environ.get("UPDATE_SUMMARY_FILE")
    if summary_file:
        pathlib.Path(summary_file).write_text("\n".join(changes) + ("\n" if changes else ""), encoding="utf-8")
    return 0


if __name__ == "__main__":
    sys.exit(main())
