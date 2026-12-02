external_url 'https://gitlab.local'
nginx['listen_port'] = 80
nginx['listen_https'] = false

registry_external_url 'https://registry.gitlab.local'
registry_nginx['listen_port'] = 5050
registry_nginx['listen_https'] = false
registry_nginx['proxy_set_headers'] = {
  'X-Forwarded-Proto' => 'https',
  'X-Forwarded-Ssl'   => 'on'
}

puma['worker_processes'] = 0
sidekiq['concurrency'] = 10

gitlab_rails['initial_root_password'] = ENV['GITLAB_ROOT_PASSWORD']

gitlab_rails['gitlab_shell_ssh_port'] = 2222

gitlab_rails['omniauth_enabled'] = true
gitlab_rails['omniauth_allow_single_sign_on'] = ['openid_connect']
gitlab_rails['omniauth_block_auto_created_users'] = false

gitlab_rails['omniauth_providers'] = [
  {
    name: 'openid_connect',
    label: 'Keycloak',
    args: {
      name: 'openid_connect',
      scope: ['openid', 'profile', 'email'],
      response_type: 'code',
      issuer: 'https://keycloak.local/realms/lab',
      discovery: false,
      uid_field: 'preferred_username',
      pkce: true,
      client_options: {
        identifier: 'gitlab',
        secret: ENV['GITLAB_OIDC_SECRET'],
        redirect_uri: 'https://gitlab.local/users/auth/openid_connect/callback',
        scheme: 'https',
        host: 'keycloak.local',
        port: 443,
        authorization_endpoint: 'https://keycloak.local/realms/lab/protocol/openid-connect/auth',
        token_endpoint: 'https://keycloak.local/realms/lab/protocol/openid-connect/token',
        userinfo_endpoint: 'https://keycloak.local/realms/lab/protocol/openid-connect/userinfo',
        jwks_uri: 'https://keycloak.local/realms/lab/protocol/openid-connect/certs'
      }
    }
  }
]

gitlab_rails['monitoring_whitelist'] = ['127.0.0.0/8', '172.30.0.0/24']

gitlab_workhorse['prometheus_listen_addr'] = "0.0.0.0:9229"
gitlab_exporter['enable'] = true
gitlab_exporter['listen_address'] = '0.0.0.0'
gitlab_exporter['listen_port'] = '9168'