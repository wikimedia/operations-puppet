#!/usr/bin/python3
# SPDX-License-Identifier: Apache-2.0
"""
commit-received security hook
~~~~~~~~~~~~~~~~~~~~~~~~~~~~~

Used by the Gerrit `Hooks Plugin`_.

    commit-received is called when a commit is received by Gerrit either by
    direct push or by push for review (to refs/for/branch). It allows a push
    to be rejected before a review is created, or before the branch is
    updated in case of a direct push. It is called once for each commit in
    the push.

    If the hook exits with non-zero return code the push will be rejected.
    Any output from the hook will be returned to the user, regardless of the
    return code.

For anything under the ``mediawiki/`` namespace:

    - Check whether the subject starts with "SECURITY:"
    - Check whether any ``Bug:`` trailer references a private Phabricator task
    - If both are true:
      - If ``Public-Security-Fix: true`` trailer is set: allow
      - Else: reject

The hook fails open: any error or timeout accepts the push.

.. _Hooks Plugin: https://gerrit.googlesource.com/plugins/hooks/
"""

import argparse
import contextlib
import json
import logging
import os
import re
import signal
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from typing import Optional

STARTUP_ERROR = None

try:
    import requests
except ImportError as e:
    requests = None
    STARTUP_ERROR = e

# per docs: When run by Gerrit, GERRIT_SITE is the full path of $site_path.
# GIT_DIR is also set, so plain `git` commands hit the right repository.
SITE = Path(os.environ.get("GERRIT_SITE", "/srv/gerrit/site_path/review_site"))
PHAB_URL = "https://phabricator.wikimedia.org"

TIMEOUT = 5         # 5s for the whole hook
PHAB_TIMEOUT = 2.0  # 2s per Phabricator request

LOG_FILE = SITE / "logs" / "commit-received-hook.log"

CACHE_FILE = SITE / "tmp" / "commit-received-hook-cache.json"
CACHE_PUBLIC_TTL = 3600  # 1h
CACHE_PRIVATE_TTL = 300  # 5m

BUG_TRAILER_RE = re.compile(r"^bug:\s*", re.I)
TASK_RE = re.compile(r"^(?P<task>T[1-9][0-9]*)$")
TITLE_RE = re.compile(r"<title>(?P<title>.*?)</title>", re.S | re.I)

# Private tasks still return 200, but title is the login page :/
PRIVATE_TITLE = "Login"

UA = "gerrit/security-hook-received 0.0.1"
if requests is not None:
    SESSION = requests.Session()
    SESSION.headers.update({"User-Agent": UA})

# The "-" is important to make this look purty
REJECT_MESSAGE = """\
-
*=*=*=*=*=*=*=*=*=*=*=*=*=*=*=*=*=*=*=*=*=*=*=*=*=*=*=*=*=*=
*
* This might be a SECURITY PATCH!  Proceed with CAUTION!
*
* - Private Phabricator task{plural}: {tasks}
* - 'SECURITY:' was in the subject
*
* If your change{plural} {verb} already public add this trailer
* and push again:
*
*     Public-Security-Fix: true
*
* (See T388247 for more details.)
*=*=*=*=*=*=*=*=*=*=*=*=*=*=*=*=*=*=*=*=*=*=*=*=*=*=*=*=*=*=
"""

log = logging.getLogger("security-hook")
log_context = "LOG CONTEXT NOT YET SET"


class Timeout(BaseException):
    """Raised from SIGALRM."""
    pass


def _on_alarm(signum, frame):
    raise Timeout()


def cache_expired(entry, now: float) -> bool:
    try:
        is_private, fetched_at = entry
        ttl = CACHE_PRIVATE_TTL if is_private else CACHE_PUBLIC_TTL
        return now - float(fetched_at) >= ttl
    except (TypeError, ValueError):
        return True  # Malformed entries count as expired


def read_cache() -> dict:
    try:
        with open(CACHE_FILE) as f:
            cache = json.load(f)
    except FileNotFoundError:
        return {}
    except (OSError, ValueError) as e:
        log.warning("Cannot read cache %s: %s", CACHE_FILE, e)
        return {}
    if not isinstance(cache, dict):
        log.warning("Ignoring malformed cache %s", CACHE_FILE)
        return {}
    return cache


