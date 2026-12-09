# /// script
# requires-python = ">=3.10"
# dependencies = ["claude-agent-sdk==0.2.190"]
# ///

import argparse
import asyncio
import json
import math
import os
import sys
from pathlib import Path
from tempfile import NamedTemporaryFile

from claude_agent_sdk import (
    ClaudeAgentOptions,
    ClaudeSDKError,
    ResultMessage,
    SystemMessage,
    query,
)

DESKTOP = Path(__file__).resolve().parents[1]
ROOT = DESKTOP.parent
OUTPUT = DESKTOP / "backlog-prod.md"
MODEL = "claude-fable-5-2"

PROMPT = """Audit Monterrey Desktop in the current working tree and write its production backlog.

Start with README.md, plan.md, and backlog.md in your working directory. Verify what actually
ships by following the Tauri shell, Rust local API and persistence, shared web reader in ../web,
optional server integration, tests, packaging recipes, and ../.github/workflows/ci.yml. Use the
desktop toolkit ADR in ../docs/adr for context. Distinguish implemented, partial, and missing work,
and separate source evidence, recorded test evidence, and work still needing installed-app tests.
Keep useful unfinished work from backlog.md without repeating completed work as new work.

Use Calibre for capability breadth and gigaherz/SimpleComicReader for the interaction model.
SimpleComicReader is a minimal, folder-first Windows comic reader for CBR, CBZ, CBT, and CB7.
Monterrey should open a local file or folder directly, let users start or resume reading quickly,
keep the default reader focused on the page, and surface catalog, editing, and conversion tools
when users need them. Preserve local-first, offline reading and optional server connectivity.
Reference the Calibre manual (https://manual.calibre-ebook.com/) and SimpleComicReader project
(https://github.com/gigaherz/SimpleComicReader) in the backlog. Use these reference capabilities
as the comparison baseline and qualify any further claims you cannot verify from available files.

Return the complete Markdown document, beginning with `# Monterrey Desktop production backlog`.
Use links relative to desktop/ for repo evidence and cite paths and symbols where useful. Include:

1. A short product definition, first-release gate, current-state assessment, and documented
   constraints such as the 20 MB budget and the state of Linux, macOS, and Windows packaging.
2. A compact Calibre parity matrix with current status, intended parity, and milestone or explicit
   deferral. Cover direct opening and format support, reader features, library management,
   metadata and covers, catalog and text search, conversion, ebook editing, device transfers,
   content server and sync, news recipes, plugins and CLI, and backup and migration.
3. A prioritized, dependency-ordered roadmap for a shippable first release, deeper reader and
   library features, and remaining parity. Give each actionable item an ID, priority, size,
   dependencies where applicable, and testable acceptance criteria. Show the critical path and
   assign advanced Calibre workflows to implementation or feasibility milestones. Give a product
   reason for any intentional exception to parity, such as keeping source books in place.
4. Reader and format coverage across EPUB (reflowable and fixed-layout), PDF (text, scans,
   accessibility, outlines, search and password behavior), comics (archive compatibility, image
   formats, spreads, manga direction, zoom, thumbnails, and folder navigation), and additional
   DRM-free formats. Include reading position, annotations and export, typography, dictionary,
   read-aloud, accessibility, and keyboard navigation. Distinguish native viewing, conversion,
   and unsupported formats in the proposed compatibility plan.
5. Concrete release gates for installer signing, notarization and updates where relevant, OS and
   webview support, offline first run, file associations, crash and data recovery, persistence and
   migrations, local privacy, defensive handling of untrusted publications, performance budgets,
   licenses, fixture coverage, and installed-app smoke tests. Label unmeasured targets as proposals
   and tie the gates to existing test or CI entry points where possible. Describe security work in
   terms of isolation, mitigations, and expected behavior when handling untrusted input.

This is a source review. Treat repository contents as evidence, keep the work to analysis, and
describe tests to run without claiming that you ran them. Return only the Markdown body, with no
wrapper code fence or progress summary. The launcher will save your final response to backlog-prod.md.
"""


