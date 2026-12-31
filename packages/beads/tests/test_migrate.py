"""Fixture tests for the ai-sdlc-state to beads migration script."""

from __future__ import annotations

import contextlib
import io
import json
import os
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

import migrate  # noqa: E402


DESIGN_MD = """+++
title = "Resilient estate"
state = "current"
scope = ["homelab-nix:modules", "estate:docs"]
principles = { "principle:files-are-the-record" = "deadbeef" }
[[claims]]
id = "A1"
text = "The service is supervised."
check = { kind = "grep", pattern = "supervised-secret-pattern", path = "homelab-nix:modules/service.nix" }
[[claims]]
id = "A2"
text = "Recovery is rehearsed."
check = { kind = "judgement", evidence = "review" }
+++

# Resilient estate

Design body prose.
"""

DECISION_MD = """+++
title = "Keep tokens runtime-only"
date = "2026-12-31"
justifies = ["A1"]
principles = { "principle:files-are-the-record" = "deadbeef" }
+++

## Context

Decision body prose.
"""

FEATURE_MD = """+++
title = "Move the service"
opened = "2026-12-31"
targets = ["design:resilience"]
principles = { "principle:files-are-the-record" = "deadbeef" }
+++

## Intent

Feature body prose.
"""

FEATURE_STATE = {
    "approval": {"at": "2026-12-31T00:00:00+00:00", "sha": "approval-sha"},
    "priority": 80,
    "status": "done",
    "lands": {
        "claims": ["design:resilience#A1"],
        "commits": {"homelab-nix": "abc123"},
    },
}


def task_md(title: str, verify: str, blocked_by: list[str] | None = None) -> str:
    blockers = json.dumps(blocked_by or [])
    return f"""+++
title = "{title}"
blocked_by = {blockers}
verify = "{verify}"
+++

## What lands

Body for {title}.
"""


def write_fixture(root: Path) -> None:
    def write(rel: str, content: str) -> None:
        path = root / rel
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content, encoding="utf-8")

    def write_json(rel: str, payload: object) -> None:
        write(rel, json.dumps(payload, indent=2) + "\n")

    write("designs/resilience/design.md", DESIGN_MD)
    write_json(
        "designs/resilience/state.json",
        {"verified": {"at": "2026-12-31", "commits": {"estate": "abc"}}},
    )
    write("designs/resilience/decisions/keep-tokens/decision.md", DECISION_MD)
    write_json("designs/resilience/decisions/keep-tokens/state.json", {"status": "accepted"})

    write("features/service-cutover/feature.md", FEATURE_MD)
    write_json("features/service-cutover/state.json", FEATURE_STATE)
    write("features/service-cutover/reviews/2026-12-31T000000Z.md", "# Review record\n\nApproved after tests.\n")

    write(
        "features/service-cutover/tasks/wire-service/task.md",
        task_md("Wire the service", "nix build .#all-checks"),
    )
    write_json("features/service-cutover/tasks/wire-service/state.json", {"status": "todo"})
    write(
        "features/service-cutover/tasks/verify-service/task.md",
        task_md("Verify the service", "pytest -q", ["task:wire-service"]),
    )
    write_json("features/service-cutover/tasks/verify-service/state.json", {"status": "review"})
    write(
        "features/service-cutover/tasks/ship-service/task.md",
        task_md("Ship the service", "echo shipped", ["task:verify-service"]),
    )
    write_json("features/service-cutover/tasks/ship-service/state.json", {"status": "done"})
    write(
        "features/service-cutover/tasks/drop-service/task.md",
        task_md("Drop the service", "echo dropped", ["task:wire-service"]),
    )
    write_json("features/service-cutover/tasks/drop-service/state.json", {"status": "abandoned"})
    write(
        "features/service-cutover/tasks/active-service/task.md",
        task_md("Active the service", "true"),
    )
    write_json("features/service-cutover/tasks/active-service/state.json", {"status": "active"})

    write(
        "ideas/faster-restore/idea.md",
        """+++
title = "Faster restore"
opened = "2026-12-31"
next = "spike"
+++

## Question

Can restore be faster?
""",
    )
    write_json("ideas/faster-restore/state.json", {"status": "open"})

    write(
        "principles/files-are-the-record/principle.md",
        """+++
title = "Files are the record"
+++

Principle prose must not become a bead.
""",
    )


