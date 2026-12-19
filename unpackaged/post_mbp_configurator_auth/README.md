# post_mbp_configurator_auth

How the configurator's Apex calls this org's own Revenue Cloud APIs (Product Discovery, Place Sales Transaction,
Configurator, createOrdersFromQuote): through the **`RLM_RcaApi` Named Credential**. The credential, not the visitor,
is the identity of the call, which is what lets an anonymous site visitor use the same APIs as a signed-in user.

| Piece | What |
|---|---|
| `externalClientApps/RLM_MbpRcaClient` (+ `extlClntApp*`) | External client app with the OAuth **client credentials** flow, scope `api`. Runs as one named integration user. |
| `externalCredentials/RLM_MbpRcaCredential` | OAuth client-credentials external credential, principal `RcaPrincipal`. |
| `namedCredentials/RLM_RcaApi` | `https://<my-domain>.my.salesforce.com`, authenticated by the external credential. |
| `permissionsets/RLM_MbpRcaApiAccess` | Lets assigned users use the principal. The site's guest profile carries the same grant. |

## Before deploying: three placeholders (kept out of git on purpose)

- `MY-DOMAIN.my.salesforce.com` in the named credential and the external credential's token URL: this org's My Domain host.
- `RUN-AS-USERNAME` in `extlClntAppOauthPolicies/…oauthPlcy`: the **integration user** the API calls run as. Use a dedicated user
  with the Revenue Cloud permission sets the quote UI needs (Place Sales Transaction, the constraint model, pricing, creating
  quotes and orders) and nothing else. Whatever this user can do, an anonymous visitor can do through the page's Apex, so keep
  it narrow. Never a system administrator.
- Never commit a real username or host here: substitute into a copy at deploy time.

## Manual steps (a secret and an approval cannot be deployed)

After the deploy, in Setup:

1. **External Client App Manager → RLM_MbpRcaClient → Settings → OAuth Settings**: copy the **Consumer Key** and **Consumer Secret**.
2. **Named Credentials → External Credentials → RLM MBP Revenue Cloud API Credential → Principals → RcaPrincipal → Edit**:
   paste them as **Client ID** and **Client Secret**.
3. **External Client App Manager → RLM_MbpRcaClient → Policies → OAuth Policies → Permitted Users**: "Admin approved users are pre-authorized", and add the run-as user's profile or a permission set they hold. Without it the token call fails with `invalid_app_access`.
4. Assign `RLM_MbpRcaApiAccess` to the users who preview the page. The site guest profile already has the grant.

The credential sends no `scope` parameter: Salesforce rejects one on client credentials (`invalid_request: scope parameter not supported`); the app's own scope (`api`) applies.

Check it with: `sf apex run` → `System.debug(RLM_MbpConfigService.getModel().total);` (expects the base price). A
`Revenue Cloud API … returned 401/403` message names the step that is missing.
