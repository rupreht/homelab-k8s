#!/usr/bin/env python3
"""
decide.py — CLI wrapper for RouterAI decisions models (GPT-6 Luna Decisions et al).

A decisions model does not generate text. It reads a `state` (text, JSON, or
images) and answers named questions with calibrated probabilities. That is
useful for gating and triage: "is this deployment healthy?", "which on-call
team?", "how severe is this?" — one cheap call, a number you can branch on.

This is NOT a chat model and cannot back a Pi skill: it has no tool support and
returns no text.

Model IDs that work with this endpoint share the `->decisions` modality in
https://routerai.ru/api/v1/models. Access is per-account: a model can be listed
in the catalogue and still return 503 "does not exist or you do not have access".
Use `--list` to see which ones you can actually call.

Usage
-----
  # shell-friendly one-liners (flags, no JSON needed)
  ./decide.py noul  "Is the deployment healthy?" \
      --true "all replicas ready, low error rate" \
      --false "unready replicas or crash loops" \
      --state "3/3 replicas ready, 0 restarts, error rate 0.01%"

  ./decide.py choice "Which team should handle this?" \
      --choose billing="invoices, refunds" \
      --choose technical="API errors, availability" \
      --choose other="anything else" \
      --state-file incident.txt

  ./decide.py score "How severe is the impact?" \
      --levels "no impact" "degraded" "full outage" \
      --state-file incident.json

  # full JSON in, JSON out — for scripting
  ./decide.py raw --input request.json

  # what can this account actually call?
  ./decide.py --list

Exit codes
----------
  0  answer produced
  2  model answered `refusal` (not enough state to decide) — retry with more context
  3  usage / config error (bad flags)
  4  API error returned by the router

`refusal` is a real answer type, not a failure: the model declines when `state`
is too thin to support a calibrated probability. Add facts and ask again.
"""

from __future__ import annotations

import argparse
import json
import os
import sys
import urllib.error
import urllib.request
from typing import Any

API_BASE = os.environ.get("ROUTERAI_BASE_URL", "https://routerai.ru/api/v1")
DEFAULT_MODEL = os.environ.get("DECISIONS_MODEL", "openai/gpt-6-luna-decisions")
API_KEY_ENV = "ROUTERAI_API_KEY"

EXIT_OK = 0
EXIT_REFUSAL = 2
EXIT_USAGE = 3
EXIT_API = 4

EXAMPLES = """examples:
  decide.py noul "Is the deployment healthy?" \\
      --true "all replicas ready, low error rate" \\
      --false "unready replicas or crash loops" \\
      --state "3/3 replicas ready, 0 restarts, error rate 0.01%"

  decide.py choice "Which team should handle this?" \\
      --choose billing="invoices, refunds" \\
      --choose technical="API errors, availability" \\
      --choose other="anything else" \\
      --state-file incident.txt

  decide.py score "How severe is the impact?" \\
      --levels "no impact" "degraded" "full outage" \\
      --state-file incident.json

  decide.py raw --input request.json    # full JSON in, JSON out
  decide.py --list                      # decisions models in the catalogue

exit codes: 0 answered, 2 refusal (add more state), 3 usage, 4 API error
"""


def die(msg: str, code: int = EXIT_USAGE) -> "NoReturn":  # noqa: F821
    print(f"decide.py: {msg}", file=sys.stderr)
    raise SystemExit(code)


def _usage_error(message: str) -> "NoReturn":  # noqa: F821
    """argparse's bad-flags path, mapped to EXIT_USAGE instead of argparse's 2.

    Exit 2 is reserved for a model refusal here, so a script branching on the
    code must not confuse "I typed the flags wrong" with "the model declined".
    """
    print(f"decide.py: {message}", file=sys.stderr)
    raise SystemExit(EXIT_USAGE)


def api_key() -> str:
    key = os.environ.get(API_KEY_ENV, "").strip()
    if not key:
        die(f"{API_KEY_ENV} is not set", EXIT_USAGE)
    return key


def request(method: str, path: str, body: dict[str, Any] | None = None) -> Any:
    url = f"{API_BASE.rstrip('/')}{path}"
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(
        url,
        data=data,
        method=method,
        headers={
            "Authorization": f"Bearer {api_key()}",
            "Content-Type": "application/json",
            "Accept": "application/json",
        },
    )
    try:
        with urllib.request.urlopen(req, timeout=120) as resp:
            return json.load(resp)
    except urllib.error.HTTPError as e:
        raw = e.read().decode("utf-8", "replace")
        try:
            payload = json.loads(raw)
            err = payload.get("error", payload)
            msg = err.get("message") if isinstance(err, dict) else str(err)
            meta = err.get("metadata") if isinstance(err, dict) else None
        except json.JSONDecodeError:
            msg, meta = raw[:400], None
        if e.code == 503:
            die(
                f"model not accessible ({e.code}): {msg}\n"
                f"  The catalogue lists models you may not be entitled to. "
                f"Try --list to see what your key can call.",
                EXIT_API,
            )
        die(f"API error {e.code}: {msg}" + (f" ({meta})" if meta else ""), EXIT_API)
    except urllib.error.URLError as e:
        die(f"network error: {e.reason}", EXIT_API)
    except TimeoutError:
        die("request timed out", EXIT_API)