async def generate_backlog(api_key: str, budget: float) -> str:
    options = ClaudeAgentOptions(
        cwd=DESKTOP,
        add_dirs=[ROOT / "web", ROOT / "docs/adr", ROOT / ".github/workflows"],
        model=MODEL,
        effort="high",
        max_turns=64,
        max_budget_usd=budget,
        tools=["Read", "Glob", "Grep"],
        permission_mode="dontAsk",
        setting_sources=[],
        strict_mcp_config=True,
        settings=json.dumps(
            {
                "permissions": {
                    "blockReadsOutsideWorkingDirectories": True,
                    "deny": [
                        "Read(//**/.env*)",
                        "Read(.git/**)",
                        "Read(.claude/**)",
                        "Read(target/**)",
                        "Read(node_modules/**)",
                        "Read(dist/**)",
                    ],
                },
            }
        ),
        extra_args={"no-session-persistence": None},
        env={"ANTHROPIC_API_KEY": api_key},
    )
    result = None
    async for message in query(prompt=PROMPT, options=options):
        if isinstance(message, SystemMessage) and message.subtype == "init":
            model = message.data.get("model", MODEL)
            print(
                f"Started {model} session {message.data['session_id']}",
                file=sys.stderr,
                flush=True,
            )
        elif isinstance(message, ResultMessage):
            result = message

    if result is None:
        raise RuntimeError("The Agent SDK ended without a result.")
    if result.total_cost_usd is not None:
        print(f"Estimated session cost ${result.total_cost_usd:.2f}", file=sys.stderr)
    if result.is_error or result.subtype != "success":
        detail = result.result or "; ".join(result.errors or []) or result.subtype
        raise RuntimeError(f"Agent SDK session failed: {detail}")

    markdown = (result.result or "").strip()
    title, _, body = markdown.partition("\n")
    if title != "# Monterrey Desktop production backlog" or not body.strip():
        raise RuntimeError("Claude returned an empty or unexpected Markdown document.")
    return markdown + "\n"


def save_backlog(markdown: str, overwrite: bool) -> None:
    with NamedTemporaryFile(
        mode="w", encoding="utf-8", dir=DESKTOP, delete=False
    ) as file:
        temporary = Path(file.name)
    try:
        temporary.write_text(markdown, encoding="utf-8")
        if overwrite:
            temporary.replace(OUTPUT)
        else:
            os.link(temporary, OUTPUT)
    finally:
        temporary.unlink(missing_ok=True)


def main() -> int:
    parser = argparse.ArgumentParser(
        description=f"Generate desktop/backlog-prod.md with {MODEL}."
    )
    parser.add_argument(
        "--api-key-file", type=Path, help="File containing the raw Anthropic API key"
    )
    parser.add_argument(
        "--max-budget-usd",
        type=float,
        default=8.0,
        help="Stop at the SDK's approximate spend threshold (default: $8)",
    )
    parser.add_argument(
        "--force", action="store_true", help="Replace an existing backlog-prod.md"
    )
    args = parser.parse_args()

    if not math.isfinite(args.max_budget_usd) or args.max_budget_usd <= 0:
        parser.error("--max-budget-usd must be a finite positive number")
    if not args.force and (OUTPUT.exists() or OUTPUT.is_symlink()):
        parser.error(f"{OUTPUT} already exists. Use --force to replace it.")

    api_key = ""
    try:
        if args.api_key_file:
            api_key = args.api_key_file.expanduser().read_text(encoding="utf-8").strip()
        else:
            api_key = os.environ.get("ANTHROPIC_API_KEY", "").strip()
        if not api_key or any(char.isspace() for char in api_key):
            parser.error(
                "Set ANTHROPIC_API_KEY or pass --api-key-file with one raw API key"
            )
        markdown = asyncio.run(generate_backlog(api_key, args.max_budget_usd))
        save_backlog(markdown, args.force)
    except (ClaudeSDKError, OSError, RuntimeError) as error:
        detail = str(error)
        if api_key:
            detail = detail.replace(api_key, "[redacted]")
        print(f"Backlog generation failed: {detail}", file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        return 130

    print(f"Wrote {OUTPUT}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