def write_cache(cache: dict) -> None:
    tmp_name = None
    try:
        # Do an atomic write of the cache, writing a temporary file
        # and swapping it with the cache in one move.
        #
        # For the python version on gerrit we need delete=False since
        # doing a os.replace within the context manager will raise a
        # FileNotFoundError
        with tempfile.NamedTemporaryFile(
            "w", dir=CACHE_FILE.parent, prefix=CACHE_FILE.name + ".",
            suffix=".tmp", delete=False,
        ) as tmp:
            tmp_name = tmp.name
            json.dump(cache, tmp)
        os.replace(tmp_name, CACHE_FILE)
        tmp_name = None
    except OSError as e:
        log.warning("Cannot write cache %s: %s", CACHE_FILE, e)
    finally:
        # Clean temporary files if the sigalrm timer raises during write
        # or an OSError is thrown mid-write.
        if tmp_name is not None:
            with contextlib.suppress(OSError):
                os.unlink(tmp_name)


def get_page_title(html: str) -> Optional[str]:
    match = TITLE_RE.search(html)
    return match.group("title").strip() if match else None


def get_task_title(task: str) -> Optional[str]:
    """
    Return the page title for a task, or None if the lookup failed.
    """
    try:
        r = SESSION.get(f"{PHAB_URL}/{task}", timeout=PHAB_TIMEOUT)
    except requests.RequestException as e:
        log.error("Phab request for %s failed: %r %s", task, e, log_context)
        return None
    if r.status_code == 404:
        log.error("Phab request for %s returned 404: %s %s",
                  task, get_page_title(r.text), log_context)
        return None
    if r.status_code != 200:
        log.error("Phab request for %s returned %d: %.200r %s",
                  task, r.status_code, r.text, log_context)
        return None
    title = get_page_title(r.text)
    if title is None:
        log.error("Phab page for %s has no <title> %s", task, log_context)
    return title


def is_private_task(task: str) -> Optional[bool]:
    title = get_task_title(task)
    # None == unexpected phab response
    if title is None:
        return None
    return title == PRIVATE_TITLE


def check_private_tasks(tasks: list) -> list:
    if not tasks:
        return []

    now = time.time()
    # Cache format: {"T123": [<is_private:bool>, <fetched_at:epoch>], ...}
    cache = read_cache()
    cache_updated = False
    private_tasks = []
    for task in tasks:
        entry = cache.get(task)
        if entry is not None and not cache_expired(entry, now):
            is_private = bool(entry[0])
        else:
            is_private = is_private_task(task)
            if is_private is None:
                continue
            cache[task] = [is_private, now]
            cache_updated = True

        if is_private:
            private_tasks.append(task)

    if cache_updated:
        write_cache(cache)

    return private_tasks


def get_commit_message(newrev: str) -> str:
    return subprocess.run(
        ["git", "show", "-s", "--format=%B", newrev],
        capture_output=True, check=True, text=True,
    ).stdout


def is_public_security_fix(newrev: str) -> bool:
    """
    Looks for "Public-Security-Fix: true" trailer in a stricter way than
    checking for "Bug" trailers since this is last line of defense.
    """
    out = subprocess.run(
        ["git", "show", "-s",
         "--format=%(trailers:key=Public-Security-Fix,valueonly,unfold)",
         newrev],
        capture_output=True, check=True, text=True,
    ).stdout
    values = [v.strip() for v in out.splitlines() if v.strip()]
    return bool(values) and all(v.lower() == "true" for v in values)


def get_tasks(commit_message: str) -> list:
    """
    Unique task IDs from "Bug:" trailers.

    Has to match a whole mess of badly formatted trailers...
    """
    tasks = set()
    for line in commit_message.splitlines():
        if not BUG_TRAILER_RE.match(line):
            continue
        value = BUG_TRAILER_RE.sub("", line)
        for word in re.split(r"[\s,]+", value):
            if match := TASK_RE.match(word):
                tasks.add(match.group("task"))
    return sorted(tasks)


