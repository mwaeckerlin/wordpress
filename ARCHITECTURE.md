# Architecture

| | |
| --- | --- |
| **Recipient** | Operators of the WordPress stack and developers of its two images |
| **Date** | 2026-10-30 |
| **Basis** | The repository at version 1.0.3 with wordpress-nginx 1.0.3 and wordpress-php-fpm 1.0.5, and the images published on 2026-10-29 |
| **Purpose** | How the WordPress stack is split into images, wired, run and published |

## 1. Introduction and Goals

### 1.1 Requirements Overview

The stack runs WordPress with two images and a database: mwaeckerlin/wordpress-nginx serves the static files and forwards PHP, mwaeckerlin/wordpress-php-fpm runs WordPress, and a MariaDB database holds the content. Configuration and secrets exist in the PHP-FPM container only. Every feature is listed in [FEATURES.md](FEATURES.md), those of the images in [nginx/FEATURES.md](nginx/FEATURES.md) and [php-fpm/FEATURES.md](php-fpm/FEATURES.md).

### 1.2 Quality Goals

| Goal | What it means here |
| --- | --- |
| Small attack surface | Both images are headless; the web container holds every PHP file of WordPress empty |
| Separation | Only PHP-FPM reaches the database; the web container never sees `wp-config.php` or the secrets |
| Configuration without files | Every setting is an environment variable with a default; keys and salts are generated on the first start |
| Published address | The stack publishes WordPress on every address of the host unless `BIND_ADDRESS` names one |

### 1.3 Stakeholders

| Stakeholder | Interest |
| --- | --- |
| Operator | Starts the stack, sets the database password and the URLs, keeps the volumes |
| Administrator of the site | Installs WordPress, logs in, installs plugins and themes |
| Maintainer | Keeps WordPress, PHP and nginx current through the base images |

## 2. Architecture Constraints

- The images build on mwaeckerlin/nginx and mwaeckerlin/php-fpm; no image carries a shell.
- Each image lives in a repository of its own, included here as the submodules `nginx` and `php-fpm`, and publishes itself.
- Every image is published for amd64 and arm64 by the shared workflow of `mwaeckerlin/scratch`.

## 3. Context and Scope

### 3.1 Business Context

![Context](context.svg)

<details>

<summary>PlantUML source</summary>

```plantuml
@startuml context
left to right direction
actor "Visitor and\nadministrator" as user
package "WordPress stack" {
  node "wordpress-nginx" as nginx
  node "wordpress-php-fpm" as php
  database "[[#ext-database Database]]" as db
}
cloud "[[#ext-application-source Application source]]" as source
cloud "[[#ext-registry Image registry]]" as registry
user --> nginx : HTTP, port 8123
nginx --> php : FastCGI, port 9000
php --> db : SQL, port 3306
source --> nginx : latest.tar.gz at build
source --> php : latest.tar.gz at build
registry --> nginx : pull
registry --> php : pull
@enduml
```

</details>

### 3.2 Technical Context

| Interface | Between | Content |
| --- | --- | --- |
| Port `8080`, published as `8123` | visitor → wordpress-nginx | HTTP |
| Port `9000` | wordpress-nginx → wordpress-php-fpm | FastCGI, `PHP_FPM_HOST` and `PHP_FPM_PORT` |
| Port `3306` | wordpress-php-fpm → wordpress-db | SQL, `WORDPRESS_DB_*` |
| `NGINX_HOST` | wordpress-php-fpm → wordpress-nginx | WordPress calls to itself, such as WP-Cron |

## 4. Solution Strategy

- Both images unpack the same WordPress release into `/app`, so both containers see the same file layout. The web image empties every PHP file, so nginx knows that it exists and never holds its content.
- `wp-config.php` reads every setting from the environment and generates the keys and salts on the first start into `/app/wp-secrets`, which only the PHP-FPM container mounts.
- Two networks separate the web container from the database.

## 5. Building Block View

![Building blocks](building-blocks.svg)

<details>

<summary>PlantUML source</summary>

```plantuml
@startuml building-blocks
left to right direction
package "mwaeckerlin" {
  package "wordpress-nginx" {
    component "WordPress files,\nPHP files emptied" as nfiles
  }
  package "wordpress-php-fpm" {
    component "WordPress files" as pfiles
    component "wp-config.php" as config
  }
  component "mwaeckerlin/nginx" as nginx
  component "mwaeckerlin/php-fpm" as fpm
  component "mwaeckerlin/very-base" as verybase
  component "mwaeckerlin/allow-write-access" as access
}
package "WordPress.org" {
  component "[[#ext-application-source Application source]]" as source
}
verybase --> nfiles : build stage
verybase --> pfiles : build stage
source --> nfiles
source --> pfiles
nginx --> nfiles : final stage
fpm --> pfiles : final stage
@enduml
```

</details>

| Block | Content |
| --- | --- |
| `nginx/` | the repository wordpress-nginx: `Dockerfile`, `docker-compose.yml`, tests |
| `php-fpm/` | the repository wordpress-php-fpm: `Dockerfile`, `wp-config.php`, tests |
| `docker-compose.yml` | the development stack: both images, `wordpress-db`, `wp-access-fix`, volumes and networks |
| `tests/e2e/` | the end-to-end stack and its tests |

