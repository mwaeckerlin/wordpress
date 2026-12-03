# Minimalistic Secure WordPress Docker Images

Lean, hardened WordPress stack as a monorepo with two submodules:

- [mwaeckerlin/wordpress-nginx]: NGINX WordPress frontend in only 66MB
- [mwaeckerlin/wordpress-php-fpm]: PHP‑FPM WordPress backend in only 116MB

This splitting is in accordance to Docker philosophy of having only one server process per image and to NGINX which splits PHP processing into a separate service. It therefore also follows strong microservice architecture. 

Both together are the most lean and secure images for Wordpress:
 - extremely small size, minimalistic dependencies
 - no shell, only the server command
 - small attack surface
 - starts as non root user
 - configurations and secrets hidden in the second layer service
 - all PHP files are empty, since they are not needed in NGINX

86MB is mostly the size of the WordPress distribution itself, and stored in both images.

Compared to the official [wordpress], this package has:
 - Less attack surface.
 - Better encapsulation.
 - Running as non priviledged user.
 - Much smaller: ~66MB (nginx) + ~116MB (php-fpm) vs. ~727MBMB for the official fpm based image.
 - Clear segmentation: only NGINX can reach PHP, only PHP can reach the DB; networks are isolated and marked `encrypted` (e.g. when run in Docker Swarm)
 - Headless: no shell, no package manager at runtime.
 - Configurable via environment (NGINX through envwrap templates, WordPress via `wp-config.php`).
 - Configuration `wp-config.php` and secrets `wp-secrets/wp-secrets.php` not available in NGINX frontend.
 - No Wordpress PHP file available in NGINX frontend, all files emptied.


## Volumes / Persistence

All mutable WordPress data lives in `/app/wp-content` and the generated secrets in `/app/wp-secrets`.

To keep plugins/themes/uploads and to let both containers see the same files, mount the named volume `wp-content` into **[mwaeckerlin/wordpress-nginx]** and **[mwaeckerlin/wordpress-php-fpm]** (already defined in the top-level `docker-compose.yml`).

Mount `/app/wp-secrets` to **wordpress-php-fpm** to keep sessions up between process restarts (or when scaling up replicas).

The runtime user of both images comes from the base images and is not root. When the volume is created, the helper service `wp-access-fix` (based on `mwaeckerlin/very-base`) runs `ALLOW_USER` once on `/app/wp-content`; after that you can stop it and the volume keeps its owner.


## Environment Variables

- wordpress-nginx
  - `PHP_FPM_HOST` (default `wordpress-php-fpm`, the service name of the examples): upstream host for FastCGI.
  - `PHP_FPM_PORT` (default `9000`): upstream port.
