# Лаба 5 — Внутренний GitLab команды: единый вход, nginx-рубеж и раннеры

**Цель**: развернуть внутренний GitLab команды, настроить единый вход, поставить nginx рубежом, настроить CI/CD со статическими и динамическими раннерами, обеспечить мониторинг.

> [!NOTE]
> **Быстрый старт**
>
> Добавьте в `/etc/hosts` машины следующую строку:
>
> ```txt
> 127.0.0.1 keycloak.local gitlab.local registry.gitlab.local grafana.local app.local alertmanager.local
> ```
>
> Скопируйте и заполните `.env`:
>
> ```bash
> cp .env.example .env
> ```
>
> Сгенерируйте сертификаты:
>
> ```bash
> nginx/gen-certs.sh
> ```
>
> Загрузите crt в Docker:
>
> ```bash
> nginx/trust-registry.sh
> ```
>
> Загрузите crt в браузер, например, в `chrome://settings/certificates`
>
> Запустите стенд:
>
> ```bash
> docker compose up -d
> ```

## Часть 1 — Единый вход в GitLab и Grafana (Keycloak)

### Развертывание

Конфигурацией [`docker-compose.yml`](./docker-compose.yml) развернем GitLab и Grafana, привяжем к ним вход через Keycloak по протоколу openid-connect.
Отдельно вынесем конфигурацию GitLab в [`gitlab/gitlab.rb`](./gitlab/gitlab.rb).

```mermaid
flowchart LR
    U["Браузер"]

    subgraph docker["docker-сеть"]
        G["GitLab<br/>client: gitlab"]
        F["Grafana<br/>client: grafana"]
        K["Keycloak<br/>realm: lab"]
    end

    U -->|"gitlab.local:8929"| G
    U -->|"grafana.local:3000"| F
    U -->|"keycloak.local:8080<br/>логин и пароль"| K
    G -.->|"OIDC: код → токен"| K
    F -.->|"OIDC: код → токен"| K
```

> _Cплошные стрелки - браузер, пунктирные - GitLab и Grafana._

Разберемся с сетевым взаимодействием внутри лабы и на хосте.
Keycloak требует единый адрес обращения к сервисам, но адреса различаются при общении внутри и снаружи сети Docker.
Адреса внутренней сети заданы через `networks.default.aliases`.
А на хосте нужно прописать все необходимые адреса в `/etc/hosts`.

```txt
127.0.0.1 keycloak.local gitlab.local registry.gitlab.local grafana.local app.local
```

> [!WARNING]
> В первые запуски на GitLab выпадала ошибка `Could not authenticate you from OpenIDConnect because "Can't verify csrf token authenticity`. Это связано с тем, что в GitLab по умолчанию идет работа через https соединение, поэтому для первой части пришлось явно выключить tls и задать адреса с http.

### Настройка realm

> [!NOTE]
> Сначала пробуем создать все это через UI. Это оказалось довольно просто и интуитивно.

С помощью конфигурации [`keycloak/realm-lab.json`](./keycloak/realm-lab.json) Keycloak bootstrap-методом настраивает realm.

Realm - это изолированное пространство, оно называется `lab` и содержит пользователя и два клиента. Client - регистрация в Keycloak приложений: GitLab и Grafana. Оба по протоколу OpenID Connect

```json
{
    "realm": "lab",
    "enabled": true,
    "sslRequired": "none",
    "clients": [
        {"clientId": "gitlab", ... },
        {"clientId": "grafana", ... }
    ],
    "users": [
        {"username": "${TEST_USER_USERNAME}", ... }
    ]
}
```

### Алгоритм входа

Для описания входа используем диаграмму последовательности.

```mermaid
sequenceDiagram
    participant B as Браузер
    participant A as GitLab / Grafana
    participant K as Keycloak

    B->>A: 1. Нажал «Keycloak»
    A-->>B: 2. Редирект на Keycloak
    B->>K: 3. Логин и пароль
    K-->>B: 4. Редирект обратно с кодом
    B->>A: 5. Передал код
    A->>K: 6. Код + client secret → токены
    A-->>B: 7. Сессия открыта
```

1. Пользователь выбирает вход через Keycloak.
2. _Сервис_ производит редирект на страницу входа Keycloak, в параметрах запроса сообщает: кто спрашивает (`client_id`), куда вернуть (`redirect_uri`), что нужно знать о пользователе (`scope`), случайную метку (`state`) и проверочное значение PKCE.
3. Пользователь вводит логин и пароль **на странице Keycloak**.
4. Keycloak проверяет, что `redirect_uri` совпадает с зарегистрированным в `client`, и отправляет браузер обратно с одноразовым `code`.
5. Происходит редирект обратно в _сервис_, `code` отправляется сервису.
6. _Сервис_ обменивает `code` и `client secret` на токены в Keycloak.
7. Из токена приложение создаёт или находит учётную запись и открывает сессию.

Ни GitLab, ни Grafana не проверяют пароли сами. Они доверяют Keycloak на трёх основаниях:

- Каждый сервис знает, где находится Keycloak, и принимает подтверждение входа только оттуда.
- У gitlab и grafana есть свои client_id и секреты, согласованные с Keycloak (GITLAB_OIDC_SECRET, GRAFANA_OIDC_SECRET).
- Keycloak возвращает пользователя только на адрес, указанный в client, поэтому код нельзя перенаправить на чужой адрес.

### Демонстрация единого входа

Пробуем войти в GitLab, нажимаем снизу кнопку "Keycloak".

![1-gitlab-1-login](./graphics/1-gitlab-1-login.png)

Попадаем на страницу входа Keycloak, вводим логин и пароль.

![1-gitlab-2-kck](./graphics/1-gitlab-2-kck.png)

Попадаем на домашнюю страницу GitLab авторизованными.

![1-gitlab-3-home](./graphics/1-gitlab-3-home.png)

Пробуем войти в Grafana, нажимаем снизу кнопку "Keycloak".

![1-grafana-1-login](./graphics/1-grafana-1-login.png)

Сессия Keycloak уже сохранена в браузере, поэтому пропускаем страницу входа.
Попадаем на домашнюю страницу GitLab авторизованными.

![1-grafana-3-home](./graphics/1-grafana-3-home.png)

## Часть 2 — nginx как рубеж перед GitLab

### Сертификация

Для начала создадим ключ и сертификат, создадим единый самоподписанный для всех используемых адресов.
Для воспроизводимости лабы напишем идемпотентный скрипт создания сертификатов [`nginx/gen-certs.sh`](./nginx/gen-certs.sh).
Скрипт находит рабочую директорию, проверяет наличие сертификатов, подписывает их.

```bash
#!/usr/bin/env bash
set -euo pipefail

# certs directory path
certs_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/certs"

# idempotence
if [[ -e "$certs_dir/server.crt" && "${1:-}" != "--force" ]]; then
  echo "The certificates are already in $certs_dir (to regenerate: --force)"
  exit 0
fi

mkdir -p "$certs_dir"

openssl req -x509 -newkey rsa:2048 -nodes -days 365 \
  -keyout "$certs_dir/server.key" \
  -out "$certs_dir/server.crt" \
  -subj "/CN=gitlab.local" \
  -addext "subjectAltName=DNS:gitlab.local,DNS:registry.gitlab.local,DNS:keycloak.local,DNS:grafana.local,DNS:app.local"

chmod 600 "$certs_dir/server.key"
echo "Completed: $certs_dir"
```

### Reverse proxy с TLS-терминацией

Настроим сервисы согласно схеме.

```mermaid
flowchart LR
    U["Браузер"]

    subgraph docker["docker-сеть"]
        N["nginx<br/>TLS, редирект 80 → 443"]
        G["GitLab<br/>client: gitlab"]
        F["Grafana<br/>client: grafana"]
        K["Keycloak<br/>realm: lab"]
        A["Приложение"]
    end

    U -->|"https://*.local<br/>443"| N
    N -->|"gitlab.local"| G
    N -->|"grafana.local"| F
    N -->|"keycloak.local"| K
    N -->|"app.local"| A
    G -.->|"OIDC: код → токен<br/>(через nginx)"| K
    F -.->|"OIDC: код → токен<br/>(через nginx)"| K
```

> _Cплошные стрелки - путь запросов от браузера, пунктирные - GitLab и Grafana._

Сперва настроим стенд в [`docker-compose.yml`](./docker-compose.yml).
Добавим nginx, привяжем к нему все `*.local` адреса.
Переведем все пути Keycloak на корректные `https://*.local` через nginx, в том числе в конфигурациях
[`gitlab/gitlab.rb`](./gitlab/gitlab.rb) и [`keycloak/realm-lab.json`](./keycloak/realm-lab.json).

```yml
services:
    nginx:
        image: nginx:1.31.10-alpine
        container_name: nginx
        ports:
            - "80:80"
            - "443:443"
        networks:
            default:
                aliases:
                    - app.local
                    - keycloak.local
                    - gitlab.local
                    - registry.gitlab.local
                    - grafana.local
        volumes:
            - ./nginx/snippets:/etc/nginx/snippets:ro
            - ./nginx/conf.d:/etc/nginx/conf.d:ro
            - ./nginx/certs:/etc/nginx/certs:ro
```

Рассмотрим конфигурацию Nginx.

```tree
nginx/
├── certs
│   ├── server.crt        # gitignore
│   └── server.key        # gitignore
├── conf.d
│   ├── 00-redirect.conf  # 80->443
│   ├── app.conf
│   ├── gitlab.conf
│   ├── grafana.conf
│   └── keycloak.conf
├── snippets
│   ├── proxy.conf
│   └── tls.conf
└── gen-certs.sh
```

Все сервисы настроены одинаково и используют общие настройки proxy и tls из [`nginx/snippets/`](./nginx/snippets/).
Для примера рассмотрим [`nginx/conf.d/app.conf`](./nginx/conf.d/app.conf).

```nginx
server {
    listen 443 ssl;
    http2 on;
    server_name app.local;

    include snippets/tls.conf;

    location / {
        set $upstream http://app:8000;
        proxy_pass $upstream;
        include snippets/proxy.conf;
    }
}
```

