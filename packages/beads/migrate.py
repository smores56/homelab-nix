#!/usr/bin/env python3
"""Import the retired file-backed ai-sdlc-state tree into the estate beads graph.

The script reads a checkout of the old state repo (Markdown with `+++` TOML
frontmatter) and writes nodes, dependency edges, comments and legacy metadata
through `bd` into the estate HTTP client workspace. It never creates a local
Dolt database, refuses unrelated existing state, and resumes an interrupted
import of the same legacy source tree without duplicating beads, edges,
comments or closes.

Principles are intentionally not imported as beads; the SDLC skill carries
their guidance. Claim check specs and principle pins are dropped. The server
workspace's `events-journal` setting belongs to the sdlc guest bootstrap: an
HTTP client workspace must not enable it (bd refuses HTTP requests when a
client config sets events-journal).
"""

from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
import tomllib
from collections import Counter
from dataclasses import dataclass, replace
from pathlib import Path
from typing import Any

DEFAULT_SOURCE_REPO = "smores56/ai-sdlc-state"
ESTATE_PREFIX = "sdlc"
CUSTOM_TYPES = "design,claim,idea"
MAX_TITLE_CHARS = 255

# (beads status, extra labels, close reason)
STATUS_TRANSITIONS: dict[str, tuple[str, tuple[str, ...], str | None]] = {
    "proposed": ("open", (), None),
    "todo": ("open", (), None),
    "open": ("open", (), None),
    "draft": ("open", (), None),
    "current": ("open", (), None),
    "accepted": ("open", (), None),
    "parked": ("open", (), None),
    "active": ("in_progress", (), None),
    "in_progress": ("in_progress", (), None),
    "spiking": ("in_progress", (), None),
    "review": ("in_progress", ("review",), None),
    "done": ("closed", (), "done"),
    "abandoned": ("closed", (), "abandoned"),
    "retired": ("closed", (), "retired"),
    "answered": ("closed", (), "answered"),
}


class MigrationError(RuntimeError):
    """A state-tree parse error, dangling reference or bd failure."""


@dataclass(frozen=True)
class BeadSpec:
    key: str
    bead_type: str
    title: str
    description: str
    status: str
    close_reason: str | None
    labels: tuple[str, ...]
    metadata: dict[str, Any]


@dataclass(frozen=True)
class EdgeSpec:
    source: str
    target: str
    kind: str


@dataclass(frozen=True)
class CommentSpec:
    feature: str
    text: str
    path: str


@dataclass(frozen=True)
class MigrationPlan:
    source_repo: str
    beads: tuple[BeadSpec, ...]
    edges: tuple[EdgeSpec, ...]
    comments: tuple[CommentSpec, ...]
    principles_skipped: int


def resolve_inside_root(root: Path, path: Path) -> Path:
    """Return the resolved path, rejecting symlinks that escape the checkout."""
    try:
        resolved = path.resolve(strict=True)
    except (OSError, RuntimeError) as exc:
        raise MigrationError(f"{path}: cannot resolve path: {exc}") from exc
    if not resolved.is_relative_to(root):
        raise MigrationError(f"{path}: resolves outside state root {root}")
    return resolved


def parse_frontmatter(root: Path, path: Path) -> tuple[dict[str, Any], str]:
    """Return (frontmatter dict, body) for a `+++` fenced Markdown node."""
    text = resolve_inside_root(root, path).read_text(encoding="utf-8")
    lines = text.splitlines()
    if lines and lines[0].strip() == "+++":
        for index in range(1, len(lines)):
            if lines[index].strip() == "+++":
                front = "\n".join(lines[1:index])
                body = "\n".join(lines[index + 1 :]).strip("\n")
                try:
                    data = tomllib.loads(front)
                except tomllib.TOMLDecodeError as exc:
                    raise MigrationError(f"{path}: invalid TOML frontmatter: {exc}") from exc
                if not isinstance(data, dict):
                    raise MigrationError(f"{path}: frontmatter is not a table")
                return data, body
        raise MigrationError(f"{path}: unterminated frontmatter")
    return {}, text.strip("\n")


