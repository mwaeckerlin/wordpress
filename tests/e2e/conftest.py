"""Shared fixtures: base URL of the nginx front end, the stored login, readiness wait."""
import json
import os
import time

import pytest
import requests


# ----------------------------------------------------------------- Config ---

WORDPRESS_URL = os.environ.get("WORDPRESS_URL", "http://wordpress-nginx:8080")
STATE_DIR = os.environ.get("STATE_DIR", "/state")
COOKIES = os.path.join(STATE_DIR, "cookies.json")

ADMIN_USER = "e2e-admin"
ADMIN_PASSWORD = "e2e-Admin-Password-4711"
ADMIN_EMAIL = "admin@example.org"
TITLE = "E2E WordPress Stack"


# ----------------------------------------------------------- Helpers -------

def wait_for_http(url: str, timeout: int = 180) -> None:
    """Wait until nginx answers at all; no event tells when a container listens, so the
    request is repeated once a second, bounded by the time a loaded machine needs to
    start php-fpm after the database became healthy."""
    deadline = time.time() + timeout
    last = None
    while time.time() < deadline:
        try:
            requests.get(url, timeout=5, allow_redirects=False)
            return
        except requests.RequestException as exc:  # connection refused / reset
            last = exc
            time.sleep(1)
    raise TimeoutError(f"{url} did not become ready within {timeout}s: {last}")


def login(session: requests.Session, password: str) -> requests.Response:
    """Log in through the form of wp-login.php, which first sets its test cookie."""
    session.get(WORDPRESS_URL + "/wp-login.php", timeout=60)
    return session.post(WORDPRESS_URL + "/wp-login.php", data={
        "log": ADMIN_USER,
        "pwd": password,
        "wp-submit": "Log In",
        "redirect_to": WORDPRESS_URL + "/wp-admin/",
        "testcookie": "1",
    }, timeout=60)


def save_cookies(session: requests.Session) -> None:
    with open(COOKIES, "w") as out:
        json.dump([{"name": c.name, "value": c.value, "domain": c.domain, "path": c.path}
                   for c in session.cookies], out)


def load_cookies() -> requests.Session:
    session = requests.Session()
    with open(COOKIES) as source:
        for cookie in json.load(source):
            session.cookies.set(cookie["name"], cookie["value"], domain=cookie["domain"], path=cookie["path"])
    return session


# --------------------------------------------------------- Fixtures --------

@pytest.fixture(scope="session", autouse=True)
def wait_for_services():
    wait_for_http(WORDPRESS_URL + "/wp-login.php")