- wordpress-php-fpm
  - mandatory to change
    - `WORDPRESS_DB_PASSWORD`: DB user password, a strong secret matching your DB. It has no default: without it the database connection fails at once.
  - optional to change
    - `WORDPRESS_DB_USER`: DB user; defaults to `wordpress`, change if you use another user.
    - `WORDPRESS_DB_NAME`: DB name; defaults to `wordpress`, change if your schema differs.
    - `WORDPRESS_DB_HOST`: DB host; defaults to `mysql`, set to your DB host if it is named differently.
    - `WORDPRESS_DB_PORT`: DB port; defaults to `3306`, fits mysql and mariadb, adjust if your DB listens elsewhere.
    - `WORDPRESS_HOME`: Base URL of the wordpress home (optional).
    - `WORDPRESS_SITEURL`: Base URL of the wordpress site (optional).
    - `WORDPRESS_TABLE_PREFIX`: table prefix; default `wp_`, change if you want a custom prefix.
    - `NGINX_HOST`: Internal hostname:port for container-to-container requests (optional, default: `wordpress-nginx:8080`).
    - `WORDPRESS_DB_CHARSET`: default `utf8mb4`, typically keep.
    - `WORDPRESS_DB_COLLATE`: default empty (WordPress picks a sensible collate), typically keep.
    - `WORDPRESS_DEBUG`: Simple debug control (default: `false`).
      - `false`/empty/`0`/`off`/`no`: Debug completely off.
      - `true`/`on`/`yes`/`1`/`display`: Debug on, errors go to the container log (stderr).
      - `log`/`all`: Debug on, writes errors to `wp-content/debug.log` (recommended for analysis).
      - Errors are never shown in the browser, also with `display` and `all`. Any other value leaves debug off and is named in the container log.
    - `WORDPRESS_DEBUG_LOG`: Optional log file path (e.g. `wp-content/logs/debug.log`); setting it switches debug on and writes there.
    - `WORDPRESS_DISALLOW_FILE_MODS`: default `false`, the administrator may install and update plugins, themes and language packs; `true` forbids it, for an installation whose code comes only from the image and the volume.
    - `WORDPRESS_MEMORY_LIMIT`: memory WordPress asks for (`WP_MEMORY_LIMIT`), such as `256M`; default empty, WordPress keeps its own limit. WordPress never lowers the PHP limit `MEMORY_LIMIT` below.
  - PHP limits, inherited from [mwaeckerlin/php-fpm] and documented there:
    - `MEMORY_LIMIT`: `memory_limit`, default `512M`
    - `UPLOAD_MAX_FILESIZE`: `upload_max_filesize`, default `10G`
    - `POST_MAX_SIZE`: `post_max_size`, default `100G`
    - `MAX_FILE_UPLOADS`: `max_file_uploads`, default `1000`
    - `MAX_EXECUTION_TIME`: `max_execution_time` in seconds, default `30`
    - `MAX_INPUT_TIME`: `max_input_time` in seconds, default `60`
    - `MAX_CHILDREN`: `pm.max_children`, the number of PHP processes, default `50`
  - Salt and Session Secrets: persisted at first run (only evaluated at the very first start)
    - `WORDPRESS_AUTH_KEY`, `WORDPRESS_SECURE_AUTH_KEY`, `WORDPRESS_LOGGED_IN_KEY`, `WORDPRESS_NONCE_KEY`, `WORDPRESS_AUTH_SALT`, `WORDPRESS_SECURE_AUTH_SALT`, `WORDPRESS_LOGGED_IN_SALT`, `WORDPRESS_NONCE_SALT`: cryptographic keys and salts that sign the login cookies. Unset, they are generated at random on the first start and kept in `/app/wp-secrets`; set them only to bring your own unique secrets.


## OpenID Connect

The login page offers «Login with OpenID Connect» beside the normal login when `WORDPRESS_OIDC_CLIENT_ID` is set. [mwaeckerlin/wordpress-php-fpm] carries the latest release of the plugin «OpenID Connect Generic Client» from WordPress.org as of its build and loads it only with that variable, so a site without it stays as it is. The plugin needs no activation, and its settings page in the administration shows every value of the table below as fixed, the client secret masked.

Register the client at the identity provider as an OpenID Connect client with the authorization code flow, a client secret and PKCE, with the redirect address `/wp-admin/admin-ajax.php?action=openid-connect-authorize` of the site, for example `https://blog.example.org/wp-admin/admin-ajax.php?action=openid-connect-authorize`. The scopes are `openid`, `email` and `profile`. The provider has to sign the ID token and publish its keys (JWKS). In Authentik the provider needs an invalidation flow that logs the user out, such as `default-invalidation-flow`; with `default-provider-invalidation-flow` the logout of WordPress ends only the session of the application.

| Variable | Default | Meaning |
| --- | --- | --- |
| `WORDPRESS_OIDC_CLIENT_ID` | empty | Client id at the identity provider; setting it switches OpenID Connect on |
| `WORDPRESS_OIDC_CLIENT_SECRET_FILE` | empty | Path of the file with the client secret, such as `/run/secrets/wordpress_oidc_client_secret`; required with the client id |
| `WORDPRESS_OIDC_ISSUER` | empty | Issuer address, such as `https://login.example.org/application/o/wordpress/`; its discovery document `/.well-known/openid-configuration` supplies the five addresses below, and ID tokens must name the issuer of that document (the address as written when there is none) |
| `WORDPRESS_OIDC_LOGIN_URL` | from the discovery document | Authorization endpoint, to which the browser goes; required unless the issuer supplies it |
| `WORDPRESS_OIDC_TOKEN_URL` | from the discovery document | Token endpoint, which the PHP-FPM container calls; required unless the issuer supplies it |
| `WORDPRESS_OIDC_USERINFO_URL` | from the discovery document | Userinfo endpoint, which the PHP-FPM container calls; without it the claims of the ID token serve |
| `WORDPRESS_OIDC_LOGOUT_URL` | from the discovery document | End-session endpoint; WordPress sends the browser there on logout, so the session at the identity provider ends too |
| `WORDPRESS_OIDC_JWKS_URL` | from the discovery document | Address of the keys that sign the ID token; required unless the issuer supplies it |
| `WORDPRESS_OIDC_SCOPE` | `openid email profile` | Scopes, separated by spaces; `openid` is required |
| `WORDPRESS_OIDC_LOGIN_TYPE` | `button` | `button` shows the link beside the normal login; `auto` sends every visitor of the login page straight to the identity provider |
| `WORDPRESS_OIDC_CREATE_USER` | `true` | A first login creates a WordPress user with the default role of the site; `false` lets only existing users in |
| `WORDPRESS_OIDC_LINK_BY_EMAIL` | `false` | `true` lets a person log in as the existing WordPress user with the same email address |
| `WORDPRESS_OIDC_PKCE` | `true` | The authorization request carries a PKCE challenge |
| `WORDPRESS_OIDC_ALLOW_INTERNAL_IDP` | `false` | `true` lets the PHP-FPM container call an identity provider at a private address, such as a container of the same network; without it the plugin refuses such an address and the login page shows «A valid URL was not provided.» |
| `WORDPRESS_OIDC_DISCOVERY_TTL` | `3600` | Seconds a discovery document counts as fresh |
| `WORDPRESS_OIDC_DISCOVERY_TIMEOUT` | `5` | Seconds the PHP-FPM container waits for the discovery document |

