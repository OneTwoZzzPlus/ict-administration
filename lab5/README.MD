# Лаба 5 — Внутренний GitLab команды: единый вход, nginx-рубеж и раннеры

**Цель**: развернуть внутренний GitLab команды, настроить единый вход, поставить nginx рубежом, настроить CI/CD со статическими и динамическими раннерами, обеспечить мониторинг.

> [!NOTE]
> **Быстрый старт**
>
> Добавьте в `/etc/hosts` машины следующую строку:
>
> ```txt
> 127.0.0.1 keycloak.local gitlab.local registry.gitlab.local grafana.local
> ```
>
> Скопируйте и заполните `.env`:
>
> ```bash
> cp .env.example .env
> ```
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
127.0.0.1 keycloak.local gitlab.local registry.gitlab.local grafana.local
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
- У gitlab и grafana есть свои client_id и секрет, общий с Keycloak (GITLAB_OIDC_SECRET, GRAFANA_OIDC_SECRET).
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