## 6. Runtime View

### 6.1 First Start and Installation

![Installation](installation.svg)

<details>

<summary>PlantUML source</summary>

```plantuml
@startuml installation
actor Administrator
participant "wordpress-nginx" as nginx
participant "wordpress-php-fpm" as php
database "wordpress-db" as db
php -> php : wp-config.php: keys and salts\ninto /app/wp-secrets
Administrator -> nginx : GET /
nginx -> php : FastCGI index.php
php -> db : is WordPress installed?
db --> php : no
php --> Administrator : 302 /wp-admin/install.php
Administrator -> nginx : POST install.php?step=2
nginx -> php : FastCGI install.php
php -> db : create tables, administrator
php --> Administrator : Success!
@enduml
```

</details>

### 6.2 A Page Request

nginx answers a request for a stylesheet, script or image from `/app` itself. A request for a PHP file that exists in `/app` goes to PHP-FPM; a path without a file reaches `index.php`, the front controller of WordPress. PHP-FPM runs the file from its own `/app`, where the PHP files carry their content, and reads the database.

## 7. Deployment View

![Stack](stack.svg)

<details>

<summary>PlantUML source</summary>

```plantuml
@startuml stack
left to right direction
node "php-network" {
  node "wordpress-nginx" as nginx
}
node "db-network" {
  node "wordpress-db" as db
}
node "wordpress-php-fpm" as php
database "wp-content" as content
database "wp-secrets" as secrets
database "db-data" as data
nginx --> php : php-network
php --> db : db-network
content -- nginx
content -- php
secrets -- php
data -- db
@enduml
```

</details>

wordpress-php-fpm sits in both networks; wordpress-nginx in `php-network` only, wordpress-db in `db-network` only. `wp-content` is shared by both containers; a new volume takes the files of the container that mounts it first, so wordpress-nginx starts after wordpress-php-fpm. `wp-access-fix` gives the runtime user the volumes `wp-content` and `wp-secrets`. Each image is built and published by its own repository with the shared workflow of `mwaeckerlin/scratch`, for amd64 and arm64, under `latest`, `YYYYMMDD`, the version and the version with the date.

## 8. Cross-cutting Concepts

### 8.1 Configuration

The settings of both images are listed in [README.md](README.md). The PHP limits come from mwaeckerlin/php-fpm.

### 8.2 Security

- No secret is in an image: `WORDPRESS_DB_PASSWORD` has no default, the keys and salts are generated on the first start.
- `wp-config.php` and `/app/wp-secrets` exist in the PHP-FPM container only.
- The PHP-FPM base locks error display, session upload progress and fatal error backtraces off.

### 8.3 Testing

`npm test` runs the docs contract, the compose contract, the tests of both images, the image contract and the end-to-end suite. The end-to-end suite installs WordPress, logs in, checks configuration, secrets and the database network, recreates every container on the same volumes and logs in again with the session of before. Every test is listed in [TESTS.md](TESTS.md).

## 9. Architecture Decisions

| Number | Decision | Reason |
| --- | --- | --- |
| 9.1 | Two images, one process each | nginx and PHP-FPM are separate services, and the web container needs neither PHP nor the configuration |
| 9.2 | PHP files empty in the web image | nginx decides by the existence of a file whether to forward it, and never holds code or configuration |
| 9.3 | Keys and salts generated on the first start | A value in the image would be the same in every installation |

## 10. Quality Requirements

| Requirement | Measured by |
| --- | --- |
| Installation, login and persistence work | `tests/e2e/` |
| Configuration, secrets and database stay behind nginx | `tests/e2e/` |
| Every PHP file of the web image is empty | `nginx/tests/config-contract.sh` |
| Both images are headless | `tests/image-contract.sh` |

## 11. Risks and Technical Debt

| Risk | Consequence |
| --- | --- |
| Both images take the latest WordPress release at build time | Two images built on different days can carry different WordPress versions; they are built and published together |
| An existing `wp-content` volume keeps the files of its first start | A new WordPress release in the image does not replace the files in the volume; WordPress updates them itself |

## 12. Glossary

### 12.1 External Functions

| Logical designation | Description | Supplier |
| --- | --- | --- |
| <a id="ext-application-source"></a>Application source | The WordPress release `latest.tar.gz` | WordPress.org |
| <a id="ext-database"></a>Database | The SQL server of the content, image `mariadb` | MariaDB Foundation |
| <a id="ext-registry"></a>Image registry | Stores and serves the published images | Docker Hub, Docker Inc. |

### 12.2 Terms

| Term | Meaning |
| --- | --- |
| <a id="term-front-controller"></a>Front controller | `index.php`, which answers every path without a file of its own |
| <a id="term-wp-content"></a>`wp-content` | Plugins, themes and uploads of WordPress |
| <a id="term-wp-secrets"></a>`wp-secrets` | The keys and salts that sign the login cookies |