An address given in a variable wins over the discovery document, so an installation can send the browser to the public address of the identity provider and let the PHP-FPM container call an internal one. Only the requests that need the addresses fetch the discovery document: the login page, the return of the identity provider and the settings page of the plugin. One of them refreshes a stale document without blocking the others, which use the stale copy; a refresh that fails waits 60 seconds before the next attempt, so an identity provider that does not answer holds up one request in that time. Without a cached copy, the button is absent for those 60 seconds and the normal login stays. The cache lives in `/tmp` of the PHP-FPM container, which has to be writable. A missing or unreadable secret file, a missing login, token or JWKS address, an address that is no http or https address and a scope without `openid` leave OpenID Connect off and stand in the container log with the name of the variable, so the normal login always works. An unknown login type keeps `button`, and a number of seconds that is no positive whole number keeps its default.

```yaml
services:
  wordpress-php-fpm:
    image: mwaeckerlin/wordpress-php-fpm
    environment:
      WORDPRESS_OIDC_CLIENT_ID: wordpress
      WORDPRESS_OIDC_CLIENT_SECRET_FILE: /run/secrets/wordpress_oidc_client_secret
      WORDPRESS_OIDC_ISSUER: https://login.example.org/application/o/wordpress/
    secrets:
      - wordpress_oidc_client_secret

secrets:
  wordpress_oidc_client_secret:
    file: ./wordpress-oidc-client-secret.txt
```

Security trade-offs:

- The plugin verifies the signature and the issuer of the ID token only with a JWKS address, so OpenID Connect stays off without one. Without `WORDPRESS_OIDC_ISSUER` the plugin expects the issuer to be the scheme, host and port of the login address; an identity provider whose issuer carries a path, such as Authentik or a Keycloak realm, needs `WORDPRESS_OIDC_ISSUER` or the discovery document.
- `WORDPRESS_OIDC_CREATE_USER=true` gives every person who may log in at the identity provider for this client a WordPress user with the default role, `subscriber` unless the site changed it. Restrict who may use the client with the policy of the application at the identity provider, or set `false`.
- `WORDPRESS_OIDC_LINK_BY_EMAIL=false` keeps every login on its own user. With `true`, a person whose address matches an existing user logs in as that user, an administrator included. The plugin links only when the identity provider reports the address as verified (`email_verified` true; false and absent are refused, `validate_existing_user_link()` of the plugin). Set `true` only where the identity provider proves the address of every account.
- `WORDPRESS_OIDC_PKCE=false` removes the proof that the code goes to the browser that asked for it; keep `true` unless the identity provider cannot handle PKCE.
- `WORDPRESS_OIDC_ALLOW_INTERNAL_IDP=true` lets WordPress send its server requests (token, userinfo, keys) to private addresses. Set it only when the identity provider is such a host and the configured addresses come from the operator. The request for the discovery document goes to `WORDPRESS_OIDC_ISSUER` whatever this setting says and follows no redirect.
- An issuer with an `http://` address sends the client secret and the tokens unencrypted; the container log names it once per discovery period. Use `https://` outside a closed test network.
- With `WORDPRESS_OIDC_LOGIN_TYPE=auto` nobody reaches the normal login form while the identity provider is down; keep `button` where the administrators must stay able to log in with a password.
- The client secret stays in the secret file. The settings page of the plugin prints it in its field, so the image masks it there, and saving that page stores no secret in the database. An administrator who may install plugins can still read the secret file through code of that plugin, as with the database password.

