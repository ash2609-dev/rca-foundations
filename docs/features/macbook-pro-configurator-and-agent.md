# MacBook Pro configurator: community page, checkout and AI agent, on the Revenue Cloud APIs

The page and the AI agent show **what Revenue Cloud says**: products and attributes from Product Discovery, valid
combinations and prices from the constraint model and pricing procedure, the order from the platform's own
quote-to-order action. Our code is a thin Apex layer that calls those APIs and shapes the answers for a UI or an
agent. It contains no rule and no price.

> History: the first version enforced rules and prices in a custom Apex engine generated from the same capture as the
> constraint model. It was replaced because the UI must be served by Revenue Cloud, not by a parallel implementation
> that has to be kept in step with it.

```
 Customer on the site                         Customer in chat
          |                                              |
  rlmMbpConfigurator (LWC)                   Agentforce service agent
          |                                              |
 RLM_MbpConfiguratorController            RLM_AI_MbpConfiguratorAction (@InvocableMethod)
          \                                             /
           +------------ RLM_MbpConfigService ---------+
                              |
                       RLM_MbpRcaClient  --- Named Credential RLM_RcaApi (client credentials, integration user)
                              |
   +--------------------------+-----------------------------------------------+
   | Product Discovery        | Place Sales Transaction        | Configurator  | createOrdersFromQuote
   | POST /connect/cpq/       | POST /connect/rev/sales-       | POST /connect/| POST /actions/standard/
   |   products/{id}          |   transaction/actions/place    |   cpq/config- |   createOrdersFromQuote
   | what to show             | create cart, apply a choice    |   urator/...  | the order
   |                          | (constraint model + pricing)   | greyed options|
   +--------------------------+-----------------------------------------------+
```

## How a visit works

1. **First paint.** Product Discovery returns the MacBook Pro with its attribute categories, attributes, labels, picklist
   values, defaults and order. A draft **cart quote** is created with Place Sales Transaction
   (`configurationMethod: Force`, `pricingPref: System`): the bundle expands with its default configuration and is
   priced. The page shows what Revenue Cloud saved on that quote.
2. **A choice.** One Place Sales Transaction PATCH sets the attribute on the root line. The platform runs the constraint
   model (a chip change moves memory, storage, cores and the power adapter) and the pricing procedure (the attribute-based
   premium lines). The page reads the saved lines back and says what else moved. The Configurator API's `uiTreatments`
   mark options the model hides for the current choices.
3. **Prices.** The total is the root line plus the component lines Revenue Cloud priced. Only the *selected* option shows a
   price: Revenue Cloud prices a configuration, not an option, and the page does not guess what an unselected option would
   cost.
4. **Checkout.** `prepareCustomer` finds or creates the Account and Contact and attaches them to the cart quote (records
   only). `placeOrder` asks Revenue Cloud for the order (`createOrdersFromQuote`), checks the order total equals the priced
   cart, sends the confirmation email and stores what was submitted on the quote. Two steps because Apex cannot call an API
   after writing records in the same request.
5. **Thank-you page.** Found by the 128-bit token only, shows what was submitted plus the order number.

The cart quote's `Name` is `MBP web cart <token>`. A cart is opened only with its Id **and** that secret (`RLM_MbpCartStore`),
so a guessed Id opens nothing.

## Decisions worth knowing

1. **Named Credential, client credentials, integration user.** The APIs are this org's own REST resources; an anonymous
   visitor has no API session, so the credential is the identity. Consequence: whatever the integration user can do, the
   page's Apex can do for an anonymous visitor. Keep that user narrow (`post_mbp_configurator_auth/README.md`).
2. **The guest sees no records.** The Apex that touches records (`RLM_MbpCartStore`, `RLM_MbpCheckoutService`) is `without
   sharing` and narrow: token-gated, read-only for carts, nothing returned beyond what was submitted.
3. **No CAPTCHA.** A hidden form field and a per-email hourly limit blunt the obvious abuse; a public site should add a
   CAPTCHA before real use.
4. **Public access is not deployed from here.** The site metadata that opens the site to guests is in
   `post_mbp_configurator_site/` and was not deployed in this work; it needs the owner's explicit approval.
5. **Abandoned carts.** Every first paint creates a draft quote. Agent pricing removes its carts at the end of the request;
   page carts stay until checkout. Purge old `MBP web cart …` quotes on a schedule before real traffic.
6. **Price formatting.** Currency comes from the running user's default currency; revisit for multi-currency.

## What the org needed (found live, not in the docs)

All Revenue Cloud runtime calls failed with a generic "internal server error" until three configuration problems were fixed in
the dev org. A rebuilt org should not have them, but an org that was not built by this repo's flows can:

