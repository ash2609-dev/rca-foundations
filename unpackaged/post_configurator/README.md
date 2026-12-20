# post_configurator

A **generic product configurator**, served by the Revenue Cloud APIs: one Apex service layer, the page controllers, the AI
agent actions, the `rlmProductConfigurator` and `rlmOrderThankYou` LWCs, the permission set and the profile metadata type.
It knows no product. Point the page at any root product by its **Product Code** and it shows that product's attributes,
options and prices; the same service backs the agents. The MacBook Pro PROLED XDR is the first product on it
(`unpackaged/post_mbp_configurator`).

Design, decisions and the agents: [docs/features/macbook-pro-configurator-and-agent.md](../../docs/features/macbook-pro-configurator-and-agent.md).

Nothing here decides a rule or a price. Products and attributes come from **Product Discovery**; what combinations
work and what they cost come from **Place Sales Transaction** (constraint model + pricing procedure) on a real draft
quote; greyed-out options come from the **Configurator** API; the order comes from the standard
**createOrdersFromQuote** action.

| Path | What |
|---|---|
| `classes/RLM_CfgRcaClient` | The only door to the Revenue Cloud APIs: `callout:RLM_RcaApi` (Named Credential, see `post_mbp_configurator_auth`). |
| `classes/RLM_CfgService` | Discovery to a UI model; Place PATCH to apply a choice; saved cart to a priced result. Every method takes the product code, or reads it from the cart. |
| `classes/RLM_CfgProfile` | Reads the optional profile record: wording, presets, step hints. Neutral defaults when there is none. |
| `classes/RLM_CfgCartStore` | `without sharing`, narrow: finds the root product by code; opens a cart quote only with its Id **and** secret token; reads, never writes. |
| `classes/RLM_CfgController` | `@AuraEnabled` wrapper for the LWC. |
| `classes/RLM_AI_CfgDescribeAction`, `RLM_AI_CfgPriceAction`, `RLM_AI_CfgHoldQuoteAction`, `RLM_AI_CfgCustomerAction`, `RLM_AI_CfgPlaceOrderAction` | `@InvocableMethod`s for agents: list the choices, price or recommend, hold the cart, save the buyer, place the order. |
| `classes/RLM_CfgCheckoutService` | Contact in; Account, Contact on the cart quote; order from the quote; thank-you lookup. `without sharing`: read its header. |
| `classes/RLM_CfgCheckoutController`, `RLM_CfgOrderEmail` | `@AuraEnabled` wrapper; the confirmation email. |
| `classes/RLM_CfgRcaTestSupport` | Test-only: canned Revenue Cloud responses (shaped from live answers) and a request recorder. |
| `objects/RLM_ConfiguratorProfile__mdt` | One optional record per product. Holds words and shortcuts, never an option, rule or price. |
| `lwc/rlmProductConfigurator`, `lwc/rlmOrderThankYou` | The page and confirmation components. |
| `permissionsets/RLM_Configurator` | Class access. No object access. |

The credential is in `unpackaged/post_mbp_configurator_auth/` (**read its README: it needs a one-time manual step**).
The site that hosts the MacBook page is in `unpackaged/post_mbp_configurator_site/`.

## Adding another product (an iPhone catalog, say)

1. Build the product in Revenue Cloud as usual: a root product with picklist attributes, its constraint model and pricing,
   active in the standard price book. Check it in the quote UI first; the page shows exactly what Revenue Cloud does.
2. Create the Account that owns its carts (default name `Web Carts`; one account can serve every product).
3. Put the **Configurator** component on a page and set **Product Code** to the product's `ProductCode`.
   That is enough for a working page: the title is "Build your <product name>", with no presets or hints.
4. Optionally add a **Configurator Profile** record (`RLM_ConfiguratorProfile__mdt`, see
   `post_mbp_configurator/customMetadata` for a full example) to set: label, eyebrow, heading, summary prefix, the
   "also included" label, email sender name, cart account, attribute key prefix, step hints (JSON), presets (JSON), an
   image URL and the attribute that means "best performance" for agents.
5. For agents, set the agent's `productCode` variable (or run one agent per product). The agents learn the product's
   choices from the catalog; nothing in them names a product.

What is generic and what is not: attributes, options, order, grouping, prices, premiums, greyed-out options, components
added by the rules ("also included"), and the order flow all come from Revenue Cloud for whatever product is named. Only
**picklist** attributes the customer can change are shown; text, number or date attributes are not (the service skips them).
Presets and hints are wording that must match the catalog's own names, so a renamed option needs the profile updated.

## Needs

1. A configurable root product loaded, its constraint model active, and the standard price book entry active.
2. `deploy_post_constraints` and `apply_context_constraint_engine_node_status` run, and the constraint-status mapping on the
   **active** sales transaction context (here `RevSalesTransactionContext` as well as `RLM_SalesTransactionContext`).
3. Product Discovery settings consistent: the browse context must be the one the discovery procedures are bound to
   (`BrowseProductsCtxDefinition` for `Product Discovery Pricing Procedure` / `Product Qualification`). A mismatch makes every
   Product Discovery, Configurator and Place-with-rules call fail with a generic "internal server error".
4. An Account that owns the carts: the profile's Cart Account Name, default `Web Carts` (the MacBook profile uses `MBP Web Carts`).
5. The credential from `post_mbp_configurator_auth`.

```bash
sf project deploy start -o <alias> -d unpackaged/post_configurator --test-level RunSpecifiedTests \
  -t RLM_CfgServiceTest -t RLM_CfgCheckoutServiceTest -t RLM_CfgCartStoreTest -t RLM_AI_CfgOrderActionsTest
node node_modules/.bin/sfdx-lwc-jest -- unpackaged/post_configurator
```
