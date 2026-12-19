# post_mbp_configurator

The MacBook Pro PROLED XDR configurator, served by the **Revenue Cloud APIs**: an Apex service layer, the page
controllers, the AI agent action, the `rlmMbpConfigurator` and `rlmMbpThankYou` LWCs and the permission set.
Design, decisions and the AI agent plan: [docs/features/macbook-pro-configurator-and-agent.md](../../docs/features/macbook-pro-configurator-and-agent.md).

Nothing here decides a rule or a price. Products and attributes come from **Product Discovery**; what combinations
work and what they cost come from **Place Sales Transaction** (constraint model + pricing procedure) on a real draft
quote; greyed-out options come from the **Configurator** API; the order comes from the standard
**createOrdersFromQuote** action.

| Path | What |
|---|---|
| `classes/RLM_MbpRcaClient` | The only door to the Revenue Cloud APIs: `callout:RLM_RcaApi` (Named Credential, see `post_mbp_configurator_auth`). |
| `classes/RLM_MbpConfigService` | Discovery to a UI model; Place PATCH to apply a choice; saved cart to a priced result. Used by the page and the agent. |
| `classes/RLM_MbpCartStore` | `without sharing`, narrow: opens a cart quote only with its Id **and** secret token; reads, never writes. |
| `classes/RLM_MbpConfiguratorController` | `@AuraEnabled` wrapper for the LWC. |
| `classes/RLM_AI_MbpConfiguratorAction` | `@InvocableMethod` for agents. |
| `classes/RLM_MbpCheckoutService` | Contact in; Account, Contact on the cart quote; order from the quote; thank-you lookup. `without sharing`: read its header. |
| `classes/RLM_MbpCheckoutController`, `RLM_MbpOrderEmail` | `@AuraEnabled` wrapper; the confirmation email. |
| `classes/RLM_MbpRcaTestSupport` | Test-only: canned Revenue Cloud responses (shaped from live answers) and a request recorder. |
| `lwc/rlmMbpConfigurator`, `lwc/rlmMbpThankYou` | The page and confirmation components. |
| `permissionsets/RLM_MbpConfigurator` | Class access. No object access. |

The site that hosts the page is in `unpackaged/post_mbp_configurator_site/`; the credential in
`unpackaged/post_mbp_configurator_auth/` (**read its README: it needs a one-time manual step**).

## Needs

1. `mbp-pcm` and `mbp-pricing` data loaded, and the MacBook Pro constraint model active (`mbp-constraints`).
2. `deploy_post_constraints` and `apply_context_constraint_engine_node_status` run, and the constraint-status mapping on the
   **active** sales transaction context (here `RevSalesTransactionContext` as well as `RLM_SalesTransactionContext`).
3. Product Discovery settings consistent: the browse context must be the one the discovery procedures are bound to
   (`BrowseProductsCtxDefinition` for `Product Discovery Pricing Procedure` / `Product Qualification`). A mismatch makes every
   Product Discovery, Configurator and Place-with-rules call fail with a generic "internal server error".
4. An Account named `MBP Web Carts` (holds the draft cart quotes until checkout).
5. The credential from `post_mbp_configurator_auth`.

```bash
sf project deploy start -o <alias> -d unpackaged/post_mbp_configurator --test-level RunSpecifiedTests \
  -t RLM_MbpConfigServiceTest -t RLM_MbpCheckoutServiceTest -t RLM_MbpCartStoreTest
node node_modules/.bin/sfdx-lwc-jest -- unpackaged/post_mbp_configurator
```
