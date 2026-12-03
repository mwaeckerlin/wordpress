# Changelog

- 2026-12-03 **1.0.4**
    - `npm run test:e2e:oidc` also covers the login type `auto`, an ID token with a wrong signature, an ID token of another issuer, and the wait of 60 seconds after a failed refresh of the discovery document; a fake identity provider signs the bad tokens and stops answering the discovery request on demand, and the run moves the time of the failed refresh into the past instead of waiting

- 2026-12-03 **1.0.3**
    - The login page offers «Login with OpenID Connect» beside the normal login when `WORDPRESS_OIDC_CLIENT_ID`, `WORDPRESS_OIDC_CLIENT_SECRET_FILE` and the identity provider (`WORDPRESS_OIDC_ISSUER` or its endpoints) are set; without them the site is unchanged. The README lists the settings and the redirect address to register at the identity provider
    - `npm run test:e2e:oidc` logs in through a real Authentik with Chromium: the user is created with the default role, the second login reuses it, the normal login stays, a refused client secret shows an error, the logout ends the session at Authentik, users are linked by a verified email address, no user is created when that is forbidden, a private identity provider needs the permission, and the client secret appears on no page and in no row of the options table; `npm test` runs it
    - wordpress-php-fpm 1.0.5: the plugin «OpenID Connect Generic Client» and its settings from the environment
    - The end-to-end suites and the image check build and remove the stacks and images of their own checkout only: project, image tags, containers, volumes and networks carry its owner, one command per stack runs under a lock, a stack of another owner or one that cannot be listed stays, a failed removal stops the run before it starts anything, and a failed final removal turns a green run red
    - wordpress-nginx 1.0.3: a response header block of up to 16kB from PHP passes, so the logout redirect to the identity provider no longer ends in a gateway error
    - ARCHITECTURE.md describes how the stack is split into images, wired, run and published, with its diagrams
    - `BIND_ADDRESS` limits the port that the stack and the examples publish to one address of the host, `127.0.0.1` for the local machine alone; without it the port stays on every address, IPv4 and IPv6, as before
    - The web container starts after the PHP-FPM container, so a new `wp-content` volume takes the WordPress files whose PHP files carry their content
    - `npm test` runs an end-to-end suite: it installs WordPress through its installation form, logs in, checks that configuration, secrets and database stay behind nginx, recreates every container and logs in again with the session of before
    - The documentation names the right default of `PHP_FPM_HOST` and the database service `wordpress-db`, and its example declares `depends_on` correctly
    - wordpress-nginx 1.0.3: every PHP file of WordPress is proven empty in the image
    - wordpress-php-fpm 1.0.5: the documentation names the keys and salts and that the database password has no default

- 2026-10-22 **1.0.2**
    - wordpress-php-fpm 1.0.3: session upload progress and fatal error backtraces stay off and locked, as mwaeckerlin/php-fpm sets them against CVE-2026-109618 and CVE-2026-109619, proven in the image itself

- 2026-10-22 **1.0.1**
    - wordpress-php-fpm 1.0.2: `WORDPRESS_DEBUG: all` of the development stack writes the WordPress debug log again instead of switching debugging off; REST URLs carry the external address also with another `NGINX_HOST`; new settings `WORDPRESS_DISALLOW_FILE_MODS` and `WORDPRESS_MEMORY_LIMIT`
    - wordpress-nginx 1.0.2: `PHP_FPM_HOST` defaults to `wordpress-php-fpm`, the php-fpm service of the examples
    - The PHP limits of mwaeckerlin/php-fpm are documented as settings of wordpress-php-fpm
    - `npm test` runs the tests of both images as well, and builds only these two

- 2026-09-26 **1.0.0**
    - wordpress-php-fpm 1.0.1 ships no secret: keys and salts are generated at random on the first start, and the database password has no default; the development stack sets it for its own database
    - Both images are published for amd64 and arm64, built, tested and published on every change and every week
    - The documentation of the environment variables corrects the default PHP-FPM host and describes the generated keys and salts
