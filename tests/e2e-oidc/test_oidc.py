"""WordPress with OpenID Connect against a real Authentik, in Chromium: the login through
Authentik, the user created with the default role, the second login of the same user, the
normal login beside the button, a client secret Authentik refuses, and the logout."""
import html
import re
import time

import pytest
import requests
from playwright.sync_api import expect

from conftest import (ADMIN_PASSWORD, ADMIN_USER, AUTHENTIK_URL, CLIENT_SECRET, DISCOVERY_URL, E2E_USER,
                      E2E_USER_PASSWORD, WORDPRESS_URL, WRONG_CLIENT_SECRET, authentik_login, fake_idp, is_wordpress,
                      logged_in_to_wordpress, openid_login)

E2E_EMAIL = "e2e-user@example.org"


VERIFIED_USER = "e2e-verified"
VERIFIED_EMAIL = "e2e-verified@example.org"
# the error page of the plugin: «ERROR (code): message» in #login_error, see the source references in
# test_wrong_client_secret_gives_a_clear_error
LINK_REFUSED = "Your login could not be linked to an existing account. Contact the site administrator."


def wordpress_logout(page):
    """Follows the logout link of the admin bar, which carries the nonce of the session, to
    the end of the invalidation flow at Authentik, whose page runs it with a request of its
    own after it loaded."""
    page.goto(WORDPRESS_URL + "/wp-admin/")
    href = page.locator("#wp-admin-bar-logout a").get_attribute("href")
    with page.expect_response(lambda response: "/api/v3/flows/executor/default-invalidation-flow/" in response.url
                              and response.request.method == "GET"):
        page.goto(href)


def expect_login_error(page, code, message):
    expect(page).to_have_url(re.compile(r"/wp-login\.php\?login-error=" + re.escape(code) + "&"))
    expect(page.locator("#login_error")).to_have_text(f"ERROR ({code}): {message}")


@pytest.fixture
def without_user(admin):
    """The test user of Authentik is not yet a WordPress user."""
    existing = admin.user(E2E_USER)
    if existing:
        admin.delete(existing["id"], reassign=1)
    assert admin.user(E2E_USER) is None


def test_login_page_offers_button_and_normal_login(installed, page):
    page.goto(WORDPRESS_URL + "/wp-login.php")
    expect(page.locator("#loginform #user_login")).to_be_visible()
    expect(page.locator("#loginform #user_pass")).to_be_visible()
    expect(page.get_by_role("link", name="Login with OpenID Connect")).to_be_visible()


def test_normal_login_works_in_button_mode(installed, page):
    page.goto(WORDPRESS_URL + "/wp-login.php")
    page.locator("#user_login").fill(ADMIN_USER)
    page.locator("#user_pass").fill(ADMIN_PASSWORD)
    page.locator("#wp-submit").click()
    expect(page).to_have_url(re.compile(r"/wp-admin/"))
    expect(page.locator("#wpadminbar")).to_be_visible()


def test_login_through_authentik_creates_user_with_default_role(without_user, admin, page, context):
    openid_login(page)
    assert logged_in_to_wordpress(context)
    user = admin.user(E2E_USER)
    assert user is not None, [u["username"] for u in admin.users()]
    assert user["email"] == E2E_EMAIL
    assert user["roles"] == ["subscriber"]
    page.goto(WORDPRESS_URL + "/wp-admin/profile.php")
    expect(page.locator("#user_login")).to_have_value(E2E_USER)


def test_second_login_reuses_the_user(without_user, admin, page, context):
    openid_login(page)
    first = admin.user(E2E_USER)
    count = len(admin.users())
    wordpress_logout(page)
    assert not logged_in_to_wordpress(context)
    openid_login(page)
    assert logged_in_to_wordpress(context)
    second = admin.user(E2E_USER)
    assert second["id"] == first["id"]
    assert len(admin.users()) == count


def test_logout_ends_the_session_at_authentik(without_user, page):
    openid_login(page)
    # the same browser holds the session of Authentik: its user interface opens without a login
    page.goto(AUTHENTIK_URL + "/if/user/")
    expect(page).to_have_url(re.compile(r"/if/user/"))
    expect(page.locator("ak-interface-user")).to_be_attached()
    wordpress_logout(page)
    page.goto(AUTHENTIK_URL + "/if/user/")
    expect(page).to_have_url(re.compile(r"/flows/|/if/flow/"))
    expect(page.locator('input[name="uidField"]')).to_be_visible()


