# Alpine 3.24 + Nginx + [nginx-mod-http-auth-jwt][nginx-mod-http-auth-jwt]

The image is intended to serve built (static) js applications with reverse proxy + jwt authorization

- nginx 1.30
- runs as the non-root `nginx` user and exposes port `8080`
- built for `linux/amd64`, `linux/arm64` and `linux/arm/v7`

## Usage

Add your application and a configuration template to the image

```Dockerfile
FROM ghcr.io/teneff/nginx-jwt:latest

COPY dist/ /var/www/application/
COPY app.conf.template /etc/nginx/templates/
```

and pass the variables used by the template when starting it (see the [example](#example) below)

```sh
docker build -t my-app .

docker run -p 8080:8080 \
    -e NGINX_PORT=8080 \
    -e SERVER_NAME=example.com \
    -e SERVICE1_HOST=service1:3000 \
    -e SERVICE1_AUTH="Basic dXNlcjpwYXNz" \
    -e SERVICE1_TIMEOUT=30s \
    -e JWKS_URI=https://auth.example.com/.well-known/jwks.json \
    my-app
```

nginx resolves the host names in its configuration on startup and exits if it can't, so in this example `service1` has to be on the same Docker network (`--network`).

## Entrypoint

When the command is `nginx` (the default) or `nginx-debug`, the entrypoint goes through the files in `/docker-entrypoint.d` in version order before starting it. Executable `*.sh` files are run, executable `*.envsh` files are sourced and everything else is ignored.

Set `NGINX_ENTRYPOINT_QUIET_LOGS` to silence its messages.

### 10-envsubst-on-templates

As in the [official nginx docker image][official-docker-image], this script reads the template files in `/etc/nginx/templates/*.template` and outputs the result of executing envsubst to `/etc/nginx/http.d`, e.g. `app.conf.template` becomes `app.conf`.

Only defined environment variables are substituted, so nginx variables like `$uri` are left untouched. A missing variable stays in the output as `${NAME}`, which nginx will reject or misread, so set all of them.

| Variable                         | Default                 | Description                                                     |
|----------------------------------|-------------------------|-----------------------------------------------------------------|
| `NGINX_ENVSUBST_TEMPLATE_DIR`    | `/etc/nginx/templates`  | where the templates are read from                               |
| `NGINX_ENVSUBST_TEMPLATE_SUFFIX` | `.template`             | suffix of the template files                                    |
| `NGINX_ENVSUBST_OUTPUT_DIR`      | `/etc/nginx/http.d`     | where the results are written, must be writable and included by nginx |
| `NGINX_ENVSUBST_FILTER`          |                         | regular expression limiting which variables are substituted     |

Stream templates (`*.stream-template`) are not supported, the container fails to start if there are any.

## Default site

The image keeps Alpine's default site, which answers `404` on port `8080` to any request that no other `server` matches. A `server` listening on the same port therefore only receives requests for its `server_name`. For example with `SERVER_NAME=example.com` a request to `http://localhost:8080` returns `404`.

## nginx-mod-http-auth-jwt ([docs](https://github.com/kjdev/nginx-auth-jwt/tree/0.11.0))

The module restricts locations to requests with a valid JWT (e.g. an OAuth2 access token) and can fetch the keys from a JWKS endpoint.

### Example

`app.conf.template`

```nginx
proxy_cache_path /var/cache/nginx levels=1 keys_zone=foo:10m;

server {
    listen       ${NGINX_PORT};
    server_name  ${SERVER_NAME} www.${SERVER_NAME};

    location / {
        root   /var/www/application;
        try_files $uri /index.html;
    }

    location /api/service1 {
        auth_jwt                             "closed site";
        auth_jwt_key_request                 /jwks_uri;
        proxy_pass                           http://${SERVICE1_HOST};
        proxy_set_header Authorization       "${SERVICE1_AUTH}";
        proxy_set_header Host                $http_host;
        proxy_set_header X-Real-IP           $remote_addr;
        proxy_set_header X-Forwarded-For     $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto   $scheme;
        proxy_read_timeout                   ${SERVICE1_TIMEOUT};
    }

    location = /jwks_uri {
        internal;
        proxy_cache foo;
        proxy_pass  ${JWKS_URI};
    }
}
```

## Upgrading to nginx 1.30

Compared to the images based on nginx 1.28, requests to proxied servers now use HTTP/1.1 with keepalive and no longer send `Connection: close`. Add `proxy_http_version 1.0;` to a `location` if its backend relies on the old behaviour.

## Development

Build the image and run the smoke test (requires docker, curl and openssl)

```sh
docker build -t nginx-jwt .
test/smoke.sh nginx-jwt
```

[nginx-mod-http-auth-jwt]: https://pkgs.alpinelinux.org/package/v3.24/main/x86_64/nginx-mod-http-auth-jwt

[official-docker-image]: https://hub.docker.com/_/nginx
