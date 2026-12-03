"""Shared settings and helpers: the addresses of WordPress and Authentik, the readiness
waits, the installation of WordPress, the administrator's view of the users and the
login form of Authentik."""
import os
import re
import time

import pytest
import requests

WORDPRESS_URL = os.environ.get("WORDPRESS_URL", "http://wordpress-nginx:8080")
AUTHENTIK_URL = os.environ.get("AUTHENTIK_URL", "http://authentik:9000")
DISCOVERY_URL = AUTHENTIK_URL + "/application/o/wordpress/.well-known/openid-configuration"
E2E_USER = os.environ.get("E2E_USER", "e2e-user")
E2E_USER_PASSWORD = os.environ.get("E2E_USER_PASSWORD", "")
WRONG_CLIENT_SECRET = os.environ.get("E2E_WRONG_CLIENT_SECRET", "")
CLIENT_SECRET = os.environ.get("E2E_CLIENT_SECRET", "")
FAKE_IDP_URL = os.environ.get("FAKE_IDP_URL", "http://fake-idp:8000")

ADMIN_USER = "e2e-admin"
ADMIN_PASSWORD = "e2e-Admin-Password-4711"
ADMIN_EMAIL = "admin@example.org"
TITLE = "E2E WordPress OpenID Connect"

# no event tells when Authentik has applied its blueprint, and none when a container
# listens: the request is repeated once a second, bounded by the time a loaded machine
# needs for the migrations of the identity database
READY_TIMEOUT = 600


def wait_for(url: str, accepted) -> None:
    deadline = time.time() + READY_TIMEOUT
    last = None
    while time.time() < deadline:
        try:
            response = requests.get(url, timeout=5, allow_redirects=False)
            if accepted(response):
                return
            last = f"status {response.status_code}"
        except requests.RequestException as exc:
            last = exc
        time.sleep(1)
    raise TimeoutError(f"{url} did not answer as expected within {READY_TIMEOUT}s: {last}")


def is_login_page(response) -> bool:
    """The login form, or on a site that is not installed yet the redirect to its installation,
    or with the login type auto the redirect to the authorization endpoint of the identity provider."""
    if response.status_code == 200:
        return 'name="loginform"' in response.text
    location = response.headers.get("Location", "")
    return response.status_code == 302 and ("/wp-admin/install.php" in location or "/application/o/authorize/" in location)


@pytest.fixture(scope="session", autouse=True)
def services_ready():
    wait_for(DISCOVERY_URL, lambda response: response.status_code == 200 and "authorization_endpoint" in response.text)
    wait_for(WORDPRESS_URL + "/wp-login.php", is_login_page)


@pytest.fixture(scope="session")
def installed(services_ready):
    """WordPress installed once through its own installation form; a site that is
    installed already, as in the second phase, stays as it is."""
    front = requests.get(WORDPRESS_URL + "/", timeout=60, allow_redirects=False)
    if front.status_code == 302 and "/wp-admin/install.php" in front.headers.get("Location", ""):
        response = requests.post(WORDPRESS_URL + "/wp-admin/install.php?step=2", data={
            "weblog_title": TITLE,
            "user_name": ADMIN_USER,
            "admin_password": ADMIN_PASSWORD,
            "admin_password2": ADMIN_PASSWORD,
            "admin_email": ADMIN_EMAIL,
            "blog_public": "0",
            "language": "",
            "Submit": "Install WordPress",
        }, timeout=180)
        assert "Success!" in response.text, response.text[:2000]


def fake_idp(**parameters):
    """Steers the fake identity provider (tests/e2e-oidc/fake-idp/server.py) and returns its state."""
    response = requests.get(FAKE_IDP_URL + "/control", params=parameters, timeout=30)
    assert response.status_code == 200, response.text
    return response.json()


@pytest.fixture
def fake_idp_ready(services_ready):
    wait_for(FAKE_IDP_URL + "/control", lambda response: response.status_code == 200)


class Admin:
    """The administrator's view of the users, through the REST API with the login cookie."""

    def __init__(self):
        self.session = requests.Session()
        self.session.get(WORDPRESS_URL + "/wp-login.php", timeout=60)
        self.session.post(WORDPRESS_URL + "/wp-login.php", data={
            "log": ADMIN_USER, "pwd": ADMIN_PASSWORD, "wp-submit": "Log In",
            "redirect_to": WORDPRESS_URL + "/wp-admin/", "testcookie": "1",
        }, timeout=60)
        nonce = self.session.get(WORDPRESS_URL + "/wp-admin/admin-ajax.php?action=rest-nonce", timeout=60).text
        assert re.fullmatch(r"[0-9a-f]+", nonce), nonce
        self.headers = {"X-WP-Nonce": nonce}

    def users(self):
        response = self.session.get(WORDPRESS_URL + "/index.php?rest_route=/wp/v2/users&context=edit&per_page=100",
                                    headers=self.headers, timeout=60)
        assert response.status_code == 200, response.text[:500]
        return response.json()

    def user(self, username):
        found = [user for user in self.users() if user["username"] == username]
        return found[0] if found else None

    def text(self, path):
        response = self.session.get(WORDPRESS_URL + path, timeout=60)
        assert response.status_code == 200, (path, response.status_code)
        return response.text

    def create(self, username, email):
        response = self.session.post(WORDPRESS_URL + "/index.php?rest_route=/wp/v2/users", headers=self.headers, timeout=60,
                                     json={"username": username, "email": email, "password": "e2e-Existing-Password-4712",
                                           "roles": ["subscriber"]})
        assert response.status_code == 201, response.text[:500]
        return response.json()["id"]

    def delete(self, user_id, reassign):
        response = self.session.delete(
            f"{WORDPRESS_URL}/index.php?rest_route=/wp/v2/users/{user_id}&force=true&reassign={reassign}",
            headers=self.headers, timeout=60)
        assert response.status_code == 200, response.text[:500]


@pytest.fixture
def admin(installed):
    return Admin()


def is_wordpress(url):
    return url.startswith(WORDPRESS_URL + "/") and "admin-ajax.php" not in url


def authentik_login(page, username, password):
    """The two steps of the default authentication flow of Authentik: identification, then
    password. The password stage replaces the identification form, so the password is
    entered only once `ak-stage-password` shows its field."""
    uid = page.locator('input[name="uidField"]')
    uid.fill(username)
    uid.press("Enter")
    secret = page.locator("ak-stage-password").locator('input[type="password"]')
    secret.wait_for(state="visible")
    secret.fill(password)
    secret.press("Enter")


def openid_login(page, username=E2E_USER, password=E2E_USER_PASSWORD):
    """The click on the button of the WordPress login page, the login at Authentik, and
    the return to WordPress."""
    page.goto(WORDPRESS_URL + "/wp-login.php")
    page.get_by_role("link", name="Login with OpenID Connect").click()
    authentik_login(page, username, password)
    page.wait_for_url(is_wordpress)


def logged_in_to_wordpress(context):
    return any(cookie["name"].startswith("wordpress_logged_in_") for cookie in context.cookies())