| Symptom | Cause | Fix |
|---|---|---|
| Every Product Discovery, Configurator and Place-with-rules call: internal server error | Product Discovery setting `prodDiscBrowseContextDefOrgValue` pointed at `RLM_SalesTransactionContext`, but the org's discovery procedures are bound to `BrowseProductsCtxDefinition` | Set the browse context to the one the procedures use |
| "ConstraintEngineNodeStatus … hasn't been mapped to the active context definition" | The mapping was applied to `RLM_SalesTransactionContext`; the active transaction context is `RevSalesTransactionContext` | `apply_context_constraint_engine_node_status -o developer_name RevSalesTransactionContext` (after `deploy_post_constraints`) |
| Repo's `RLM_ProductDiscovery*` procedures fail to deploy | They expect a repo-built discovery context (`CurrencyIsoCode`, `CategoryId` variables) | Not used: the org's own procedures work |

Other measured facts: stateless `set-instance` and `save-instance` return `FUNCTIONALITY_NOT_ENABLED [IHeadlessConfiguratorFamily]` in this org,
so the Configurator cannot persist a session; a Place Sales Transaction PATCH on the saved quote does, and runs the same rules and
pricing. `GrandTotal` on the quote can read 2,000 straight after a change; the page sums the lines instead.

## Plan: the AI agent

Unchanged in shape; the action now calls the same API-backed service as the page.

| Step | What | Notes |
|---|---|---|
| 1. Done | Action `RLM_AI_MbpConfiguratorAction` | `mode=price` prices what was given and reports what Revenue Cloud changed; `mode=recommend` picks the smallest memory/storage meeting the minimums (or the top chip for `performance`) and returns nothing when the budget is exceeded. Carts it creates are removed at the end of the request. |
| 2. Wrap | Autolaunched flow around the invocable | Matches the repo's pattern in `unpackaged/post_agents`. |
| 3. Agent | Agent Script bundle (for example `RLM_MacBook_Advisor`) | Quote only what the action returns; relay `adjustments`. |
| 4. Link | Page link from `configurationJson` | The page opens on any configuration in the query string. |
| 5. Channel | Embed on the LWR site | Messaging for web; the agent user needs `RLM_MbpConfigurator` and `RLM_MbpRcaApiAccess`. |

Each request costs a handful of API calls (discovery, create, one PATCH per stated value, a read). `recommend` does not search:
it states needs and lets the constraint model resolve them.

## Verification status

| Checked | Result |
|---|---|
| Revenue Cloud APIs, live, from a REST client | Priced Product Discovery returns the product at 2,000; Place with `Force` builds the 8-component bundle; one attribute PATCH (GPU 40-core) moved Chip, Memory, Storage, CPU and the adapter and priced the premiums (600+600+200+200+400); `createOrdersFromQuote` returned the order synchronously with total 4,000 = base + premiums |
| Apex (`RLM_MbpConfigServiceTest`, `RLM_MbpCheckoutServiceTest`, `RLM_MbpCartStoreTest`) | 29 of 29 pass in the dev org; every class at least 79% (gate 75%). Responses are canned in `RLM_MbpRcaTestSupport`, shaped from the live answers above |
| `RLM_MbpCartStore.root()` and `read()` against live data | Returns the real product, price book entry and cart account; reads the live cart quote with the attribute names the service maps on |
| Jest | 19 of 19; ESLint and Prettier clean |
| Python (`tests/test_mbp_model.py`) | 28 of 28 (the two tests of the retired rules engine were removed with it) |
| Apex to API, live (anonymous Apex as the integration identity) | `getModel` built a cart and priced 2,000; choosing GPU 40-core moved Chip, CPU, Memory, Storage and the adapter (total 4,000); `evaluate` for M5 Max + 64GB priced 4,400, valid; `prepareCustomer` then `placeOrder` created order 00000125 from the quote with total 4,400 and nine lines, email queued, thank-you lookup returned it. Test records deleted |
| **Not checked** | The pages were never opened in a browser; a guest (site) request has not been made, so the guest profile's credential grant is untested; the public-access site change is not deployed; no guest request has been made; no real email was delivered; the agent action has not been run by an agent; multi-currency |

## Setting it up in another org

1. Load `mbp-pcm`, `mbp-pricing` and `mbp-constraints` (flow `prepare_macbook_pro_demo`); apply the constraint-status
   mapping to the active transaction context; make the Product Discovery browse context match the discovery procedures.
2. Create the Account `MBP Web Carts`.
3. Deploy `unpackaged/post_mbp_configurator_auth` after reading its README, and do its one manual step (consumer key and secret).
4. Deploy `unpackaged/post_mbp_configurator` (classes, LWC, permission set).
5. Create the site, deploy `unpackaged/post_mbp_configurator_site` (swap the Network's placeholder sender email first; do not commit
   the real one), publish, set the Network `Live`. This opens the site to guests; read decision 4.
6. Set a verified organization-wide email address if the confirmation should come from a named sender.

Steps 2 to 5 are not wired into a CCI flow yet.