A site that has the plugin «OpenID Connect Generic Client» active in `wp-content/plugins` keeps its copy: the copy of the image stays unloaded and the container log says so, and the active copy reads the `WORDPRESS_OIDC_*` settings the same way. The plugin of the image lives in `/app`, outside the `wp-content` volume, so the stylesheet of its settings page is not served and the page appears unstyled.

The README of the image, [php-fpm/README.md](php-fpm/README.md#openid-connect), carries the same section.


## Docker Compose Setup

We will have the following network setup:

```mermaid
flowchart LR
    browser["Browser<br/>http://localhost:8123"]
    nginx["wordpress-nginx"]
    php["wordpress-php-fpm"]
    db["wordpress-db"]
    content["wp-content"]
    secrets["wp-secrets"]
    sql["db-data"]

    browser --> nginx
    nginx -->|FastCGI| php
    php -->|SQL| db

    content --- nginx
    content --- php
    secrets --- php
    content ---|update access rights at startup| wp-access-fix
    secrets ---|update access rights at startup| wp-access-fix

    sql --- db

    subgraph php-net ["Encrypted Network<br/>php-network"]
      nginx
      php
    end

    subgraph db-net ["Encrypted Network<br/>db-network"]
      php
      db
    end

    subgraph volumes ["Persistent Storage Volumes"]
      content
      secrets
      sql
    end
```

Complete and secure `docker-compose.yml`:

```yaml
services:
  wordpress-nginx:
    image: mwaeckerlin/wordpress-nginx
    ports:
      - "${BIND_ADDRESS:+${BIND_ADDRESS:-}:}8123:8080"
    volumes:
      - wp-content:/app/wp-content
    networks:
      - php-network
    depends_on:
      - wordpress-php-fpm

  wordpress-php-fpm:
    image: mwaeckerlin/wordpress-php-fpm
    environment:
      WORDPRESS_DB_PASSWORD: ThisIsMandaToryToBeSet
      WORDPRESS_DB_HOST: wordpress-db
    volumes:
      - wp-content:/app/wp-content
      - wp-secrets:/app/wp-secrets
    networks:
      - php-network
      - db-network
    depends_on:
      - wp-access-fix

  wordpress-db:
    image: mariadb
    environment:
      MYSQL_DATABASE: wordpress
      MYSQL_USER: wordpress
      MYSQL_PASSWORD: ThisIsMandaToryToBeSet
      MYSQL_RANDOM_ROOT_PASSWORD: yes
    volumes:
      - db-data:/var/lib/mysql
    networks:
      - db-network

  wp-access-fix:
    image: mwaeckerlin/allow-write-access
    volumes:
      - wp-content:/app/wp-content
      - wp-secrets:/app/wp-secrets

volumes:
  wp-content:
  wp-secrets:
  db-data:

networks:
  php-network:
    driver_opts:
      encrypted: 1
  db-network:
    driver_opts:
      encrypted: 1
```

Service Roles:
- [mwaeckerlin/wordpress-nginx]: HTTP endpoint; forwards PHP to [mwaeckerlin/wordpress-php-fpm] via `PHP_FPM_HOST`/`PHP_FPM_PORT`.
- [mwaeckerlin/wordpress-php-fpm]: runs WordPress/PHP-FPM; reads DB settings from `WORDPRESS_DB_*`; writes to `/app/wp-content`.
- `wordpress-db`: database reachable only from PHP.
- `wp-access-fix`: one-time chown on the shared volume. FYI: `${ALLOW_USER}` is provided by `mwaeckerlin/very-base` and resolves to the proper chown command to give access to the runtime user.


## Network Topology

In the best setup, there are internally two completely separated distinct networks, encrypted and lockt from outside access.

- `php-network`: only [mwaeckerlin/wordpress-nginx] ↔ [mwaeckerlin/wordpress-php-fpm].
- `db-network`: only [mwaeckerlin/wordpress-php-fpm] ↔ `wordpress-db`.
- No direct DB access from NGINX nor from outside; no direct PHP access from outside.


## Build and Development

The images are available directly from Docker Hub, there is no need to build. But if you want to build them:

1. After `git clone`, init and update the submodules: `git submodule update --init --remote --recursive`
2. Build the images: `npm run build`
3. Start the whole setup (foreground): `npm start` or (background): `npm run start:daemon`
4. Stop and tear down all containers: `npm stop`

After `npm start` (or `npm run start:daemon`) you may connect to wordpress at: http://localhost:8123

The stack and the example above publish WordPress on every address of the host, IPv4 and IPv6, as long as `BIND_ADDRESS` is unset or empty. `BIND_ADDRESS` limits it to one address of the host: `127.0.0.1` serves the local machine alone, an IPv6 address stands in brackets, such as `[::1]`. `0.0.0.0` publishes on every IPv4 address and on no IPv6 address. The web container starts after the PHP-FPM container, so a new `wp-content` volume is filled with the WordPress files of the PHP-FPM image, whose PHP files carry their content, and never with the emptied ones of the web image.

`npm test` runs the docs contract (every feature has a test), the compose contract (every published port lies on every address of the host unless `BIND_ADDRESS` names one), the tests of both images, the image contract (both images headless) and the end-to-end suite under `tests/e2e/`: it starts both images with a MariaDB database, installs WordPress through its installation form, logs in to the dashboard, recreates every container on the same volumes and logs in again with the session of before. The suite `tests/e2e-oidc/` (`npm run test:e2e:oidc`) starts a real Authentik and logs in through it with Chromium. All features are listed in [FEATURES.md](FEATURES.md), all tests in [TESTS.md](TESTS.md), the architecture is described in [ARCHITECTURE.md](ARCHITECTURE.md); `npm run build:doc` renders its diagrams with PlantUML.


## Notes on Submodules

- [mwaeckerlin/wordpress-nginx]: serves `/app` via NGINX, uses envwrap to inject `${PHP_FPM_HOST}`/`${PHP_FPM_PORT}` from ENV into NGINX config. See `nginx/README.md`.
- [mwaeckerlin/wordpress-php-fpm]: delivers WordPress, expects DB params from ENV (defaults in the Dockerfile) and writes to `/app/wp-content`. See `php-fpm/README.md`.
- [mwaeckerlin/nginx] / [mwaeckerlin/php-fpm] base: describe the headless base images and ENV configuration; see their READMEs.

[mwaeckerlin/wordpress-nginx]: https://github.com/mwaeckerlin/wordpress-nginx "NGINX Service for WordPress"
[mwaeckerlin/wordpress-php-fpm]: https://github.com/mwaeckerlin/wordpress-php-fpm "PHP-FPM Service for WordPress"
[mwaeckerlin/nginx]: https://github.com/mwaeckerlin/nginx "NGINX Service Base Image"
[mwaeckerlin/php-fpm]: https://github.com/mwaeckerlin/php-fpm "PHP-FPM Service Base Image"
[wordpress]: https://hub.docker.com/_/wordpress "the official wordpress docker image"

## Debugging

Control WordPress debugging via `WORDPRESS_DEBUG` without touching code:

- What is "log"? Writes errors to `wp-content/debug.log` inside the WordPress folder. No UI impact; ideal for production analysis.
- Errors are never shown in the browser: the php-fpm base forces `display_errors` off, so debug output only ever goes to a log (the container log or the WP debug log).
- Custom log path: set `WORDPRESS_DEBUG_LOG=wp-content/logs/debug.log` (or an absolute path); it switches debug on by itself.

Typical setups:

- Production: `WORDPRESS_DEBUG=false`
- Errors to the container log: `WORDPRESS_DEBUG=true`
- Analysis without impacting UI: `WORDPRESS_DEBUG=log`

Docker Compose example:

```yaml
services:
  wordpress-php-fpm:
    image: mwaeckerlin/wordpress-php-fpm
    environment:
      WORDPRESS_DB_PASSWORD: <secret>
      WORDPRESS_DB_HOST: wordpress-db
      WORDPRESS_DEBUG_LOG: wp-content/debug.log
    volumes:
      - wp-content:/app/wp-content
      - wp-secrets:/app/wp-secrets
```

Quick checks:

```bash
# View the log when WORDPRESS_DEBUG=log; the image has no shell, the PHP CLI reads the file
docker exec wordpress-php-fpm /usr/bin/php -r 'readfile("/app/wp-content/debug.log");'
```
