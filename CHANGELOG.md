# Changelog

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