@pytest.mark.wrong_secret
def test_wrong_client_secret_gives_a_clear_error(installed, page, context):
    # what Authentik answers the token request with the wrong client secret
    token_endpoint = requests.get(DISCOVERY_URL, timeout=60).json()["token_endpoint"]
    refused = requests.post(token_endpoint, data={
        "grant_type": "authorization_code", "code": "not-a-code", "client_id": "wordpress",
        "client_secret": WRONG_CLIENT_SECRET, "redirect_uri": WORDPRESS_URL + "/wp-admin/admin-ajax.php?action=openid-connect-authorize",
    }, timeout=60)
    assert 400 <= refused.status_code < 500, (refused.status_code, refused.text)
    answer = refused.json()
    assert "error" in answer, answer
    openid_login(page)
    assert not logged_in_to_wordpress(context)
    # openid-connect-generic 3.11.5: get_token_response() of includes/openid-connect-generic-client.php makes
    # the error of the provider the code and its error_description the message of a WP_Error;
    # error_redirect() of includes/openid-connect-generic-client-wrapper.php sends both as login-error and
    # message to wp-login.php, and handle_login_page() and make_error_output() of
    # includes/openid-connect-generic-login-form.php print «ERROR (code): message» in #login_error
    expect_login_error(page, answer["error"], answer.get("error_description", answer["error"]))


@pytest.mark.internal_idp_refused
def test_private_identity_provider_is_refused_without_the_permission(installed, page, context):
    openid_login(page)
    assert not logged_in_to_wordpress(context)
    # includes/openid-connect-generic-client.php http_post() sends the token request with
    # wp_safe_remote_post() unless allow_internal_idp is set, and WordPress refuses a private address
    # with this message
    expect_login_error(page, "http_request_failed", "A valid URL was not provided.")


@pytest.mark.no_create
def test_login_without_user_creation_is_refused(without_user, admin, page, context):
    openid_login(page)
    assert not logged_in_to_wordpress(context)
    # includes/openid-connect-generic-client-wrapper.php, authentication_request_callback(): without
    # linking and without creating, the login ends with this error
    expect_login_error(page, "identity-not-map-existing-user", "User identity is not linked to an existing WordPress user.")
    assert admin.user(E2E_USER) is None


@pytest.fixture
def linkable(without_user, admin):
    """A WordPress user for each email address of Authentik, removed afterwards; the Authentik
    user of the unverified address is no WordPress user, or its identity would match first."""
    names = {"existing-verified": VERIFIED_EMAIL, "existing-unverified": E2E_EMAIL, VERIFIED_USER: None}
    for name in names:
        leftover = admin.user(name)
        if leftover:
            admin.delete(leftover["id"], reassign=1)
    created = []
    try:
        for name, email in names.items():
            if email:
                created.append(admin.create(name, email))
        yield created
    finally:
        for user_id in created:
            admin.delete(user_id, reassign=1)
        other = admin.user(VERIFIED_USER)
        if other:
            admin.delete(other["id"], reassign=1)


@pytest.mark.link_by_email
def test_login_links_a_user_with_the_same_verified_email(linkable, admin, page, context):
    count = len(admin.users())
    openid_login(page, VERIFIED_USER)
    assert logged_in_to_wordpress(context)
    page.goto(WORDPRESS_URL + "/wp-admin/profile.php")
    expect(page.locator("#user_login")).to_have_value("existing-verified")
    assert len(admin.users()) == count
    assert admin.user(VERIFIED_USER) is None


@pytest.mark.link_by_email
def test_login_does_not_link_an_unverified_email(linkable, admin, page, context):
    count = len(admin.users())
    openid_login(page)
    assert not logged_in_to_wordpress(context)
    # validate_existing_user_link() of includes/openid-connect-generic-client-wrapper.php refuses an
    # address that the identity provider reports as not verified
    expect_login_error(page, "link-email-not-verified", LINK_REFUSED)
    assert len(admin.users()) == count


def test_client_secret_is_printed_nowhere(installed, admin, page):
    # the settings page of the plugin prints the value of a field it shows as fixed
    settings = admin.text("/wp-admin/options-general.php?page=openid-connect-generic-settings")
    assert 'id="client_secret"' in settings
    assert re.search(r'id="client_secret"[^>]*\sdisabled[^>]*value="\*{8}"', settings), \
        re.search(r'<input[^>]*id="client_secret"[^>]*>', settings).group(0).replace(CLIENT_SECRET, "<the secret>")
    assert CLIENT_SECRET not in settings
    assert html.escape(CLIENT_SECRET) not in settings
    assert html.escape(CLIENT_SECRET, quote=False) not in settings
    assert CLIENT_SECRET not in requests.get(WORDPRESS_URL + "/wp-login.php", timeout=60).text
    # saving the page stores the fields it does not hold as fixed, and no client secret
    page.goto(WORDPRESS_URL + "/wp-login.php")
    page.locator("#user_login").fill(ADMIN_USER)
    page.locator("#user_pass").fill(ADMIN_PASSWORD)
    page.locator("#wp-submit").click()
    page.goto(WORDPRESS_URL + "/wp-admin/options-general.php?page=openid-connect-generic-settings")
    page.locator("form[action='options.php'] #submit").click()
    expect(page.locator("#setting-error-settings_updated, .updated, .notice-success").first).to_be_visible()