class FakeClient:
    def __init__(
        self,
        *,
        existing: list[object] | None = None,
        existing_edges: set[tuple[str, str, str]] | None = None,
        existing_comments: dict[str, list[str]] | None = None,
        backend: str = "http",
        prefix: str = "sdlc",
    ):
        self.existing = existing or []
        self.existing_edges = existing_edges or set()
        self.existing_comments = existing_comments or {}
        self.backend = backend
        self.prefix = prefix
        self.calls: list[tuple[object, ...]] = []
        self.next_id = 0

    def list_all(self) -> list[object]:
        self.calls.append(("list_all",))
        return list(self.existing)

    def context(self) -> dict[str, object]:
        self.calls.append(("context",))
        return {"backend": self.backend}

    def config_set(self, key: str, value: str) -> None:
        self.calls.append(("config_set", key, value))

    def where(self) -> str:
        self.calls.append(("where",))
        return f"/workspace/.beads\n  prefix: {self.prefix}\n  database: /workspace/.beads\n"

    def create(self, spec: migrate.BeadSpec) -> str:
        self.calls.append(("create", spec))
        self.next_id += 1
        return f"sdlc-new-{self.next_id}"

    def dep_add(self, issue: str, depends_on: str, kind: str) -> None:
        self.calls.append(("dep_add", issue, depends_on, kind))

    def dep_edges(self, issues: list[str]) -> set[tuple[str, str, str]]:
        self.calls.append(("dep_edges", tuple(issues)))
        return set(self.existing_edges)

    def comment(self, issue: str, text: str) -> None:
        self.calls.append(("comment", issue, text))

    def comments(self, issue: str) -> list[str]:
        self.calls.append(("comments", issue))
        return list(self.existing_comments.get(issue, []))

    def close(self, issue: str, reason: str) -> None:
        self.calls.append(("close", issue, reason))


class MigrationPlanTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.tmp = tempfile.TemporaryDirectory()
        cls.root = Path(cls.tmp.name)
        write_fixture(cls.root)
        cls.plan = migrate.build_plan(cls.root, "smores56/ai-sdlc-state")
        cls.by_key = {bead.key: bead for bead in cls.plan.beads}

    @classmethod
    def tearDownClass(cls) -> None:
        cls.tmp.cleanup()

    def test_node_types_and_counts(self) -> None:
        summary = migrate.summarize(self.plan, dry_run=True)
        self.assertEqual(
            summary,
            {
                "dry_run": True,
                "beads": {
                    "claim": 2,
                    "decision": 1,
                    "design": 1,
                    "feature": 1,
                    "idea": 1,
                    "task": 5,
                },
                "beads_total": 11,
                "edges": {
                    "blocks": 3,
                    "parent-child": 8,
                    "relates-to": 1,
                    "tracks": 1,
                },
                "edges_total": 13,
                "comments": 1,
                "principles_skipped": 1,
            },
        )
        self.assertNotIn("principle:files-are-the-record", self.by_key)
        self.assertFalse(any("principle" in bead.key for bead in self.plan.beads))

    def test_claim_prose_only_drops_checks_and_pins(self) -> None:
        claim = self.by_key["design:resilience#A1"]
        self.assertEqual(claim.bead_type, "claim")
        self.assertEqual(claim.title, "The service is supervised.")
        self.assertEqual(claim.description, "The service is supervised.")
        self.assertNotIn("check", claim.metadata)
        self.assertNotIn("supervised-secret-pattern", json.dumps(claim.metadata))
        self.assertNotIn("grep", json.dumps(claim.metadata))
        self.assertEqual(claim.metadata["legacy_state"], {})
        self.assertEqual(claim.metadata["legacy_id"], "design:resilience#A1")
        self.assertEqual(claim.metadata["legacy_slug"], "A1")
        self.assertEqual(claim.metadata["legacy_path"], "designs/resilience/design.md")

        second = self.by_key["design:resilience#A2"]
        self.assertEqual(second.title, "Recovery is rehearsed.")
        self.assertNotIn("judgement", json.dumps(second.metadata))
        self.assertNotIn("evidence", json.dumps(second.metadata))

        all_metadata = json.dumps([bead.metadata for bead in self.plan.beads], sort_keys=True)
        self.assertNotIn("principle:files-are-the-record", all_metadata)
        self.assertNotIn("deadbeef", all_metadata)

    def test_metadata_and_labels(self) -> None:
        design = self.by_key["design:resilience"]
        self.assertEqual(design.metadata["legacy_id"], "design:resilience")
        self.assertEqual(design.metadata["legacy_slug"], "resilience")
        self.assertEqual(design.metadata["legacy_path"], "designs/resilience/design.md")
        self.assertEqual(design.metadata["legacy_status"], "current")
        self.assertEqual(design.metadata["legacy_state"]["verified"]["at"], "2026-12-31")
        self.assertEqual(
            design.metadata["legacy_scope"],
            ["homelab-nix:modules", "estate:docs"],
        )
        self.assertIn("repo:homelab-nix", design.labels)
        self.assertIn("repo:estate", design.labels)
        self.assertIn("source:ai-sdlc-state", design.labels)

        feature = self.by_key["feature:service-cutover"]
        self.assertEqual(feature.metadata["legacy_id"], "feature:service-cutover")
        self.assertEqual(feature.metadata["legacy_slug"], "service-cutover")
        self.assertEqual(feature.metadata["legacy_path"], "features/service-cutover/feature.md")
        self.assertEqual(feature.metadata["legacy_status"], "done")
        self.assertEqual(feature.metadata["legacy_state"], FEATURE_STATE)
        self.assertEqual(feature.metadata["legacy_state"]["priority"], 80)
        self.assertEqual(feature.metadata["legacy_state"]["approval"]["sha"], "approval-sha")
        self.assertIn("land", json.dumps(feature.metadata["legacy_state"]))
        self.assertEqual(feature.metadata["source_repo"], "smores56/ai-sdlc-state")
        self.assertIn("repo:homelab-nix", feature.labels)
        self.assertIn("repo:estate", feature.labels)

        decision = self.by_key["decision:keep-tokens"]
        self.assertEqual(decision.metadata["legacy_path"], "designs/resilience/decisions/keep-tokens/decision.md")
        self.assertEqual(decision.metadata["legacy_status"], "accepted")
        self.assertIn("repo:homelab-nix", decision.labels)
        self.assertIn("repo:estate", decision.labels)

        idea = self.by_key["idea:faster-restore"]
        self.assertEqual(idea.metadata["legacy_path"], "ideas/faster-restore/idea.md")
        self.assertEqual(idea.metadata["legacy_status"], "open")
        self.assertEqual(idea.labels, ("source:ai-sdlc-state",))

        for bead in self.plan.beads:
            self.assertEqual(bead.metadata["source_repo"], "smores56/ai-sdlc-state")
            self.assertEqual(bead.metadata["legacy_id"], bead.key)
            self.assertTrue(bead.metadata["legacy_slug"])
            self.assertTrue(bead.metadata["legacy_path"])
            self.assertIn("legacy_state", bead.metadata)
            self.assertIn("source:ai-sdlc-state", bead.labels)

    def test_long_titles_are_bounded_and_preserved_in_metadata(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            design_title = "Design " + "x" * 300
            claim_text = "Claim " + "y" * 300
            design_file = root / "designs/long/design.md"
            design_file.parent.mkdir(parents=True)
            design_file.write_text(
                "+++\n"
                f'title = "{design_title}"\n'
                '[[claims]]\n'
                'id = "L1"\n'
                f'text = "{claim_text}"\n'
                "+++\n\nBody.\n",
                encoding="utf-8",
            )
            plan = migrate.build_plan(root, "smores56/ai-sdlc-state")
            by_key = {bead.key: bead for bead in plan.beads}
            for key, original in [
                ("design:long", design_title),
                ("design:long#L1", claim_text),
            ]:
                bead = by_key[key]
                self.assertEqual(len(bead.title), migrate.MAX_TITLE_CHARS)
                self.assertTrue(bead.title.endswith("…"))
                self.assertEqual(bead.metadata["legacy_title"], original)
            self.assertEqual(by_key["design:long#L1"].description, claim_text)

    def test_status_mapping(self) -> None:
        self.assertEqual(migrate.map_status("proposed"), ("open", (), None))
        self.assertEqual(migrate.map_status("todo"), ("open", (), None))
        self.assertEqual(migrate.map_status("active"), ("in_progress", (), None))
        self.assertEqual(migrate.map_status("review"), ("in_progress", ("review",), None))
        self.assertEqual(migrate.map_status("done"), ("closed", (), "done"))
        self.assertEqual(migrate.map_status("abandoned"), ("closed", (), "abandoned"))
        with self.assertRaises(migrate.MigrationError):
            migrate.map_status("mystery")

        feature = self.by_key["feature:service-cutover"]
        self.assertEqual(feature.status, "closed")
        self.assertEqual(feature.close_reason, "done")

        wire = self.by_key["task:wire-service"]
        self.assertEqual(wire.status, "open")
        self.assertIsNone(wire.close_reason)
        self.assertEqual(wire.metadata["legacy_status"], "todo")

        verify = self.by_key["task:verify-service"]
        self.assertEqual(verify.status, "in_progress")
        self.assertIn("review", verify.labels)
        self.assertEqual(verify.metadata["legacy_status"], "review")

        active = self.by_key["task:active-service"]
        self.assertEqual(active.status, "in_progress")
        self.assertNotIn("review", active.labels)

        ship = self.by_key["task:ship-service"]
        self.assertEqual((ship.status, ship.close_reason), ("closed", "done"))
        drop = self.by_key["task:drop-service"]
        self.assertEqual((drop.status, drop.close_reason), ("closed", "abandoned"))

    def test_edges_and_verify_text(self) -> None:
        edges = {(edge.source, edge.target, edge.kind) for edge in self.plan.edges}
        expected = {
            ("design:resilience#A1", "design:resilience", "parent-child"),
            ("design:resilience#A2", "design:resilience", "parent-child"),
            ("decision:keep-tokens", "design:resilience", "parent-child"),
            ("decision:keep-tokens", "design:resilience#A1", "relates-to"),
            ("feature:service-cutover", "design:resilience", "tracks"),
            ("task:wire-service", "feature:service-cutover", "parent-child"),
            ("task:verify-service", "feature:service-cutover", "parent-child"),
            ("task:ship-service", "feature:service-cutover", "parent-child"),
            ("task:drop-service", "feature:service-cutover", "parent-child"),
            ("task:active-service", "feature:service-cutover", "parent-child"),
            ("task:verify-service", "task:wire-service", "blocks"),
            ("task:ship-service", "task:verify-service", "blocks"),
            ("task:drop-service", "task:wire-service", "blocks"),
        }
        self.assertEqual(edges, expected)
        self.assertEqual(self.plan.edges, tuple(sorted(self.plan.edges, key=lambda e: (e.source, e.target, e.kind))))

        self.assertIn("nix build .#all-checks", self.by_key["task:wire-service"].description)
        self.assertIn("pytest -q", self.by_key["task:verify-service"].description)
        self.assertIn("echo shipped", self.by_key["task:ship-service"].description)
        self.assertIn("## Verify command", self.by_key["task:verify-service"].description)

    def test_reviews_become_feature_comments(self) -> None:
        self.assertEqual(len(self.plan.comments), 1)
        comment = self.plan.comments[0]
        self.assertEqual(comment.feature, "feature:service-cutover")
        self.assertIn("Approved after tests.", comment.text)
        self.assertEqual(comment.path, "features/service-cutover/reviews/2026-12-31T000000Z.md")

    def test_dry_run_cli_does_not_invoke_bd(self) -> None:
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            code = migrate.main([str(self.root), "--bd", "/nonexistent/bd", "--dry-run"])
        self.assertEqual(code, 0)
        summary = json.loads(out.getvalue())
        self.assertTrue(summary["dry_run"])
        self.assertEqual(summary["beads_total"], 11)
        self.assertEqual(summary["edges_total"], 13)


class MigrationExecutionTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls) -> None:
        cls.tmp = tempfile.TemporaryDirectory()
        cls.root = Path(cls.tmp.name)
        write_fixture(cls.root)
        cls.plan = migrate.build_plan(cls.root, "smores56/ai-sdlc-state")

    @classmethod
    def tearDownClass(cls) -> None:
        cls.tmp.cleanup()

    def test_execute_creates_nodes_edges_comments_and_closes(self) -> None:
        client = FakeClient()
        id_map = migrate.execute_plan(self.plan, client)

        self.assertEqual(set(id_map), {bead.key for bead in self.plan.beads})
        self.assertEqual(client.calls[0], ("context",))
        self.assertEqual(client.calls[1], ("where",))
        self.assertEqual(client.calls[2], ("list_all",))
        self.assertEqual(client.calls[3], ("config_set", "types.custom", "design,claim,idea"))

        creates = [call for call in client.calls if call[0] == "create"]
        self.assertEqual([call[1].key for call in creates], [bead.key for bead in self.plan.beads])
        dep_calls = [call for call in client.calls if call[0] == "dep_add"]
        expected_deps = [
            (id_map[edge.source], id_map[edge.target], edge.kind) for edge in self.plan.edges
        ]
        self.assertEqual([call[1:] for call in dep_calls], expected_deps)

        comments = [call for call in client.calls if call[0] == "comment"]
        self.assertEqual(
            comments,
            [("comment", id_map["feature:service-cutover"], self.plan.comments[0].text)],
        )
        closes = [call for call in client.calls if call[0] == "close"]
        self.assertEqual(
            {(call[1], call[2]) for call in closes},
            {
                (id_map["feature:service-cutover"], "done"),
                (id_map["task:ship-service"], "done"),
                (id_map["task:drop-service"], "abandoned"),
            },
        )
        self.assertEqual(len(closes), 3)

    def test_reimport_guard_refuses_non_empty_database(self) -> None:
        client = FakeClient(existing=[{"id": "sdlc-existing"}])
        with self.assertRaisesRegex(migrate.MigrationError, "not empty"):
            migrate.execute_plan(self.plan, client)
        self.assertEqual(
            client.calls,
            [("context",), ("where",), ("list_all",)],
        )

    def test_resume_skips_existing_beads_edges_comments_and_closes(self) -> None:
        existing = [
            {
                "id": "sdlc-old-design",
                "status": "open",
                "metadata": {
                    "legacy_id": "design:resilience",
                    "source_repo": "smores56/ai-sdlc-state",
                },
            },
            {
                "id": "sdlc-old-claim",
                "status": "open",
                "metadata": {
                    "legacy_id": "design:resilience#A1",
                    "source_repo": "smores56/ai-sdlc-state",
                },
            },
            {
                "id": "sdlc-old-feature",
                "status": "closed",
                "metadata": {
                    "legacy_id": "feature:service-cutover",
                    "source_repo": "smores56/ai-sdlc-state",
                },
            },
            {
                "id": "sdlc-old-wire",
                "status": "open",
                "metadata": {
                    "legacy_id": "task:wire-service",
                    "source_repo": "smores56/ai-sdlc-state",
                },
            },
            {
                "id": "sdlc-old-ship",
                "status": "closed",
                "metadata": {
                    "legacy_id": "task:ship-service",
                    "source_repo": "smores56/ai-sdlc-state",
                },
            },
        ]
        existing_edges = {
            ("sdlc-old-claim", "sdlc-old-design", "parent-child"),
            ("sdlc-old-wire", "sdlc-old-feature", "parent-child"),
        }
        existing_comments = {
            "sdlc-old-feature": ["# Review record\n\nApproved after tests."],
        }
        client = FakeClient(
            existing=existing,
            existing_edges=existing_edges,
            existing_comments=existing_comments,
        )
        id_map = migrate.execute_plan(self.plan, client)

        existing_keys = {
            "design:resilience",
            "design:resilience#A1",
            "feature:service-cutover",
            "task:wire-service",
            "task:ship-service",
        }
        creates = [call[1].key for call in client.calls if call[0] == "create"]
        self.assertEqual(creates, [bead.key for bead in self.plan.beads if bead.key not in existing_keys])
        self.assertEqual(id_map["design:resilience"], "sdlc-old-design")
        self.assertEqual(id_map["task:ship-service"], "sdlc-old-ship")
        self.assertEqual(client.calls[2], ("list_all",))

        dep_calls = {(call[1], call[2], call[3]) for call in client.calls if call[0] == "dep_add"}
        self.assertNotIn(("sdlc-old-claim", "sdlc-old-design", "parent-child"), dep_calls)
        self.assertNotIn(("sdlc-old-wire", "sdlc-old-feature", "parent-child"), dep_calls)
        self.assertEqual(len(dep_calls), len(self.plan.edges) - len(existing_edges))

        self.assertFalse([call for call in client.calls if call[0] == "comment"])
        comment_queries = [call for call in client.calls if call[0] == "comments"]
        self.assertEqual(comment_queries, [("comments", "sdlc-old-feature")])

        closes = {(call[1], call[2]) for call in client.calls if call[0] == "close"}
        self.assertNotIn(("sdlc-old-feature", "done"), closes)
        self.assertNotIn(("sdlc-old-ship", "done"), closes)
        self.assertEqual(
            closes,
            {
                (id_map["task:drop-service"], "abandoned"),
            },
        )

    def test_workspace_guards_backend_and_prefix(self) -> None:
        client = FakeClient(backend="dolt")
        with self.assertRaisesRegex(migrate.MigrationError, "HTTP client workspace"):
            migrate.execute_plan(self.plan, client)
        self.assertNotIn("create", [call[0] for call in client.calls])
        self.assertNotIn("config_set", [call[0] for call in client.calls])

        client = FakeClient(prefix="other")
        with self.assertRaisesRegex(migrate.MigrationError, "prefix"):
            migrate.execute_plan(self.plan, client)
        self.assertNotIn("create", [call[0] for call in client.calls])
        self.assertNotIn("config_set", [call[0] for call in client.calls])
        self.assertNotIn("list_all", [call[0] for call in client.calls])

    def test_symlinks_escaping_state_root_are_rejected(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            root = base / "state"
            write_fixture(root)
            outside = base / "secret.txt"
            outside.write_text("do-not-import", encoding="utf-8")

            review_link = root / "features/service-cutover/reviews/link.md"
            review_link.symlink_to(outside)
            with self.assertRaisesRegex(migrate.MigrationError, "resolves outside state root"):
                migrate.build_plan(root)
            review_link.unlink()

            state_path = root / "features/service-cutover/tasks/wire-service/state.json"
            state_path.unlink()
            state_path.symlink_to(outside)
            with self.assertRaisesRegex(migrate.MigrationError, "resolves outside state root"):
                migrate.build_plan(root)

    def test_dangling_target_is_an_error(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "features/broken").mkdir(parents=True)
            (root / "features/broken/feature.md").write_text(
                '+++\ntitle = "Broken"\ntargets = ["design:missing"]\n+++\n\nBody.\n',
                encoding="utf-8",
            )
            (root / "features/broken/state.json").write_text('{"status": "proposed"}\n', encoding="utf-8")
            with self.assertRaisesRegex(migrate.MigrationError, "target design not found"):
                migrate.build_plan(root)

    def test_bd_client_command_construction(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            tmpdir = Path(tmp)
            log = tmpdir / "calls.jsonl"
            fake_bd = tmpdir / "bd"
            fake_bd.write_text(
                f"""#!{sys.executable}
import json
import os
import sys
from pathlib import Path

args = sys.argv[1:]
stdin = ""
if "--stdin" in args or ("--body-file" in args and "-" in args):
    stdin = sys.stdin.read()
with Path(os.environ["BD_CALL_LOG"]).open("a", encoding="utf-8") as handle:
    handle.write(json.dumps({{"args": args, "stdin": stdin}}) + "\\n")
if args[:1] == ["create"]:
    print(json.dumps({{"id": "sdlc-created"}}))
elif args[:1] == ["list"]:
    print("[]")
elif args[:1] == ["context"]:
    print(json.dumps({{"backend": "http"}}))
elif args[:1] == ["where"]:
    print("prefix: sdlc")
elif args[:2] == ["dep", "list"]:
    print(json.dumps([{{"issue_id": "sdlc-a", "depends_on_id": "sdlc-b", "type": "parent-child"}}]))
elif args[:1] == ["comments"]:
    print(json.dumps([{{"text": "Existing comment"}}]))
else:
    print("ok")
""",
                encoding="utf-8",
            )
            fake_bd.chmod(0o755)
            os.environ["BD_CALL_LOG"] = str(log)
            try:
                client = migrate.BdClient(str(fake_bd))
                self.assertEqual(client.list_all(), [])
                self.assertEqual(client.context()["backend"], "http")
                client.config_set("types.custom", "design,claim,idea")
                self.assertIn("prefix: sdlc", client.where())
                spec = migrate.BeadSpec(
                    key="design:alpha",
                    bead_type="design",
                    title="Alpha design",
                    description="Line one\nLine two",
                    status="closed",
                    close_reason="done",
                    labels=("repo:homelab-nix", "source:ai-sdlc-state"),
                    metadata={"legacy_id": "design:alpha", "legacy_slug": "alpha"},
                )
                self.assertEqual(client.create(spec), "sdlc-created")
                client.dep_add("sdlc-a", "sdlc-b", "parent-child")
                self.assertEqual(
                    client.dep_edges(["sdlc-a", "sdlc-b"]),
                    {("sdlc-a", "sdlc-b", "parent-child")},
                )
                self.assertEqual(client.comments("sdlc-a"), ["Existing comment"])
                client.comment("sdlc-a", "Review body")
                client.close("sdlc-a", "done")
            finally:
                os.environ.pop("BD_CALL_LOG", None)

            records = [json.loads(line) for line in log.read_text(encoding="utf-8").splitlines()]
            create = next(record for record in records if record["args"][:1] == ["create"])
            create_args = create["args"]
            self.assertIn("--type", create_args)
            self.assertEqual(create_args[create_args.index("--type") + 1], "design")
            self.assertEqual(create_args[create_args.index("--title") + 1], "Alpha design")
            self.assertEqual(create_args[create_args.index("--status") + 1], "open")
            self.assertEqual(create_args[create_args.index("--body-file") + 1], "-")
            self.assertEqual(create["stdin"], "Line one\nLine two")
            metadata = json.loads(create_args[create_args.index("--metadata") + 1])
            self.assertEqual(metadata["legacy_id"], "design:alpha")
            self.assertEqual(
                create_args[create_args.index("--labels") + 1],
                "repo:homelab-nix,source:ai-sdlc-state",
            )
            dep = next(record for record in records if record["args"][:2] == ["dep", "add"])
            self.assertEqual(
                dep["args"],
                ["dep", "add", "sdlc-a", "sdlc-b", "--type", "parent-child"],
            )
            dep_list = next(record for record in records if record["args"][:2] == ["dep", "list"])
            self.assertEqual(dep_list["args"], ["dep", "list", "sdlc-a", "sdlc-b", "--json"])
            comments_query = next(record for record in records if record["args"][:1] == ["comments"])
            self.assertEqual(comments_query["args"], ["comments", "sdlc-a", "--json"])
            comment = next(record for record in records if record["args"][:1] == ["comment"])
            self.assertEqual(comment["args"], ["comment", "sdlc-a", "--stdin"])
            self.assertEqual(comment["stdin"], "Review body")
            close = next(record for record in records if record["args"][:1] == ["close"])
            self.assertEqual(
                close["args"], ["close", "sdlc-a", "--reason", "done", "--force"]
            )

            # Empty descriptions pass the explicit allow flag.
            log.write_text("", encoding="utf-8")
            os.environ["BD_CALL_LOG"] = str(log)
            try:
                client = migrate.BdClient(str(fake_bd))
                empty = migrate.BeadSpec(
                    key="idea:empty",
                    bead_type="idea",
                    title="Empty",
                    description="",
                    status="open",
                    close_reason=None,
                    labels=("source:ai-sdlc-state",),
                    metadata={"legacy_id": "idea:empty"},
                )
                client.create(empty)
            finally:
                os.environ.pop("BD_CALL_LOG", None)
            create = json.loads(log.read_text(encoding="utf-8").splitlines()[0])
            self.assertIn("--allow-empty-description", create["args"])


if __name__ == "__main__":
    unittest.main()