Итерация 1

> [!WARNING]
> Nginx падает на этапе запуска контейнера `failed to bind host port 0.0.0.0:80/tcp: address already in use`.
> Порт 80 занят. Смотрим использование портов: предустановленный Apache украл порт 80.
> Казним сервис apache2 на хосте: `systemctl stop apache2 && systemctl disable apache2`.

Итерация 2

> [!WARNING]
> Gitlab упал, смотрим логи: `FATAL: <...> Read-only file system @ apply2files - /etc/gitlab/trusted-certs/lab.crt`.
> Gitlab ругается на права доступа, так как хочет ограничить их для сертификата, а он read-only.
> Монтируем сертификат без `:ro`.

Итерация 3

> [!WARNING]
> Nginx упал, смотрим логи: `nginx: [emerg] host not found in upstream "app" in /etc/nginx/conf.d/app.conf:9`
> Nginx не может разрешить адреса сервисов: проблема при запуске и перезапуске контейнеров.
> Включаем резолвер динамически с кешем в 10 секунд: `resolver 127.0.0.11 valid=10s;` в [`nginx/snippets/proxy.conf`](./nginx/snippets/proxy.conf)

### Демонстрация tls соединения

Сертификат импортируем [в браузер](chrome://settings/certificates).

![2-browser-crt](./graphics/2-browser-crt.png)

Теперь все домены открываются через https, например, GitLab и app.

![2-gitlab-tls](./graphics/2-gitlab-tls.png)

![2-app-tls](./graphics/2-app-tls.png)

### Правила доступа

#### Правило 1 - закрываем всю внутрянку

Закрываем снаружи все, что не нужно: убираем из [`docker-compose.yml`](./docker-compose.yml) все ports наружу.

#### Правило 2 - ограничиваем доступ к админской зоне

Закрепим подсеть Docker в конфигурации [`docker-compose.yml`](./docker-compose.yml).

```yml
networks:
    default:
        ipam:
            config:
                - subnet: 172.30.0.0/24
```

Добавим конфигурацию [`nginx/snippets/internal-only.conf`](./nginx/snippets/internal-only.conf) для фильтрации запросов вне сети Docker и хоста.

```nginx
allow 172.30.0.1;
allow 127.0.0.1;
deny all;
```

Теперь включим этот фильтр в обработчики для `gitlab.local/admin`, `keycloak.local/admin` и `keycloak.local/realms/master`.

```nginx
location ~ ^/admin(/|$) {
    include snippets/internal-only.conf;
    set $upstream http://gitlab:80;
    proxy_pass $upstream;
    include snippets/proxy.conf;
}
```

> Через админку управляют пользователями, настройками инстанса и раннерами, то есть доступом к коду и секретам всех пайплайнов, поэтому фильтр по адресу срабатывает до приложения и закрывает её, даже если пароль root слабый или утёк.

```nginx
location /realms/master {
    include snippets/internal-only.conf;
    set $upstream http://keycloak:8080;
    proxy_pass $upstream;
    include snippets/proxy.conf;
}

location ~ ^/admin(/|$) {
    include snippets/internal-only.conf;
    set $upstream http://keycloak:8080;
    proxy_pass $upstream;
    include snippets/proxy.conf;
}
```

> Master-realm управляет всем Keycloak, а значит и входом во все остальные сервисы: его компрометация позволяет войти под любым пользователем, поэтому снаружи он закрыт полностью.

Проверяем работу блокировки, открываем с хоста - работает.

![2-admin-allow](./graphics/2-admin-allow.png)

Открываем с виртуальной машины, записав в `/etc/hosts` строку `192.168.56.1 gitlab.local` - доступ блокируется.

![2-admin-deny](./graphics/2-admin-deny.png)

Nginx закрывает соединения с внешних адресов с ошибкой 403.

> [!WARNING]
> На тестах с другого хоста случилась интересная ситуация, стоившая мне получаса разбирательств.
>
> Я запускаю первую попавшуюся **виртуалку** с настроенной виртуальной сетью vboxnet0 до хоста и **вдруг приложение перестает открываться**.
> Оказалось, у меня на хосте все это время не мог подняться k3s, потому что он ждал возвращения той самой сети vboxnet0.
> Как только сеть и запущенная виртуалка с k3s-agent поднялась, а я перезагрузил контейнер Nginx, **k3s перехватил порты**.
> Стартовал умиравший k3s кластер, вытеснив стенд с лабой с портов на 0.0.0.0!
>
> До чего живучий этот kubernetes...

#### Правило 3 - ставим rate limiting на страницу логина

Добавляем настройку лимитов [`nginx/conf.d/00-limits.conf`](./nginx/conf.d/00-limits.conf)

```nginx
map $request_method $login_key {
    POST    $binary_remote_addr;
    default "";
}
limit_req_zone $login_key zone=login:10m rate=5r/m;
limit_req_status 429;
```

Теперь включим rate limiting в обработчики для `gitlab.local/users/sign_in` и `keycloak.local/realms/lab/login-actions/authenticate`.

```nginx
location = /users/sign_in {
    limit_req zone=login burst=5 nodelay;
    set $upstream http://gitlab:80;
    proxy_pass $upstream;
    include snippets/proxy.conf;
}
```

> Форма входа открыта всем по определению, и лимит в nginx отсекает перебор паролей до того, как запросы дойдут до GitLab и его дорогой проверки пароля.

```nginx
location = /realms/lab/login-actions/authenticate {
    limit_req zone=login burst=5 nodelay;
    set $upstream http://keycloak:8080;
    proxy_pass $upstream;
    include snippets/proxy.conf;
}
```

> В Keycloak защита от перебора по умолчанию выключена, поэтому лимит в nginx остаётся единственным барьером на пути подбора паролей.

Проверяем rate limiting: сделаем несколько запросов, типа "перебираем пароль".
Спустя несколько запросов ошибка формата запроса 422 превращается в 429 (too many requests).

![2-rate-limiting](./graphics/2-rate-limiting.png)

## Часть 3 — CI/CD: статические и динамические раннеры

### Шаг 1. Поднимаем раннеры

Настроим стенд в [`docker-compose.yml`](./docker-compose.yml) в соответствии со схемой.

```mermaid
flowchart LR
    subgraph net_default["сеть default · 172.30.0.0/24"]
        G["GitLab"]
    end

    N["nginx<br/>default: 172.30.0.10<br/>ci: 172.31.0.10"]

    subgraph net_ci["сеть ci · 172.31.0.0/24"]
        RS["runner-static"]
        RK["runner-k8s"]
        K["k3s"]
        J["контейнеры задач"]
    end

    RS -->|"https://gitlab.local"| N
    RK -->|"https://gitlab.local"| N
    N -->|"http"| G
    RK -->|"API 6443"| K
    K --> N
    RS -.->|"docker.sock: создаёт"| J
    J --> N
```

> _Сплошные стрелки — сетевые запросы внутри Docker-сетей, пунктирные — обращения через `docker.sock`._

- Static runner имеет доступ к docker.sock, чтобы можно было собирать другие контейнеры.
- Dynamic runner использует отдельный контейнер с k3s, в котором под каждую задачу создаётся одноразовый под.
- Runners изолируются в сеть ci и могут обращаться к GitLab только через Nginx.

> [!NOTE]
> Тут пришлось отступить: `docker.sock` даёт root на хосте и обходит сетевую изоляцию `ci`.
> Однако без него сборку контейнеров организовать становится намного сложнее, а в рамках лабы усложнять ещё сильнее нет смысла.

![3-network](./graphics/3-network.png)

```yml
services:
    nginx:
        image: nginx:1.31.10-alpine
        container_name: nginx
        ports:
            - "80:80"
            - "443:443"
        networks:
            default:
                ipv4_address: 172.30.0.10
                aliases:
                    - app.local
                    - keycloak.local
                    - gitlab.local
                    - registry.gitlab.local
                    - grafana.local
            ci:
                ipv4_address: 172.31.0.10
                aliases:
                    - gitlab.local
                    - registry.gitlab.local

    gitlab-runner-static:
        image: gitlab/gitlab-runner:alpine-v19.5.3
        container_name: gitlab-runner-static
        networks: [ci]
        entrypoint: ["/bin/sh", "/runners/entrypoint.sh"]
        environment:
            RUNNER_TOKEN_FILE: /tokens/static
            CONFIG_TEMPLATE: /runners/static.toml
        volumes:
            - ./runners:/runners:ro
            - ./nginx/certs/server.crt:/etc/gitlab-runner/certs/gitlab.local.crt:ro
            - /var/run/docker.sock:/var/run/docker.sock
            - runner-tokens:/tokens:ro

    k3s:
        image: rancher/k3s:v1.37.2-k3s1
        container_name: k3s
        networks: [ci]
        privileged: true
        command: server --disable traefik --disable metrics-server --tls-san k3s
        environment:
            K3S_KUBECONFIG_OUTPUT: /output/kubeconfig.yaml
            K3S_KUBECONFIG_MODE: "644"
        tmpfs:
            - /run
            - /var/run
        volumes:
            - k3s-data:/var/lib/rancher/k3s
            - k3s-output:/output

    gitlab-runner-k8s:
        image: gitlab/gitlab-runner:alpine-v19.5.3
        container_name: gitlab-runner-k8s
        networks: [ci]
        entrypoint: ["/bin/sh", "/runners/entrypoint.sh"]
        environment:
            RUNNER_TOKEN_FILE: /tokens/dynamic
            CONFIG_TEMPLATE: /runners/k8s.toml
            K3S_KUBECONFIG: /k3s-output/kubeconfig.yaml
        volumes:
            - ./runners:/runners:ro
            - ./nginx/certs/server.crt:/etc/gitlab-runner/certs/gitlab.local.crt:ro
            - runner-tokens:/tokens:ro
            - k3s-output:/k3s-output:ro

networks:
    default:
        ipam:
            config:
                - subnet: 172.30.0.0/24
    ci:
        ipam:
            config:
                - subnet: 172.31.0.0/24
```

#### Сертификация сети Docker

_Демону Docker хоста_ нужны сертификаты, чтобы делать docker push в registry (из-за socket binding).
Настроим сертификаты _на хосте_, для этого напишем простой скрипт [`nginx/trust-registry.sh`](./nginx/trust-registry.sh), который помещает сертификаты в Docker. Этот скрипт должен запускаться после генерации сертификатов [`nginx/gen-certs.sh`](./nginx/gen-certs.sh).

```bash
#!/usr/bin/env bash
set -euo pipefail

# certs directory path
certs_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/certs"

if [[ ! -e "$certs_dir/server.crt" ]]; then
  echo "No certificate in $certs_dir: run nginx/gen-certs.sh first" >&2
  exit 1
fi

for host in registry.gitlab.local gitlab.local; do
  target="/etc/docker/certs.d/$host"
  sudo mkdir -p "$target"
  sudo cp "$certs_dir/server.crt" "$target/ca.crt"
  echo "Docker host now trusts $host ($target/ca.crt)"
done
```

#### Конфигурация runners

Далее настроим скрипт [`runners/entrypoint.sh`](./runners/entrypoint.sh) для _запуска контейнеров_ runners, который подставляет из переменных окружения пути к токенам gitlab и подменяет сетевой адрес кластера k3s.

```bash
#!/bin/sh
set -eu

RUNNER_TOKEN=$(cat "${RUNNER_TOKEN_FILE}")

sed "s|__RUNNER_TOKEN__|${RUNNER_TOKEN}|" "${CONFIG_TEMPLATE}" > /etc/gitlab-runner/config.toml

# k8s-only: wait kubeconfig from k3s, replace address
if [ -n "${K3S_KUBECONFIG:-}" ]; then
  until [ -s "${K3S_KUBECONFIG}" ]; do
    echo "waiting for k3s kubeconfig..."; sleep 2
  done
  sed 's|https://127.0.0.1:6443|https://k3s:6443|' "${K3S_KUBECONFIG}" > /etc/gitlab-runner/kubeconfig.yaml
  export KUBECONFIG=/etc/gitlab-runner/kubeconfig.yaml
fi

exec gitlab-runner run --working-directory=/home/gitlab-runner
```

Для самих runners используется стандартная TOML-конфигурация [`runners/static.toml`](./runners/static.toml) и [`runners/k8s.toml`](./runners/k8s.toml).

#### Bootstrap раннеров в Gitlab

> [!NOTE]
> Я отвергаю всякие попытки инструкций заставить делать что-то через UI!

Чтобы раннеры не приходилось регистрировать руками, пишем [`runners/bootstrap.sh`](./runners/bootstrap.sh) скрипт, который:

- заходит в контейнер к GitLab через docker exec CLI,
- создаёт токен администратора на сутки,
- по нему создаёт раннеры через API,
- удаляет токен администратора,
- сохраняет в том `runner-tokens` полученные токены.

Ставим на GitLab healthcheck, задаём пароль пользователя root.
Заворачиваем bootstrap-скрипт в `runners-bootstrap` контейнер без сети, с доступом `docker.sock`, в зависимостях указываем здоровый GitLab.

> [!WARNING]
> Пароль root gitlab несколько раз не давал запустить конфигурацию: то короткий, то без нужных символов.
> Тестировать его пригодность через UI я не стал целых три раза с мыслями: "ну теперь-то точно подойдет".

#### Проверка работы раннеров

В интерфейсе GitLab <https://gitlab.local/admin/runners> видим, что раннеры online.

![3-runners-online](./graphics/3-runners-online.png)

### Шаг 2. Решаем, какой раннер под какие задачи

**Статический раннер** получает все задачи, связанные с Docker хоста (ограничение) и коротким временем работы (преимущество).

- Сборка и публикация образа - кеш слоёв в демоне Docker хранится между запусками и есть доступ к docker.sock.
- Линтер - линт идет очень быстро, создание подов замедлит задачу.

**Динамический раннер** получает задачи, объем которых заранее неизвестен и может вызвать пиковую нагрузку, или те, что хорошо параллелятся.

- Тесты - объем между проектами сильно различается, легко выполнять параллельно, так как они независимы.
- Сканирование зависимостей, _поиск секретов_ - необходимость в чистом окружении для анализа чужого кода.
- _Интеграционный тест_ - полный запуск в чистом окружении и проверка работоспособности.
- _Сканирование уязвимостей образа_ - тяжелая пиковая нагрузка.

### Шаг 3. Проектируем пайплайн

> [!NOTE]
> Так как локальный репозиторий и репозиторий с лабой пересекаются, мной было придумано следующее решение.
> Добавляем в `.gitignore` директорию `workspace/`. Пишем скрипт отправки изменений в локальный репозиторий [`scripts/publish-app.sh`](./scripts/publish-app.sh).
> Скрипт зеркалирует содержимое `app/` в `workspace/`, коммитит и отправляет в gitlab.local.

Напишем пайплан [`app/.gitlab-ci.yml`](./app/.gitlab-ci.yml)

Зафиксируем и отправим изменения в репозиторий `scripts/publish-app.sh "Added pipeline"`, запуститься pipeline.

![3-pipeline](./graphics/3-pipeline.png)

> [!WARNING]
> Конечно, виртуальная приватная сеть помешала удачному запуску.
> Снова разбираться с сетями не хватит ни времени, ни нервов - просто отключаем его на время.

### Шаг 4. Проверяем на практике, что быстрее, static или dynamic

Обычный CI pipeline работает, но интересно все-таки проверить гипотезы:

- линт быстрее на статическом раннере (не тратим время на запуск пода),
- тесты лучше масштабируются на динамическом (поды создаются под нагрузку),
- как на результат влияет холодный и тёплый старт.

Метод: стенд [`scripts/bench.gitlab-ci.yml`](./scripts/bench.gitlab-ci.yml) повторяет этапы пайплайна (lint, test с матрицей из 4 версий Python, audit, build), но каждая задача запускается дважды: на `static` и на `dynamic`. Этапы работают как барьер, поэтому обе версии стартуют одновременно и сравниваются в равных условиях.

![3-bench](./graphics/3-bench.png)

Весь эксперимент запускает один скрипт [`scripts/bench.sh`](./scripts/bench.sh), _полностью написанный LLM_. Он трижды публикует стенд в отдельный проект `root/test-service` (первый запуск после сброса кэшей, остальные тёплые), ждёт пайплайн и забирает из API GitLab время ожидания и выполнения каждой задачи. Параллельно скрипт считает, сколько подов одновременно поднималось в k3s. Итог собирается в таблицу `workspace/bench-report.md`.

> Сборку сравнить честно не получится: на static работает `docker build` с кэшем слоёв хоста, а на dynamic Kaniko без `docker.sock` и без кэша. Это разные сборщики, поэтому вывод по ней приблизительный.

```bash
scripts/bench.sh --cold
```

<details>
<summary>
    Результаты измерений
</summary>

Запуск 1 (cold); пик одновременных подов k3s: 5

| Этап  | Раннер  | Задач | Статусы    | Ожидание, с (ср.) | Выполнение, с (ср.) | Этап целиком, с |
| ----- | ------- | ----- | ---------- | ----------------- | ------------------- | --------------- |
| lint  | static  | 1     | success x1 | 3.1               | 4.7                 | 7.7             |
| lint  | dynamic | 1     | success x1 | 1.8               | 28.5                | 30.3            |
| test  | static  | 4     | success x4 | 16.9              | 22.1                | 56.4            |
| test  | dynamic | 4     | success x4 | 1.7               | 39.2                | 62.6            |
| audit | static  | 1     | failed x1  | 0.1               | 121.3               | 121.4           |
| audit | dynamic | 1     | failed x1  | 2.1               | 118.3               | 120.4           |
| build | static  | 1     | success x1 | 1.6               | 97.4                | 99.1            |
| build | dynamic | 1     | success x1 | 3.1               | 28.4                | 31.5            |

Запуск 2 (warm); пик одновременных подов k3s: 5

| Этап  | Раннер  | Задач | Статусы    | Ожидание, с (ср.) | Выполнение, с (ср.) | Этап целиком, с |
| ----- | ------- | ----- | ---------- | ----------------- | ------------------- | --------------- |
| lint  | static  | 1     | success x1 | 2.2               | 23.0                | 25.2            |
| lint  | dynamic | 1     | success x1 | 0.6               | 39.6                | 40.2            |
| test  | static  | 4     | success x4 | 9.4               | 18.0                | 44.3            |
| test  | dynamic | 4     | success x4 | 2.5               | 39.7                | 61.4            |
| audit | static  | 1     | failed x1  | 2.5               | 134.8               | 137.3           |
| audit | dynamic | 1     | failed x1  | 2.6               | 28.0                | 30.5            |
| build | static  | 1     | success x1 | 0.1               | 2.5                 | 2.6             |
| build | dynamic | 1     | success x1 | 0.2               | 49.4                | 49.7            |

Запуск 3 (warm); пик одновременных подов k3s: 6

| Этап  | Раннер  | Задач | Статусы    | Ожидание, с (ср.) | Выполнение, с (ср.) | Этап целиком, с |
| ----- | ------- | ----- | ---------- | ----------------- | ------------------- | --------------- |
| lint  | static  | 1     | success x1 | 2.6               | 20.1                | 22.7            |
| lint  | dynamic | 1     | success x1 | 2.7               | 8.1                 | 10.8            |
| test  | static  | 4     | success x4 | 7.6               | 24.2                | 56.5            |
| test  | dynamic | 4     | success x4 | 1.1               | 48.8                | 70.2            |
| audit | static  | 1     | failed x1  | 1.6               | 164.7               | 166.4           |
| audit | dynamic | 1     | failed x1  | 3.0               | 82.4                | 85.4            |
| build | static  | 1     | success x1 | 0.2               | 2.4                 | 2.7             |
| build | dynamic | 1     | success x1 | 1.6               | 54.4                | 56.0            |

</details>

![3-bench-pipelines](./graphics/3-bench-pipelines.png)

По результатам трёх прогонов (1 cold, 2 warm) проверка гипотез дала следующее.

- Lint быстрее на static — подтверждена. Static выиграл в двух прогонах из трёх (7.7 и 25.2 с против 30.3 и 40.2 с у dynamic), среднее — 18.5 с против 27.1 с. На dynamic разброс велик (10.8–40.2 с): накладные расходы на запуск пода непредсказуемы.
- Test масштабируется лучше на dynamic — не подтверждена. Static быстрее во всех трёх прогонах: 44–57 с против 61–70 с. Меньшее ожидание у dynamic не компенсирует долгое выполнение — pull образа и отсутствие кеша зависимостей.
- Cold/warm существенно влияет — подтверждена. Прежде всего на build static: 99.1 с на cold против 2.5–2.7 с на warm (~37×) за счёт кеша слоёв Docker. Dynamic от кеша не зависит и показывает 31–56 с во всех прогонах — разница в пределах шума. Stage audit при этом штатно упал с кодом 1 на обоих runner'ах (pip-audit нашёл уязвимости), что подтвердило воспроизводимость результата на обеих инфраструктурах.

**В итоге** для небольшого проекта на одном узле static runner быстрее и стабильнее на lint, test и build. Dynamic (k8s + kaniko) оправдан при высоком параллелизме и требованиях к изоляции, но без registry-cache для kaniko и кеша зависимостей его выигрыш не реализуется.

## Часть 4 — Мониторинг

Для интеграции мониторинга, сбор метрик с Nginx, Keycloak, GitLab, а также алертов и Alertmanager с доступом только в локальной сети:

- добавляем в `/etc/hosts` и скрипт генерации сертификатов [`nginx/gen-certs.sh`](./nginx/gen-certs.sh) адрес `alertmanager.local`;
- в [`docker-compose.yml`](./docker-compose.yml) добавляем `alertmanager`, `prometheus`, `nginx-exporter` и `nginxlog-exporter`, в `nginx` добавляем алиас на `alertmanager.local` в сети `default`, в переменных `keycloak` активируем отдачу метрик;
- в конфигурации GitLab [`gitlab/gitlab.rb`](./gitlab/gitlab.rb) активируем отдачу метрик;
- в конфигурацию Nginx [`nginx/conf.d/`](./nginx/conf.d/) добавляем правила для `alertmanager.local` и отдачи состояния для экспортера `nginx:8080/stub_status`;
- в конфигурации nginxlog-exporter [`monitoring/nginxlog-exporter.hcl`](./monitoring/nginxlog-exporter.hcl) описываем собираемые из логов Nginx метрики;
- в конфигурации Prometheus [`monitoring/prometheus.yml`](./monitoring/prometheus.yml) устанавливаем сбор метрик от всех трех источников: Nginx, Keyсloak, GitLab;
- в конфигурации Grafana [`monitoring/grafana-datasource.yml`](./monitoring/grafana-datasource.yml) настроена связь с Prometheus, в [`monitoring/grafana-dashboard.yml`](./monitoring/grafana-dashboard.yml) директория с дашбордами [`monitoring/dashboards/`](./monitoring/dashboards/);
- в конфигурации Alertmanager [`monitoring/alertmanager.yml`](./monitoring/alertmanager.yml) настроены правила агрегации алертов;
- в конфигурации [`alert-rules.yml`](./monitoring/alert-rules.yml) настроены правила алертов.

Набросаем 3 дашборда под каждый сервис.

![4-gitlab](./graphics/4-gitlab.png)

![4-keycloak](./graphics/4-keycloak.png)

![4-nginx](./graphics/4-nginx.png)

> [!WARNING]
> Казалось бы, финишная прямая: просто ставим экспортер на nginx и собираем метрики со всех сервисов.
> Однако, чтобы получать метрики по статусам ответов, пришлось ставить nginx-LOGexporter, который собирает метрики по логам.
> И, конечно, сразу ничего не получилось: экспортер ни в какую не читал структурированные json логи, пришлось перейти на текстовые.

Далее напишем алерты, конечно же, для Nginx (не зря же мучились с его метриками).

- `NginxDown` (critical). Prometheus не получает метрики nginx или экспортер сообщает `nginx_up = 0` дольше 2 минут. Nginx — единственный вход в GitLab, Keycloak и Grafana, поэтому снаружи перестаёт работать всё сразу, включая вход и раннеры, которые ходят в GitLab только через него.
- `NginxHigh5xxRate` (warning). Доля ответов 5xx превышает 5% от всех за 5 минут. Сам nginx жив, но GitLab или Keycloak за ним отвечают ошибками (502/504): пользователи видят сбои, а пайплайны перестают получать задачи. Алерт доступности такое не ловит, потому что экспортер при этом отвечает.
- `NginxHighRequestRate` (warning). Поток запросов выше 100 req/s дольше 2 минут (в спокойном состоянии у нас около 1 req/s, в основном опрос раннеров). Это перебор паролей, сканирование или сорвавшийся клиент: грозит исчерпанием соединений и деградацией GitLab, а rate limiting из части 2 защищает только форму входа.

Для проверки вызовем алерт `NginxHigh5xxRate`. Для этого уроним приложение `docker compose stop app` и поспамим запросами на `app.local` несколько минут, получая 502 ответы. Как и ожидалось, спустя 5 минут прилетел алерт!

![4-alert](./graphics/4-alert.png)

## Выводы

Впервые взглянув на задание лабораторной, я подумал, что у меня уйдёт максимум пара дней, ведь нужно всего лишь поднять несколько сервисов и связать их между собой. Однако реальность оказалась куда более интересной и захватывающей. Целых 4 дня я развертывал это чудо DevOps-инфраструктуры. Это настолько увлекло меня, что отступила аж сама осенняя хандра! Хотя, возможно, дело в том, что за эти четыре дня успела начаться зима.

- В ходе работы я сначала поднял два сервиса (GitLab и Keycloak), затем настроил для них единый вход через Keycloak, что заставило настраивать хост и алиасы в сети докер на разрешение одинаковых между сетями имен `*.local`.
- Эту небольшую систему спрятал снаружи за Nginx, настроил генерацию сертификатов и использование их в TLS-терминации Nginx. Разумеется, пришлось снова перенастраивать адреса и алиасы в Docker-сетях, чтобы все сервисы продолжили находить друг друга.
- Настроил фильтрацию по адресам для чувствительных зон и rate limiting. Пока проверял работоспособность практически с виртуальной машины в виртуальной сети, случайно оживил k3s на хосте, который отобрал у nginx порты, а ведь, чтобы понять это, ушло немало времени.
- Поднял статический раннер и динамический с k3s в контейнере для него. Изолировал их в отдельную Docker-сеть `ci`. Но не может быть все так просто, когда дело касается безопасности! Пришлось писать настройки доверия сертификатам GitLab со стороны Docker, перенастраивать фильтры у nginx, ведь браузер вдруг захотел стучаться в эту `ci` сеть, а не в `default`!
- Далее всеми инструкциями в сети предлагалось вручную регистрировать раннеры, чему я также воспротивился и реализовал bootstrap контейнер, который регистрировал их на старте. Шаг влево, шаг вправо - расстрел! Пришлось ставить и ждать healthcheck на GitLab, затем обращаться по CLI через docker.sock, ведь по API получать токены не удалось. Целых три раза я ждал ~~запуска~~ падения GitLab, чтобы задать подходящий пароль root.
- Написал пайплайн, прогнал его, всё исполняется, уязвимости находятся. Но ведь непонятно, что круче, статические или динамические раннеры? Поэтому я сгенерировал эксперимент, где каждая задача исполняется и там, и там, замерил результаты трех запусков. Получилось, что в рамках одной машины статический раннер работает быстрее. Да, у динамического есть и масштабируемость и изоляция, но накладные расходы на создание окружения и скачивание ~~половины интернета~~ кучи ресурсов перебили выгоду в скорости.
- Наконец, просто собрал все метрики через Prometheus. Но нет же, с чего бы просто? Nginx просто так метрики не отдает - пришлось ставить парсер логов.

Большая часть сервисов ранее мне была известна, но все же я впервые развернул GitLab и Keyсloak, изучил работу OpenID Connect, запарился со структурой конфигурации Nginx, развернул динамический раннер с k3s в контейнере для запуска джоб. Я попробовал на практике очень многое, а ведь на практику всегда времени не хватает!

Мне понравилось. Если представится случай, обязательно посоветую эту лабу друзьям. Такие развлечения должны быть массовыми 😏.

[![Linux](https://img.shields.io/badge/Linux-FCC624?style=for-the-badge&logo=linux&logoColor=black)](https://www.linux.org/)
[![Docker](https://img.shields.io/badge/Docker-2496ED?style=for-the-badge&logo=docker&logoColor=white)](https://www.docker.com/)
[![Bash](https://img.shields.io/badge/Bash-4EAA25?style=for-the-badge&logo=gnubash&logoColor=white)](https://www.gnu.org/software/bash/)
[![NGINX](https://img.shields.io/badge/NGINX-009639?style=for-the-badge&logo=nginx&logoColor=white)](https://nginx.org/)
[![GitLab](https://img.shields.io/badge/GitLab-FC6D26?style=for-the-badge&logo=gitlab&logoColor=white)](https://about.gitlab.com/)
[![Keycloak](https://img.shields.io/badge/Keycloak-4D4D4D?style=for-the-badge&logo=keycloak&logoColor=white)](https://www.keycloak.org/)
[![OpenID Connect](https://img.shields.io/badge/OpenID%20Connect-F78C40?style=for-the-badge&logo=openid&logoColor=white)](https://openid.net/connect/)
[![GitLab CI/CD](https://img.shields.io/badge/GitLab%20CI%2FCD-FC6D26?style=for-the-badge&logo=gitlab&logoColor=white)](https://docs.gitlab.com/ee/ci/)
[![k3s](https://img.shields.io/badge/k3s-FFC61C?style=for-the-badge&logo=k3s&logoColor=black)](https://k3s.io/)
[![Prometheus](https://img.shields.io/badge/Prometheus-E6522C?style=for-the-badge&logo=prometheus&logoColor=white)](https://prometheus.io/)
[![Grafana](https://img.shields.io/badge/Grafana-F46800?style=for-the-badge&logo=grafana&logoColor=white)](https://grafana.com/)
