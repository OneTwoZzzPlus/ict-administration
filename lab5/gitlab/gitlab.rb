external_url 'http://gitlab.local:8929'

puma['worker_processes'] = 0
sidekiq['concurrency'] = 10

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
      issuer: 'http://keycloak.local:8080/realms/lab',
      discovery: false,
      uid_field: 'preferred_username',
      pkce: true,
      client_options: {
        identifier: 'gitlab',
        secret: ENV['GITLAB_OIDC_SECRET'],
        redirect_uri: 'http://gitlab.local:8929/users/auth/openid_connect/callback',
        scheme: 'http',
        host: 'keycloak.local',
        port: 8080,
        authorization_endpoint: 'http://keycloak.local:8080/realms/lab/protocol/openid-connect/auth',
        token_endpoint: 'http://keycloak.local:8080/realms/lab/protocol/openid-connect/token',
        userinfo_endpoint: 'http://keycloak.local:8080/realms/lab/protocol/openid-connect/userinfo',
        jwks_uri: 'http://keycloak.local:8080/realms/lab/protocol/openid-connect/certs'
      }
    }
  }
]