def load_state(args: argparse.Namespace) -> Any:
    """Resolve `state` from --state / --state-file / stdin."""
    if args.state_file:
        try:
            with open(args.state_file, encoding="utf-8") as f:
                raw = f.read()
        except OSError as e:
            die(f"cannot read --state-file: {e}", EXIT_USAGE)
    elif args.state is not None:
        raw = args.state
    elif not sys.stdin.isatty():
        raw = sys.stdin.read()
    else:
        die("no state given: use --state, --state-file, or pipe to stdin", EXIT_USAGE)

    raw = raw.strip()
    if not raw:
        die("state is empty", EXIT_USAGE)

    # A JSON file is passed through as structured state; anything else is text.
    if args.state_file and raw[:1] in "[{":
        try:
            return json.loads(raw)
        except json.JSONDecodeError:
            return raw
    return raw


def build_question(args: argparse.Namespace) -> dict[str, Any]:
    """Turn subcommand flags into one question definition per the OpenAPI schema.

    Schema (https://routerai.ru/api/openapi.json):
      noul   -> {type, instructions, criteria:{true,false}}
      choice -> {type, instructions, criteria:{<name>: <description>}}
      score  -> {type, instructions, criteria:[<level>, ...]}
    All three require `instructions` and `criteria`; omitting either is a 400.
    """
    if args.kind == "noul":
        if not args.true or not args.false:
            die("noul needs --true and --false criteria", EXIT_USAGE)
        return {
            "type": "noul",
            "instructions": args.question,
            "criteria": {"true": args.true, "false": args.false},
        }

    if args.kind == "choice":
        pairs = args.choose or []
        if len(pairs) < 2:
            die("choice needs at least two --choose name=description", EXIT_USAGE)
        criteria: dict[str, str] = {}
        for item in pairs:
            if "=" not in item:
                die(f"--choose expects name=description, got {item!r}", EXIT_USAGE)
            name, _, desc = item.partition("=")
            name, desc = name.strip(), desc.strip()
            if not name or not desc:
                die(f"--choose needs both name and description: {item!r}", EXIT_USAGE)
            criteria[name] = desc
        if len(criteria) < 2:
            die("choice needs at least two distinct names", EXIT_USAGE)
        return {"type": "choice", "instructions": args.question, "criteria": criteria}

    if args.kind == "score":
        levels = args.levels or []
        if len(levels) < 1:
            die("score needs --levels (one or more, ascending)", EXIT_USAGE)
        return {"type": "score", "instructions": args.question, "criteria": levels}

    die(f"unknown question kind: {args.kind}", EXIT_USAGE)


def cmd_ask(args: argparse.Namespace) -> int:
    question = build_question(args)
    body = {
        "model": args.model,
        "state": load_state(args),
        "questions": {args.key: question},
    }
    result = request("POST", "/decisions", body)
    return emit(result, args)


def cmd_raw(args: argparse.Namespace) -> int:
    if args.input:
        try:
            with open(args.input, encoding="utf-8") as f:
                body = json.load(f)
        except OSError as e:
            die(f"cannot read --input: {e}", EXIT_USAGE)
        except json.JSONDecodeError as e:
            die(f"--input is not valid JSON: {e}", EXIT_USAGE)
    elif not sys.stdin.isatty():
        try:
            body = json.load(sys.stdin)
        except json.JSONDecodeError as e:
            die(f"stdin is not valid JSON: {e}", EXIT_USAGE)
    else:
        die("raw needs --input <file> or JSON on stdin", EXIT_USAGE)

    if "model" not in body:
        body["model"] = args.model
    result = request("POST", "/decisions", body)
    return emit(result, args)


def cmd_list(args: argparse.Namespace) -> int:
    payload = request("GET", "/models")
    models = payload.get("data", payload if isinstance(payload, list) else [])
    rows = []
    for m in models:
        modality = (m.get("architecture") or {}).get("modality", "")
        if "->decisions" not in modality:
            continue
        rows.append((m.get("id", "?"), modality, m.get("context_length")))
    if not rows:
        print("no decisions-modality models in the catalogue", file=sys.stderr)
        return EXIT_OK
    for mid, modality, ctx in rows:
        print(f"{mid}\t{modality}\tctx={ctx}")
    print(
        f"\n{len(rows)} decisions model(s) listed. Listing is not entitlement: "
        f"an individual model may still return 503.",
        file=sys.stderr,
    )
    return EXIT_OK