@pytest.mark.login_auto
def test_login_type_auto_sends_the_visitor_to_authentik_without_a_click(installed, page, context):
    page.goto(WORDPRESS_URL + "/wp-login.php")
    # handle_redirect_login_type_auto() of includes/openid-connect-generic-login-form.php redirects
    # wp-login.php to the authorization endpoint: the browser stands at Authentik with no click
    expect(page).to_have_url(re.compile("^" + re.escape(AUTHENTIK_URL) + "/"))
    authentik_login(page, E2E_USER, E2E_USER_PASSWORD)
    page.wait_for_url(is_wordpress)
    assert logged_in_to_wordpress(context)
    page.goto(WORDPRESS_URL + "/wp-admin/profile.php")
    expect(page.locator("#user_login")).to_have_value(E2E_USER)


FAKE_USER = "fake-user"


@pytest.fixture
def fake_user_absent(fake_idp_ready, admin):
    """The user of the fake identity provider is no WordPress user yet."""
    existing = admin.user(FAKE_USER)
    if existing:
        admin.delete(existing["id"], reassign=1)
    assert admin.user(FAKE_USER) is None


def fake_login(page):
    """The click on the button of the WordPress login page; the fake identity provider sends the
    browser back to WordPress at once, so no login form comes in between."""
    page.goto(WORDPRESS_URL + "/wp-login.php")
    page.get_by_role("link", name="Login with OpenID Connect").click()
    # the login page itself matches is_wordpress, so the wait ends at the page after the redirects: the
    # administration, or the login page with the error
    page.wait_for_url(lambda url: is_wordpress(url) and ("/wp-login.php" not in url or "login-error=" in url))


@pytest.mark.fake_idp
def test_id_token_with_a_valid_signature_logs_in(fake_user_absent, admin, page, context):
    # the control of the two refusals below: with the same fake identity provider and a good token, the login works
    fake_idp(mode="valid")
    fake_login(page)
    assert logged_in_to_wordpress(context)
    assert admin.user(FAKE_USER) is not None


@pytest.mark.fake_idp
def test_id_token_with_a_wrong_signature_is_refused(fake_user_absent, admin, page, context):
    fake_idp(mode="wrong-signature")
    fake_login(page)
    assert not logged_in_to_wordpress(context)
    # validate_id_token() of includes/openid-connect-generic-jwt-validator.php wraps the exception
    # of firebase/php-jwt, whose message for a signature of another key is «Signature verification failed»
    expect_login_error(page, "jwt-verification-failed", "JWT verification failed: Signature verification failed")
    assert admin.user(FAKE_USER) is None


@pytest.mark.fake_idp
def test_id_token_of_another_issuer_is_refused(fake_user_absent, admin, page, context):
    fake_idp(mode="wrong-iss")
    fake_login(page)
    assert not logged_in_to_wordpress(context)
    # validate_jwt_claims() of includes/openid-connect-generic-jwt-validator.php: the signature is good, the issuer is not
    expect_login_error(page, "invalid-iss", "Token issuer does not match expected issuer.")
    assert admin.user(FAKE_USER) is None


def login_page():
    return requests.get(WORDPRESS_URL + "/wp-login.php", timeout=60).text


@pytest.mark.discovery_wait
def test_failed_refresh_of_the_discovery_document_is_not_tried_again_for_a_minute(fake_idp_ready, installed):
    # PHP-FPM holds WORDPRESS_OIDC_DISCOVERY_TTL=1: the document it fetched is stale after a second
    fake_idp(mode="valid", discovery="up")
    time.sleep(2)
    fake_idp(discovery="down", reset=1)
    # the login page refreshes the document, fails, and serves the stale copy: the button stays
    assert "Login with OpenID Connect" in login_page()
    assert fake_idp()["discovery_requests"] == 1
    # the identity provider answers again and the document is stale, but the failure is a minute old at most
    time.sleep(2)
    fake_idp(discovery="up")
    assert "Login with OpenID Connect" in login_page()
    assert fake_idp()["discovery_requests"] == 1


@pytest.mark.discovery_hold
def test_wait_after_a_failed_refresh_holds_while_the_failure_is_recent(fake_idp_ready, installed):
    # tests/run-e2e-oidc.sh moved the time of the failed refresh in PHP-FPM 20 seconds into the past; the identity
    # provider answers, the document is stale, and the wait of 60 seconds still holds
    assert fake_idp()["discovery"] == "up"
    assert "Login with OpenID Connect" in login_page()
    assert fake_idp()["discovery_requests"] == 1


@pytest.mark.discovery_after
def test_refresh_of_the_discovery_document_is_tried_again_after_the_wait(fake_idp_ready, installed):
    # tests/run-e2e-oidc.sh moved the time of the failed refresh in PHP-FPM a minute and a second into the past
    # after the previous part, so the wait of 60 seconds is over without anybody waiting for it
    state = fake_idp()
    assert state["discovery"] == "up"
    assert "Login with OpenID Connect" in login_page()
    assert fake_idp()["discovery_requests"] >= 2