def check_commit(newrev: str) -> int:
    message = get_commit_message(newrev)
    if not message.startswith("SECURITY:"):
        return 0

    tasks = get_tasks(message)
    private_tasks = check_private_tasks(tasks)

    all_tasks = ", ".join(tasks) or "[no tasks found]"
    if not private_tasks:
        # Maybe useful for debugging
        log.info("ACCEPT (security subject, no private tasks in %s) %s",
                 all_tasks, log_context)
        return 0

    all_private_tasks = ", ".join(private_tasks)
    if is_public_security_fix(newrev):
        log.warning("ACCEPT (public-security-fix, private tasks %s) %s",
                    all_private_tasks, log_context)
        print(f"Note: Public-Security-Fix override used; this commit "
              f"references private task(s) {all_private_tasks}.")
        return 0

    # If it made it here the commit:
    # - Starts with SECURITY:
    # - Refers to private tasks
    # - Does not set Public-Security-Fix: true
    plural = "s" if len(private_tasks) > 1 else ""
    verb = "are" if len(private_tasks) > 1 else "is"
    log.warning("REJECT (private task%s %s) %s", plural, all_private_tasks, log_context)
    print(REJECT_MESSAGE.format(tasks=all_private_tasks,
                                plural=plural,
                                verb=verb))
    return 1


def parse_args(argv=None):
    """
    Gerrit passes:

    --project <project name>
    --refname <refname>
    --uploader <uploader>
    --uploader-username <username>
    --oldrev <sha1>
    --newrev <sha1>
    --cmdref <refname>

    See the interface for the hook at:
    https://gerrit.wikimedia.org/r/plugins/hooks/Documentation/hooks.md#commit-received
    """
    parser = argparse.ArgumentParser()
    parser.add_argument("--project")
    parser.add_argument("--refname")
    parser.add_argument("--uploader-username")
    parser.add_argument("--newrev")
    parser.add_argument("--cmdref")
    args, _ = parser.parse_known_args(argv)
    return args


def main(argv=None) -> int:
    global log_context

    args = parse_args(argv)
    if not args.newrev:
        return 0

    project = args.project or ""
    log_context = (f"{project} {args.refname} via {args.cmdref} "
                   f"({args.newrev[:8]}) by {args.uploader_username}")

    # MediaWiki only
    if not project.startswith("mediawiki/"):
        return 0

    if STARTUP_ERROR is not None:
        log.error("ACCEPT (startup error, hook disabled: %r) %s",
                  STARTUP_ERROR, log_context)
        return 0

    old_handler = signal.signal(signal.SIGALRM, _on_alarm)
    # Use SIGALRM as a TIMEOUT timer to fail *open*.
    #
    # Gerrit hook fail *closed* with:
    #
    #  ! [remote rejected] <commit> -> refs/for/master
    #  (commit <commit>: Synchronous hook timed out /hook/commit-received)
    #  error: failed to push some refs
    signal.alarm(TIMEOUT)
    try:
        return check_commit(args.newrev)
    except Timeout:
        log.error("ACCEPT (timeout after %ds) %s", TIMEOUT, log_context)
        return 0
    except Exception as e:  # Fail open
        log.error("ACCEPT (checks failed: %r) %s", e, log_context)
        return 0
    finally:
        signal.alarm(0)
        signal.signal(signal.SIGALRM, old_handler)


def run(argv=None) -> int:
    """Entry point that can never block a push because of a bug in the hook."""
    try:
        return main(argv)
    except BaseException as e:
        log.error("ACCEPT (unhandled %r) %s", e, log_context)
        return 0


def setup_logging() -> None:
    fmt = "%(asctime)s %(levelname)s %(message)s"
    try:
        logging.basicConfig(filename=LOG_FILE, level=logging.INFO, format=fmt)
    except OSError:
        logging.basicConfig(level=logging.INFO, format=fmt)


if __name__ == "__main__":
    setup_logging()
    sys.exit(run())