def emit(result: dict[str, Any], args: argparse.Namespace) -> int:
    """Print the answers, and set the exit code from any refusal."""
    if args.json:
        print(json.dumps(result, indent=2, ensure_ascii=False))
    else:
        answers = result.get("answers") or {}
        for key, ans in answers.items():
            kind = ans.get("type")
            if kind == "noul":
                print(f"{key}: {ans.get('noul')}")
            elif kind == "choice":
                probs = ans.get("probabilities") or {}
                detail = ", ".join(f"{k}={v}" for k, v in probs.items())
                print(f"{key}: {ans.get('choice')}  (confidence {ans.get('confidence')}; {detail})")
            elif kind == "score":
                legend = ans.get("legend") or {}
                label = legend.get(str(int(ans.get("score") or 0)), "")
                print(
                    f"{key}: {ans.get('score')}"
                    + (f" = {label}" if label else "")
                    + f"  (confidence {ans.get('confidence')})"
                )
            elif kind == "refusal":
                print(f"{key}: REFUSAL — state too thin to decide; add more context")
            else:
                print(f"{key}: {json.dumps(ans, ensure_ascii=False)}")

        usage = result.get("usage") or {}
        if usage.get("total_tokens") is not None:
            print(f"[{usage.get('total_tokens')} tokens, model {result.get('model')}]", file=sys.stderr)

    answers = result.get("answers") or {}
    if any(a.get("type") == "refusal" for a in answers.values()):
        return EXIT_REFUSAL
    return EXIT_OK


def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(
        prog="decide.py",
        description="Call a RouterAI decisions model and branch on the probabilities.",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog=EXAMPLES,
    )
    # argparse exits 2 on bad flags, which collides with our documented
    # "2 = refusal". Remap so the exit code always means the same thing.
    p.error = _usage_error  # type: ignore[method-assign]
    p.add_argument("--model", default=DEFAULT_MODEL, help=f"decisions model id (default: {DEFAULT_MODEL})")
    p.add_argument("--json", action="store_true", help="print the raw JSON response")
    p.add_argument("--list", action="store_true", help="list decisions-modality models and exit")

    sub = p.add_subparsers(dest="cmd", metavar="{noul,choice,score,raw}")

    def common(sp: argparse.ArgumentParser) -> None:
        # Subparsers carry their own error() — remap it too, else a typo in
        # `decide.py noul ...` still exits 2 and looks like a refusal.
        sp.error = _usage_error  # type: ignore[method-assign]
        # Also accept --json AFTER the subcommand. SUPPRESS keeps the global
        # flag's value when the subcommand form is not used.
        sp.add_argument("--json", action="store_true", default=argparse.SUPPRESS,
                        help="print the raw JSON response")
        sp.add_argument("--state", help="inline state text")
        sp.add_argument("--state-file", help="file with state (JSON file is passed as structured state)")

    noul = sub.add_parser("noul", help="yes/no probability question")
    common(noul)
    noul.add_argument("question", help="the question, as instructions")
    noul.add_argument("--true", required=True, help="what counts as YES")
    noul.add_argument("--false", required=True, help="what counts as NO")
    noul.add_argument("--key", default="answer", help="answer name (default: answer)")

    choice = sub.add_parser("choice", help="pick one option")
    common(choice)
    choice.add_argument("question")
    choice.add_argument("--choose", action="append", metavar="NAME=DESC", help="repeatable option")
    choice.add_argument("--key", default="answer")

    score = sub.add_parser("score", help="rate on an ordered scale")
    common(score)
    score.add_argument("question")
    score.add_argument("--levels", nargs="+", metavar="LEVEL", help="scale steps, ascending")
    score.add_argument("--key", default="answer")

    raw = sub.add_parser("raw", help="pass a full request JSON through")
    raw.error = _usage_error  # type: ignore[method-assign]
    raw.add_argument("--json", action="store_true", default=argparse.SUPPRESS,
                     help="print the raw JSON response")
    raw.add_argument("--input", help="request JSON file (else stdin)")

    return p


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)

    if args.list:
        return cmd_list(args)
    if args.cmd is None:
        build_parser().print_help(sys.stderr)
        return EXIT_USAGE

    if args.cmd == "raw":
        return cmd_raw(args)
    # The question kind is the subcommand name; build_question() reads it here.
    args.kind = args.cmd
    return cmd_ask(args)


if __name__ == "__main__":
    raise SystemExit(main())
