"""The WordPress stack end to end, on fresh volumes: installation, login, static files,
configuration and secrets behind nginx, the database behind PHP-FPM."""
import socket

import pytest
import requests

from conftest import (ADMIN_EMAIL, ADMIN_PASSWORD, ADMIN_USER, TITLE, WORDPRESS_URL,
                      login, save_cookies)


@pytest.fixture(scope="module")
def installed():
    """WordPress installed once through its own installation form."""
    return requests.post(WORDPRESS_URL + "/wp-admin/install.php?step=2", data={
        "weblog_title": TITLE,
        "user_name": ADMIN_USER,
        "admin_password": ADMIN_PASSWORD,
        "admin_password2": ADMIN_PASSWORD,
        "admin_email": ADMIN_EMAIL,
        "blog_public": "0",
        "language": "",
        "Submit": "Install WordPress",
    }, timeout=180)


def test_new_site_leads_to_installation():
    # nginx forwards to php-fpm, which reaches the empty database
    r = requests.get(WORDPRESS_URL + "/", timeout=60, allow_redirects=False)
    assert r.status_code == 302, r.text[:500]
    assert "/wp-admin/install.php" in r.headers.get("Location", "")


def test_installation_form_installs(installed):
    assert installed.status_code == 200, installed.text[:500]
    assert "Success!" in installed.text, installed.text[:2000]


def test_front_page_shows_site_title(installed):
    # the theme runs from the shared wp-content volume, so its PHP files carry their content
    r = requests.get(WORDPRESS_URL + "/", timeout=60)
    assert r.status_code == 200, r.text[:500]
    assert TITLE in r.text


def test_wrong_password_refused(installed):
    r = login(requests.Session(), "not-the-password")
    assert "wp-login.php" in r.url
    assert 'id="login_error"' in r.text


def test_login_reaches_dashboard(installed):
    session = requests.Session()
    r = login(session, ADMIN_PASSWORD)
    assert r.status_code == 200, r.text[:500]
    assert r.url.rstrip("/").endswith("/wp-admin"), r.url
    assert "Dashboard" in r.text
    save_cookies(session)


def test_static_file_from_nginx(installed):
    r = requests.get(WORDPRESS_URL + "/wp-includes/css/dashicons.min.css", timeout=60)
    assert r.status_code == 200
    assert "text/css" in r.headers.get("Content-Type", "")
    assert "dashicons" in r.text


def test_php_runs_in_php_fpm(installed):
    # nginx holds every PHP file empty; the login form comes from php-fpm
    r = requests.get(WORDPRESS_URL + "/wp-login.php", timeout=60)
    assert r.status_code == 200
    assert 'name="loginform"' in r.text


def test_configuration_never_delivered(installed):
    r = requests.get(WORDPRESS_URL + "/wp-config.php", timeout=60)
    assert "e2e-database-password" not in r.text
    assert "DB_PASSWORD" not in r.text


def test_secrets_not_reachable(installed):
    r = requests.get(WORDPRESS_URL + "/wp-secrets/wp-secrets.php", timeout=60)
    assert r.status_code == 404
    assert "AUTH_KEY" not in r.text


def test_database_not_reachable_from_nginx_network():
    # the test-runner sits on the network of nginx only
    with pytest.raises(OSError):
        socket.create_connection(("wordpress-db", 3306), timeout=5)
