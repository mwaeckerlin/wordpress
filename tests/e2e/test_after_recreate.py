"""The stack after every container was recreated on the same volumes: the site, its
content and the login of before are still there. Runs after test_wordpress.py."""
import requests

from conftest import TITLE, WORDPRESS_URL, load_cookies


def test_site_survives_recreate():
    r = requests.get(WORDPRESS_URL + "/", timeout=60, allow_redirects=False)
    assert r.status_code == 200, r.headers.get("Location", r.text[:500])
    assert TITLE in r.text


def test_login_survives_recreate():
    # the keys that sign the login cookie are kept in wp-secrets; new keys would end the session
    r = load_cookies().get(WORDPRESS_URL + "/wp-admin/", timeout=60)
    assert r.status_code == 200
    assert "wp-login.php" not in r.url, r.url
    assert "Dashboard" in r.text
