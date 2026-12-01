# Client Keycloak `atelie-observability` (Grafana OIDC)

> Esta integração só será aplicada quando os demais serviços (Keycloak do
> repositório Atelie-Digital) forem conectados. Em dev isolado, o Grafana usa
> login básico (`GRAFANA_OIDC_ENABLED=false`).

## 1. Criar o client (realm `atelie`)

1. Admin Console -> realm `atelie` -> Clients -> Create client.
2. Client type `OpenID Connect`, Client ID `atelie-observability`.
3. Capability config: Client authentication **ON** (confidencial); Standard flow **ON**; demais fluxos OFF.
4. Valid redirect URIs:
   - `https://<GRAFANA_HOST>/login/generic_oauth`
   - `http://localhost:3000/login/generic_oauth` (apenas dev)
5. Valid post logout redirect URIs: `https://<GRAFANA_HOST>/login` e `http://localhost:3000/login` (dev).
6. Web origins: `https://<GRAFANA_HOST>` e `http://localhost:3000` (dev).
7. Advanced -> Proof Key for Code Exchange Code Challenge Method: `S256` (o Grafana usa PKCE).
8. Credentials -> copie o Client secret para `GRAFANA_OIDC_CLIENT_SECRET`.

## 2. Mapper de realm roles no token

Client scopes -> `atelie-observability-dedicated` -> Add mapper -> By configuration -> `User Realm Role`:

- Name `realm roles`; Token Claim Name `realm_access.roles`; Claim JSON type `String`; Multivalued ON;
- Add to ID token ON, Add to access token ON, Add to userinfo ON (o Grafana lê o userinfo).

## 3. Snippet para `realm-atelie-dev.json` / `realm-atelie-prod.json`

Incluir em `clients` (repositório Atelie-Digital). Sem segredo real: em prod injete o secret por variável.

```json
{
  "clientId": "atelie-observability",
  "name": "Atelie Observability (Grafana)",
  "enabled": true,
  "protocol": "openid-connect",
  "publicClient": false,
  "secret": "${GRAFANA_OIDC_CLIENT_SECRET}",
  "standardFlowEnabled": true,
  "implicitFlowEnabled": false,
  "directAccessGrantsEnabled": false,
  "serviceAccountsEnabled": false,
  "redirectUris": [
    "https://<GRAFANA_HOST>/login/generic_oauth",
    "http://localhost:3000/login/generic_oauth"
  ],
  "webOrigins": ["https://<GRAFANA_HOST>", "http://localhost:3000"],
  "attributes": {
    "pkce.code.challenge.method": "S256",
    "post.logout.redirect.uris": "https://<GRAFANA_HOST>/login##http://localhost:3000/login"
  },
  "protocolMappers": [
    {
      "name": "realm roles",
      "protocol": "openid-connect",
      "protocolMapper": "oidc-usermodel-realm-role-mapper",
      "config": {
        "claim.name": "realm_access.roles",
        "jsonType.label": "String",
        "multivalued": "true",
        "id.token.claim": "true",
        "access.token.claim": "true",
        "userinfo.token.claim": "true"
      }
    }
  ]
}
```

Remova os redirects `localhost` do realm de prod.

## 4. Variáveis `.env`

```
GRAFANA_OIDC_ENABLED=true
GRAFANA_OIDC_CLIENT_ID=atelie-observability
GRAFANA_OIDC_CLIENT_SECRET=<secret do client>
GRAFANA_ROOT_URL=https://<GRAFANA_HOST>
KEYCLOAK_PUBLIC_URL=https://<KEYCLOAK_HOST>   # acessada pelo navegador
KEYCLOAK_URL=http://keycloak:8080             # rede Docker (o Keycloak precisa estar na rede atelie-observability-net)
KEYCLOAK_REALM=atelie
```

Em prod, ainda: `GF_SECURITY_COOKIE_SECURE=true`, `GF_SECURITY_STRICT_TRANSPORT_SECURITY=true`, `GF_AUTH_DISABLE_LOGIN_FORM=true` e, se desejado, `GF_AUTH_BASIC_ENABLED=false`.

## 5. Como testar

1. Usuário **com** a role realm `ADMIN`: acessar `GRAFANA_ROOT_URL`, clicar em "Sign in with Keycloak"; deve entrar como Admin.
2. Usuário **sem** `ADMIN`: o login deve ser negado (`role_attribute_strict = true`), sem criar usuário no Grafana.
3. Logout no Grafana deve encerrar a sessão no Keycloak e voltar a `/login`.
4. Diagnóstico: `docker compose logs grafana | grep -i oauth`; confira o claim `realm_access.roles` em Clients -> Client scopes -> Evaluate.