def read_state(root: Path, path: Path) -> dict[str, Any]:
    if not path.exists():
        return {}
    try:
        data = json.loads(resolve_inside_root(root, path).read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        raise MigrationError(f"{path}: invalid JSON: {exc}") from exc
    if not isinstance(data, dict):
        raise MigrationError(f"{path}: state file is not an object")
    return data


def map_status(status: str) -> tuple[str, tuple[str, ...], str | None]:
    try:
        return STATUS_TRANSITIONS[status]
    except KeyError as exc:
        raise MigrationError(f"unknown legacy status: {status!r}") from exc


def fit_title(title: str) -> str:
    if len(title) <= MAX_TITLE_CHARS:
        return title
    return title[: MAX_TITLE_CHARS - 1].rstrip() + "…"


def require_title(frontmatter: dict[str, Any], path: Path) -> str:
    title = frontmatter.get("title")
    if not isinstance(title, str) or not title.strip():
        raise MigrationError(f"{path}: missing title")
    return title.strip()


def rel_path(root: Path, path: Path) -> str:
    return path.relative_to(root).as_posix()


def scope_repos(scope: Any) -> tuple[str, ...]:
    repos: set[str] = set()
    if isinstance(scope, list):
        for entry in scope:
            if isinstance(entry, str) and ":" in entry:
                repo = entry.split(":", 1)[0].strip()
                if repo:
                    repos.add(repo)
    return tuple(sorted(repos))


def source_label(source_repo: str) -> str:
    name = source_repo.rstrip("/").rsplit("/", 1)[-1]
    if name.endswith(".git"):
        name = name[: -len(".git")]
    return f"source:{name}"


def make_labels(repos: tuple[str, ...], source_repo: str, extra: tuple[str, ...] = ()) -> tuple[str, ...]:
    labels = {f"repo:{repo}" for repo in repos if repo}
    labels.add(source_label(source_repo))
    labels.update(extra)
    return tuple(sorted(labels))


def make_metadata(
    *,
    legacy_id: str,
    legacy_slug: str,
    legacy_path: str,
    source_repo: str,
    legacy_status: str | None = None,
    legacy_state: dict[str, Any] | None = None,
    extra: dict[str, Any] | None = None,
) -> dict[str, Any]:
    metadata: dict[str, Any] = {
        "legacy_id": legacy_id,
        "legacy_slug": legacy_slug,
        "legacy_path": legacy_path,
        "legacy_state": legacy_state if legacy_state is not None else {},
        "source_repo": source_repo,
    }
    if legacy_status is not None:
        metadata["legacy_status"] = legacy_status
    if extra:
        metadata.update(extra)
    return metadata


def _design_dirs(root: Path) -> list[Path]:
    designs = root / "designs"
    if not designs.is_dir():
        return []
    return sorted(path for path in designs.iterdir() if path.is_dir() and not path.name.startswith("."))


def _feature_dirs(root: Path) -> list[Path]:
    features = root / "features"
    if not features.is_dir():
        return []
    return sorted(path for path in features.iterdir() if path.is_dir() and not path.name.startswith("."))


def _idea_dirs(root: Path) -> list[Path]:
    ideas = root / "ideas"
    if not ideas.is_dir():
        return []
    return sorted(path for path in ideas.iterdir() if path.is_dir() and not path.name.startswith("."))


def _task_dirs(feature_dir: Path) -> list[Path]:
    tasks = feature_dir / "tasks"
    if not tasks.is_dir():
        return []
    return sorted(path for path in tasks.iterdir() if path.is_dir() and not path.name.startswith("."))


def _review_files(feature_dir: Path) -> list[Path]:
    reviews = feature_dir / "reviews"
    if not reviews.is_dir():
        return []
    return sorted(path for path in reviews.iterdir() if path.is_file() and path.suffix == ".md")


def _count_principles(root: Path) -> int:
    principles = root / "principles"
    if not principles.is_dir():
        return 0
    count = len(list(principles.glob("*/principle.md")))
    count += len([path for path in principles.glob("*.md") if path.is_file()])
    return count


def build_plan(root: Path, source_repo: str = DEFAULT_SOURCE_REPO) -> MigrationPlan:
    root = root.resolve()
    if not root.is_dir():
        raise MigrationError(f"state checkout not found: {root}")

    beads: list[BeadSpec] = []
    edges: list[EdgeSpec] = []
    comments: list[CommentSpec] = []
    keys: set[str] = set()
    task_keys: set[str] = set()
    task_blockers: list[tuple[str, str]] = []
    designs: dict[str, dict[str, Any]] = {}

    def add_bead(spec: BeadSpec) -> None:
        if spec.key in keys:
            raise MigrationError(f"duplicate legacy id: {spec.key}")
        keys.add(spec.key)
        if len(spec.title) > MAX_TITLE_CHARS:
            metadata = dict(spec.metadata)
            metadata["legacy_title"] = spec.title
            spec = replace(spec, title=fit_title(spec.title), metadata=metadata)
        beads.append(spec)

    for design_dir in _design_dirs(root):
        design_path = design_dir / "design.md"
        if not design_path.is_file():
            continue
        slug = design_dir.name
        frontmatter, body = parse_frontmatter(root, design_path)
        title = require_title(frontmatter, design_path)
        scope = frontmatter.get("scope", [])
        repos = scope_repos(scope)
        state = read_state(root, design_dir / "state.json")
        raw_status = frontmatter.get("state") or state.get("status") or "current"
        if not isinstance(raw_status, str):
            raise MigrationError(f"{design_path}: state must be a string")
        status, extra_labels, close_reason = map_status(raw_status)
        design_key = f"design:{slug}"
        design_metadata = make_metadata(
            legacy_id=design_key,
            legacy_slug=slug,
            legacy_path=rel_path(root, design_path),
            source_repo=source_repo,
            legacy_status=raw_status,
            legacy_state=state,
            extra={"legacy_scope": scope} if isinstance(scope, list) else None,
        )
        add_bead(
            BeadSpec(
                key=design_key,
                bead_type="design",
                title=title,
                description=body,
                status=status,
                close_reason=close_reason,
                labels=make_labels(repos, source_repo, extra_labels),
                metadata=design_metadata,
            )
        )
        claim_keys: dict[str, str] = {}
        claims = frontmatter.get("claims", [])
        if not isinstance(claims, list):
            raise MigrationError(f"{design_path}: claims must be an array")
        for claim in claims:
            if not isinstance(claim, dict):
                raise MigrationError(f"{design_path}: claim must be a table")
            claim_id = claim.get("id")
            claim_text = claim.get("text")
            if not isinstance(claim_id, str) or not claim_id.strip():
                raise MigrationError(f"{design_path}: claim missing id")
            if not isinstance(claim_text, str) or not claim_text.strip():
                raise MigrationError(f"{design_path}: claim {claim_id} missing text")
            claim_id = claim_id.strip()
            if claim_id in claim_keys:
                raise MigrationError(f"{design_path}: duplicate claim id {claim_id}")
            claim_key = f"{design_key}#{claim_id}"
            claim_keys[claim_id] = claim_key
            add_bead(
                BeadSpec(
                    key=claim_key,
                    bead_type="claim",
                    title=claim_text.strip(),
                    description=claim_text.strip(),
                    status=status,
                    close_reason=close_reason,
                    labels=make_labels(repos, source_repo, extra_labels),
                    metadata=make_metadata(
                        legacy_id=claim_key,
                        legacy_slug=claim_id,
                        legacy_path=rel_path(root, design_path),
                        source_repo=source_repo,
                        legacy_status=raw_status,
                        legacy_state={},
                    ),
                )
            )
            edges.append(EdgeSpec(claim_key, design_key, "parent-child"))

        decisions_dir = design_dir / "decisions"
        if decisions_dir.is_dir():
            for decision_dir in sorted(
                path for path in decisions_dir.iterdir() if path.is_dir() and not path.name.startswith(".")
            ):
                decision_path = decision_dir / "decision.md"
                if not decision_path.is_file():
                    continue
                decision_slug = decision_dir.name
                decision_key = f"decision:{decision_slug}"
                decision_fm, decision_body = parse_frontmatter(root, decision_path)
                decision_title = require_title(decision_fm, decision_path)
                decision_state = read_state(root, decision_dir / "state.json")
                raw = decision_state.get("status") or "accepted"
                if not isinstance(raw, str):
                    raise MigrationError(f"{decision_path}: status must be a string")
                decision_status, decision_labels, decision_close = map_status(raw)
                add_bead(
                    BeadSpec(
                        key=decision_key,
                        bead_type="decision",
                        title=decision_title,
                        description=decision_body,
                        status=decision_status,
                        close_reason=decision_close,
                        labels=make_labels(repos, source_repo, decision_labels),
                        metadata=make_metadata(
                            legacy_id=decision_key,
                            legacy_slug=decision_slug,
                            legacy_path=rel_path(root, decision_path),
                            source_repo=source_repo,
                            legacy_status=raw,
                            legacy_state=decision_state,
                        ),
                    )
                )
                edges.append(EdgeSpec(decision_key, design_key, "parent-child"))
                justifies = decision_fm.get("justifies", [])
                if not isinstance(justifies, list):
                    raise MigrationError(f"{decision_path}: justifies must be an array")
                for claim_id in justifies:
                    if not isinstance(claim_id, str) or claim_id not in claim_keys:
                        raise MigrationError(
                            f"{decision_path}: justifies unknown claim {claim_id!r} in {design_key}"
                        )
                    edges.append(EdgeSpec(decision_key, claim_keys[claim_id], "relates-to"))

        designs[slug] = {"key": design_key, "repos": repos}

    for feature_dir in _feature_dirs(root):
        feature_path = feature_dir / "feature.md"
        if not feature_path.is_file():
            continue
        slug = feature_dir.name
        feature_key = f"feature:{slug}"
        frontmatter, body = parse_frontmatter(root, feature_path)
        title = require_title(frontmatter, feature_path)
        targets = frontmatter.get("targets", [])
        if not isinstance(targets, list):
            raise MigrationError(f"{feature_path}: targets must be an array")
        repos: set[str] = set()
        target_keys: list[str] = []
        for target in targets:
            if not isinstance(target, str) or not target.startswith("design:"):
                raise MigrationError(f"{feature_path}: unsupported target {target!r}")
            design_slug = target.split(":", 1)[1]
            if design_slug not in designs:
                raise MigrationError(f"{feature_path}: target design not found: {target}")
            target_keys.append(designs[design_slug]["key"])
            repos.update(designs[design_slug]["repos"])
        feature_repos = tuple(sorted(repos))
        state = read_state(root, feature_dir / "state.json")
        raw_status = state.get("status") or "proposed"
        if not isinstance(raw_status, str):
            raise MigrationError(f"{feature_path}: status must be a string")
        status, extra_labels, close_reason = map_status(raw_status)
        add_bead(
            BeadSpec(
                key=feature_key,
                bead_type="feature",
                title=title,
                description=body,
                status=status,
                close_reason=close_reason,
                labels=make_labels(feature_repos, source_repo, extra_labels),
                metadata=make_metadata(
                    legacy_id=feature_key,
                    legacy_slug=slug,
                    legacy_path=rel_path(root, feature_path),
                    source_repo=source_repo,
                    legacy_status=raw_status,
                    legacy_state=state,
                ),
            )
        )
        for target_key in target_keys:
            edges.append(EdgeSpec(feature_key, target_key, "tracks"))

        for task_dir in _task_dirs(feature_dir):
            task_path = task_dir / "task.md"
            if not task_path.is_file():
                continue
            task_slug = task_dir.name
            task_key = f"task:{task_slug}"
            if task_key in task_keys:
                raise MigrationError(f"{task_path}: duplicate task slug {task_slug}")
            task_keys.add(task_key)
            task_fm, task_body = parse_frontmatter(root, task_path)
            task_title = require_title(task_fm, task_path)
            verify = task_fm.get("verify", "")
            description = task_body
            if isinstance(verify, str) and verify.strip() and verify.strip() not in description:
                description = (
                    f"{description}\n\n## Verify command\n\n{verify.strip()}".strip()
                )
            task_state = read_state(root, task_dir / "state.json")
            raw_task_status = task_state.get("status") or "todo"
            if not isinstance(raw_task_status, str):
                raise MigrationError(f"{task_path}: status must be a string")
            task_status, task_extra_labels, task_close = map_status(raw_task_status)
            add_bead(
                BeadSpec(
                    key=task_key,
                    bead_type="task",
                    title=task_title,
                    description=description,
                    status=task_status,
                    close_reason=task_close,
                    labels=make_labels(feature_repos, source_repo, task_extra_labels),
                    metadata=make_metadata(
                        legacy_id=task_key,
                        legacy_slug=task_slug,
                        legacy_path=rel_path(root, task_path),
                        source_repo=source_repo,
                        legacy_status=raw_task_status,
                        legacy_state=task_state,
                    ),
                )
            )
            edges.append(EdgeSpec(task_key, feature_key, "parent-child"))
            blocked_by = task_fm.get("blocked_by", [])
            if not isinstance(blocked_by, list):
                raise MigrationError(f"{task_path}: blocked_by must be an array")
            for blocker in blocked_by:
                if not isinstance(blocker, str) or not blocker.startswith("task:"):
                    raise MigrationError(f"{task_path}: unsupported blocked_by {blocker!r}")
                task_blockers.append((task_key, blocker))

        for review_path in _review_files(feature_dir):
            _, review_body = parse_frontmatter(root, review_path)
            text = review_body if review_body.strip() else review_path.read_text(encoding="utf-8").strip()
            if not text.strip():
                continue
            comments.append(CommentSpec(feature_key, text.strip(), rel_path(root, review_path)))

    for task_key, blocker in task_blockers:
        if blocker not in task_keys:
            raise MigrationError(f"{task_key}: blocked_by unknown task {blocker}")
        edges.append(EdgeSpec(task_key, blocker, "blocks"))

    for idea_dir in _idea_dirs(root):
        idea_path = idea_dir / "idea.md"
        if not idea_path.is_file():
            continue
        slug = idea_dir.name
        idea_key = f"idea:{slug}"
        frontmatter, body = parse_frontmatter(root, idea_path)
        title = require_title(frontmatter, idea_path)
        state = read_state(root, idea_dir / "state.json")
        raw_status = state.get("status") or "open"
        if not isinstance(raw_status, str):
            raise MigrationError(f"{idea_path}: status must be a string")
        status, extra_labels, close_reason = map_status(raw_status)
        add_bead(
            BeadSpec(
                key=idea_key,
                bead_type="idea",
                title=title,
                description=body,
                status=status,
                close_reason=close_reason,
                labels=make_labels((), source_repo, extra_labels),
                metadata=make_metadata(
                    legacy_id=idea_key,
                    legacy_slug=slug,
                    legacy_path=rel_path(root, idea_path),
                    source_repo=source_repo,
                    legacy_status=raw_status,
                    legacy_state=state,
                ),
            )
        )

    edges.sort(key=lambda edge: (edge.source, edge.target, edge.kind))
    comments.sort(key=lambda comment: comment.path)
    return MigrationPlan(
        source_repo=source_repo,
        beads=tuple(beads),
        edges=tuple(edges),
        comments=tuple(comments),
        principles_skipped=_count_principles(root),
    )


def summarize(plan: MigrationPlan, *, dry_run: bool) -> dict[str, Any]:
    beads = Counter(bead.bead_type for bead in plan.beads)
    edges = Counter(edge.kind for edge in plan.edges)
    return {
        "dry_run": dry_run,
        "beads": dict(sorted(beads.items())),
        "beads_total": len(plan.beads),
        "edges": dict(sorted(edges.items())),
        "edges_total": len(plan.edges),
        "comments": len(plan.comments),
        "principles_skipped": plan.principles_skipped,
    }


class BdClient:
    """Thin subprocess wrapper around `bd`."""

    def __init__(self, bd: str = "bd") -> None:
        self.bd = bd

    def run(self, args: list[str], *, input_text: str | None = None) -> str:
        command = [self.bd, *args]
        try:
            proc = subprocess.run(
                command,
                input=input_text,
                text=True,
                encoding="utf-8",
                capture_output=True,
                check=False,
            )
        except OSError as exc:
            raise MigrationError(f"cannot run {self.bd}: {exc}") from exc
        if proc.returncode != 0:
            detail = proc.stderr.strip() or proc.stdout.strip()
            raise MigrationError(f"bd {' '.join(args[:3])} failed ({proc.returncode}): {detail}")
        return proc.stdout

    def list_all(self) -> list[Any]:
        raw = self.run(["list", "--json", "--all"]).strip()
        if not raw:
            return []
        try:
            data = json.loads(raw)
        except json.JSONDecodeError as exc:
            raise MigrationError(f"bd list returned invalid JSON: {exc}") from exc
        if not isinstance(data, list):
            raise MigrationError("bd list returned a non-list")
        return data

    def context(self) -> dict[str, Any]:
        try:
            data = json.loads(self.run(["context", "--json"]))
        except json.JSONDecodeError as exc:
            raise MigrationError(f"bd context returned invalid JSON: {exc}") from exc
        if not isinstance(data, dict):
            raise MigrationError("bd context returned a non-object")
        return data

    def config_set(self, key: str, value: str) -> None:
        self.run(["config", "set", key, value])

    def where(self) -> str:
        return self.run(["where"])

    def create(self, spec: BeadSpec) -> str:
        args = [
            "create",
            "--json",
            "--type",
            spec.bead_type,
            "--title",
            spec.title,
            "--status",
            "open" if spec.status == "closed" else spec.status,
            "--body-file",
            "-",
            "--metadata",
            json.dumps(spec.metadata, sort_keys=True, separators=(",", ":"), ensure_ascii=False),
        ]
        if spec.labels:
            args.extend(["--labels", ",".join(spec.labels)])
        if not spec.description.strip():
            args.append("--allow-empty-description")
        raw = self.run(args, input_text=spec.description)
        try:
            data = json.loads(raw)
        except json.JSONDecodeError as exc:
            raise MigrationError(f"bd create returned invalid JSON: {exc}") from exc
        if not isinstance(data, dict) or not isinstance(data.get("id"), str) or not data["id"]:
            raise MigrationError("bd create returned no issue id")
        return data["id"]

    def dep_add(self, issue: str, depends_on: str, kind: str) -> None:
        self.run(["dep", "add", issue, depends_on, "--type", kind])

    def dep_edges(self, issues: list[str]) -> set[tuple[str, str, str]]:
        if not issues:
            return set()
        raw = self.run(["dep", "list", *issues, "--json"]).strip()
        if not raw:
            return set()
        try:
            data = json.loads(raw)
        except json.JSONDecodeError as exc:
            raise MigrationError(f"bd dep list returned invalid JSON: {exc}") from exc
        if not isinstance(data, list):
            raise MigrationError("bd dep list returned a non-list")
        single = issues[0] if len(issues) == 1 else None
        edges: set[tuple[str, str, str]] = set()
        for record in data:
            if not isinstance(record, dict):
                raise MigrationError("bd dep list returned a non-object record")
            if {"issue_id", "depends_on_id", "type"} <= record.keys():
                source = record["issue_id"]
                target = record["depends_on_id"]
                kind = record["type"]
            elif single is not None and {"id", "dependency_type"} <= record.keys():
                source = single
                target = record["id"]
                kind = record["dependency_type"]
            else:
                raise MigrationError("bd dep list returned an unexpected dependency record")
            if not all(isinstance(value, str) and value for value in (source, target, kind)):
                raise MigrationError("bd dep list returned an incomplete dependency record")
            edges.add((source, target, kind))
        return edges

    def comment(self, issue: str, text: str) -> None:
        self.run(["comment", issue, "--stdin"], input_text=text)

    def comments(self, issue: str) -> list[str]:
        raw = self.run(["comments", issue, "--json"]).strip()
        if not raw:
            return []
        try:
            data = json.loads(raw)
        except json.JSONDecodeError as exc:
            raise MigrationError(f"bd comments returned invalid JSON: {exc}") from exc
        if not isinstance(data, list):
            raise MigrationError("bd comments returned a non-list")
        texts: list[str] = []
        for record in data:
            if not isinstance(record, dict) or not isinstance(record.get("text"), str):
                raise MigrationError("bd comments returned a malformed comment")
            texts.append(record["text"])
        return texts

    def close(self, issue: str, reason: str) -> None:
        self.run(["close", issue, "--reason", reason, "--force"])


def validate_workspace(client: BdClient) -> None:
    context = client.context()
    backend = context.get("backend")
    if backend != "http":
        raise MigrationError(
            f"workspace must be the estate HTTP client workspace (backend={backend!r})"
        )
    where = client.where()
    match = re.search(r"^\s*prefix:\s*(\S+)\s*$", where, re.MULTILINE)
    prefix = match.group(1) if match else None
    if prefix != ESTATE_PREFIX:
        raise MigrationError(
            f"estate workspace prefix must be {ESTATE_PREFIX!r}; found {prefix!r}"
        )


def existing_beads(plan: MigrationPlan, existing: list[Any]) -> tuple[dict[str, str], dict[str, str]]:
    """Map an interrupted import's existing beads back to legacy ids/statuses."""
    plan_keys = {bead.key for bead in plan.beads}
    id_map: dict[str, str] = {}
    status_by_key: dict[str, str] = {}
    for issue in existing:
        metadata = issue.get("metadata") if isinstance(issue, dict) else None
        legacy_id = metadata.get("legacy_id") if isinstance(metadata, dict) else None
        source_repo = metadata.get("source_repo") if isinstance(metadata, dict) else None
        issue_id = issue.get("id") if isinstance(issue, dict) else None
        if (
            not isinstance(issue_id, str)
            or not issue_id
            or not isinstance(legacy_id, str)
            or legacy_id not in plan_keys
            or source_repo != plan.source_repo
        ):
            raise MigrationError(
                f"estate database is not empty ({len(existing)} beads); "
                "refusing to import over unrelated existing state"
            )
        if legacy_id in id_map:
            raise MigrationError(f"estate database has duplicate legacy id {legacy_id}")
        id_map[legacy_id] = issue_id
        status = issue.get("status")
        if isinstance(status, str):
            status_by_key[legacy_id] = status
    return id_map, status_by_key


def execute_plan(plan: MigrationPlan, client: BdClient) -> dict[str, str]:
    validate_workspace(client)
    existing = client.list_all()
    id_map, status_by_key = existing_beads(plan, existing)
    client.config_set("types.custom", CUSTOM_TYPES)

    for bead in plan.beads:
        if bead.key in id_map:
            continue
        new_id = client.create(bead)
        if new_id in id_map.values():
            raise MigrationError(f"bd create returned duplicate id {new_id}")
        id_map[bead.key] = new_id

    existing_edges = client.dep_edges(list(id_map.values()))
    for edge in plan.edges:
        try:
            source = id_map[edge.source]
        except KeyError as exc:
            raise MigrationError(f"unknown edge source {edge.source}") from exc
        try:
            target = id_map[edge.target]
        except KeyError as exc:
            raise MigrationError(f"unknown edge target {edge.target}") from exc
        key = (source, target, edge.kind)
        if key in existing_edges:
            continue
        client.dep_add(source, target, edge.kind)
        existing_edges.add(key)

    comments_by_feature: dict[str, list[CommentSpec]] = {}
    for comment in plan.comments:
        comments_by_feature.setdefault(comment.feature, []).append(comment)
    for feature_key, comments in comments_by_feature.items():
        try:
            feature_id = id_map[feature_key]
        except KeyError as exc:
            raise MigrationError(f"unknown comment feature {feature_key}") from exc
        existing_texts = Counter(client.comments(feature_id))
        for comment in comments:
            if existing_texts[comment.text] > 0:
                existing_texts[comment.text] -= 1
                continue
            client.comment(feature_id, comment.text)

    for bead in reversed(plan.beads):
        if bead.status == "closed" and status_by_key.get(bead.key) != "closed":
            client.close(id_map[bead.key], bead.close_reason or "legacy closed")

    return id_map


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Import an ai-sdlc-state checkout into the estate beads graph"
    )
    parser.add_argument("state_root", type=Path, help="path to the old ai-sdlc-state checkout")
    parser.add_argument("--bd", default="bd", help="bd executable (default: bd from PATH)")
    parser.add_argument(
        "--source-repo",
        default=DEFAULT_SOURCE_REPO,
        help=f"legacy state repository name for metadata/labels (default: {DEFAULT_SOURCE_REPO})",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="build and print the migration summary without running bd",
    )
    args = parser.parse_args(argv)

    try:
        plan = build_plan(args.state_root, args.source_repo)
        if not args.dry_run:
            execute_plan(plan, BdClient(args.bd))
        print(json.dumps(summarize(plan, dry_run=args.dry_run), indent=2, sort_keys=True))
    except MigrationError as exc:
        print(f"migrate: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
