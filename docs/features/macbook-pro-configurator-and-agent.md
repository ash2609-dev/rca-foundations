# MacBook Pro configurator: community page, checkout, AI agent next

One rules-and-pricing service, two front ends. The community page (built) and the AI agent
(planned, the action is built) both call `RLM_MbpConfigService`, so a price or a rule is
decided once and the agent can never quote something the page would refuse.

```
 Customer on the site                         Customer in chat (next task)
          |                                              |
  rlmMbpConfigurator (LWC)                   Agentforce service agent (Agent Script)
          |                                              |
 RLM_MbpConfiguratorController            RLM_AI_MbpConfiguratorAction (@InvocableMethod)
          \                                             /
           +------------ RLM_MbpConfigService ---------+
                |                                   |
   RLM_MbpConfigRules (generated)        price list read from the org
   attributes, defaults, 48 valid        base price (price book entry) +
   combinations, power adapter           attribute-based adjustments
        ^                                            ^
 apple-macbook-pro-capture.json            mbp-pricing SFDMU plan
 (also builds the CML constraint model)    (loaded into the org)
```

## What is built

| Piece | Where | Notes |
|---|---|---|
| Rules generator | `scripts/mbp/build_configurator_rules.py` | Writes `RLM_MbpConfigRules.cls` from the same capture that builds the CML model. `--check` fails on drift. |
| Service | `unpackaged/post_mbp_configurator/classes/RLM_MbpConfigService.cls` | `evaluate`, `choose`, `recommend`, `getModel`. No UI, no Ids. |
| Page controller | `RLM_MbpConfiguratorController` | Thin `@AuraEnabled` wrapper; wraps errors for the UI. |
| Agent action | `RLM_AI_MbpConfiguratorAction` | `Configure MacBook Pro PROLED XDR`: price mode and recommend mode. Text and numbers out, no record Ids. |
| LWC | `lwc/rlmMbpConfigurator` | Three steps (Display, Performance, Memory and storage), live price, preview, presets, share link. Targets app, home and Experience Cloud pages. |
| Checkout | `RLM_MbpCheckoutService`, `RLM_MbpCheckoutController`, `RLM_MbpOrderEmail` | Contact details in; Account, Contact and Draft Order out; confirmation email; thank-you lookup. See "Checkout" below. |
| Thank-you page | `lwc/rlmMbpThankYou`, site page `/thank-you` | Order number, configuration, contact details. Found by a random token, never by order number. |
| Order fields | `Order.Confirmation_Token__c`, `Order.Checkout_Details__c` | Token (unique) and the JSON of what the customer saw and submitted. |
| Permission sets | `RLM_MbpConfigurator`, `RLM_MbpOrderAdmin` | Class access only; and read access to the two order fields for staff. |
| Site | `unpackaged/post_mbp_configurator_site/` | "MacBook Configurator" LWR site, Home page holds the component. |

### How selection behaves

Every option is always clickable. If the pick does not fit the rest of the configuration (for
example 16-inch has no 15-core chip), the service keeps what still works, changes the fewest other
choices (the customer's explicit picks outweigh defaults, the cheaper result wins a tie) and the page
says what moved. Options that would move something else are drawn dashed with "Also changes other
options". No dead ends, no silent changes.

### Checkout

After "Select this MacBook Pro" the customer enters first name, last name and email (phone and company
optional) and places the order. The service then, in one transaction:

1. validates the contact on the server and refuses an invalid configuration (it re-prices from the service;
   the browser's total is never used);
2. reuses a Contact with the same email, or creates an Account (the company, else the person's name) and a
   Contact. An existing Contact is never changed from site input, and the standard duplicate rules do not
   block a second person from the same company;
3. creates a **Draft** Order with flat lines: the bundle at its base price, one line per price premium, and
   the power adapter, then checks the saved total equals the configured price (and rolls everything back if
   not);
4. emails the confirmation with the order number and a link to the thank-you page. A mail failure never
   undoes the order; the thank-you page says whether the email went out.

The thank-you page opens from `/thank-you?t=<128-bit token>`. It shows what was *submitted*, kept on the
order, not a stored contact record, so knowing someone's email does not reveal their stored details.

Guards: a hidden form field, and at most 5 orders per email address per hour. There is **no CAPTCHA**:
add one before this faces the open internet.

**What the order is not.** It is a Draft with flat lines, not a configured bundle placed through the Place
Sales Transaction API (still blocked, below) and not activated, so no fulfilment, billing or assets follow.
Direct inserts work in this org (`OrderItem.ListPrice` must equal the price book entry's price, so the
configured price goes in `UnitPrice`).

### Prices

Read from the org: the Standard Price Book entry for `MBP-PROLED-XDR` plus the attribute-based
adjustments of the seven `MBP-PRC-*` components (the `mbp-pricing` plan). The service refuses to answer
when it finds a base price but no adjustments, rather than quote every option as "Included".

## Decisions worth knowing

1. **The page does not call the Product Configurator API yet.** The runtime configurator needs a
   context mapping that this org does not have: placing an order earlier failed with
   `ConstraintEngineNodeStatus ... not mapped to the active context definition`. The service therefore
   enforces the same rules from the generated capture. They are generated from one source, and `tests/test_mbp_model.py` checks that they accept exactly the
   48 combinations the CML evaluator accepts, out of all 640. They are still a copy of the CML rules, not the engine itself.
   When the context mapping is fixed, the service can delegate `evaluate` to the Configurator API and
   the page and the agent will not change.
2. **The price list is read in system mode.** For external users the adjustment rules and schedules
   are Private (`EntityDefinition.ExternalSharingModel`), so a user-mode read returned base price with
   no premiums. `PriceReader` is a small `without sharing` inner class, fixed to this product's SKUs,
   returning prices only. Everything else in the service is `with sharing`.
3. **Checkout needs guests, which is a deliberate opening of the site.** Taking an order from someone with
   no account means anonymous visitors reach the Apex entry points. The checked-in site metadata has public
   access on (`AUTHENTICATED_WITH_PUBLIC_ACCESS`, Home and Thank You pages `Public`) and the guest profile has
   class access to the two controllers only. `RLM_MbpCheckoutService` runs `without sharing` so it can write
   for a guest; its limits are in the class header. Deploying this was held back for approval (below).
4. **Field-level security still applies in system mode here.** In this org a custom Order field was invisible
   to Apex until the running user had field access, even in `without sharing` code. So the guest profile may
   also need read and edit on the two Order fields; confirm by testing as a guest before relying on it.
5. **Currency.** The org's default currency is EUR and the prices were authored as illustrative USD
   figures; the single-currency org shows them in EUR. Prices are illustrative either way.

## Plan: the AI agent

**Goal:** a customer chats with an agent on the same site, describes needs, and gets a price and a
configuration that matches the page.

| Step | What | Notes |
|---|---|---|
| 1. Done | Action `RLM_AI_MbpConfiguratorAction` | `mode=price` prices exactly what was given and reports repairs; `mode=recommend` finds the cheapest (or highest-performance) configuration meeting `minMemoryGb`, `minStorageTb`, `maxBudget`. Returns `configurationJson` for a link. |
| 2. Wrap | Autolaunched flow `RLM_AI_Configure_MacBook_Pro` around the invocable | Matches the repo's pattern in `unpackaged/post_agents` (flows back agent actions; Id outputs flagged not used by the planner). |
| 3. Agent | Agent Script bundle `RLM_MacBook_Advisor` | One subagent: gather needs, call the action, explain trade-offs, never invent a price. Instructions: only quote what the action returns; relay `adjustments` when a request had to change. |
| 4. Link | Return a page link | `.../mbpconfigurator/?chip=M5%20Max&unified_memory=64GB&...` built from `configurationJson`. The page already opens on any configuration named in the query string. |
| 5. Channel | Embed the agent on the LWR site | Agentforce service agent through Messaging for web (Embedded Service). Needs a messaging channel and the agent user holding `RLM_MbpConfigurator`. |
| 6. Close the loop | Quote or order | Place Sales Transaction (`/connect/rev/sales-transaction/actions/place`) from the `configurationselected` event and, for the agent, a second action. Blocked on the context mapping noted above. |

The agent is a service agent (customers), not an employee agent like the ones in `post_agents`.
Needs one decision from you: customer-facing on the site, or an internal sales assistant first. The
action serves both.

## Verification status

| Checked | Result |
|---|---|
| Apex tests (`RLM_MbpConfigServiceTest`) | 13 of 13 pass in the dev org |
| Jest (`rlmMbpConfigurator`) | 10 of 10 pass; ESLint clean |
| Service against live org data | Base 2000, all 14 premiums read, repair behaves (M5 Max + 64GB resolves to 18-core, 40-core, 2TB) |
| Checkout Apex (`RLM_MbpCheckoutServiceTest`) | 9 tests, all pass (22 with the config tests) |
| Jest | 19 of 19 pass (configurator, checkout form, thank-you); ESLint and Prettier clean |
| Live checkout, rolled back | Real products and prices: order `00000123`, 9 lines summing to 4,950 = the configured price, Draft, account and contact created, thank-you lookup returned the submitted details, email queued. Rolled back, so nothing remains and no email left the org |
| Site | Created, published, Live; anonymous request redirected to login (before the public-access change) |
| **Not checked** | The pages have not been opened in a browser; the public-access site change is **not deployed**; no real email was delivered, so the sender, spam placement and the link in the email are untested (the link is built from `Site.getBaseSecureUrl()`, which only works in a site request); no guest request has been made, so guest field access to the two Order fields is unconfirmed; the agent action has not been run by an agent; currency (EUR) vs the USD-authored prices; multi-currency |

## Setting it up in another org

1. Load `mbp-pcm` and `mbp-pricing` (flow `prepare_macbook_pro_demo`).
2. Deploy `unpackaged/post_mbp_configurator` (classes, LWC, permission set).
3. Create the site: `sf community create -n "MacBook Configurator" -t "Build Your Own (LWR)" -p mbpconfigurator`.
4. Deploy `unpackaged/post_mbp_configurator_site` (swap the Network's placeholder sender email for the
   org's own first; do not commit the real one), publish with `sf community publish`, and set the
   Network `Live`. This opens the site to guests; read decision 3 first.
5. Assign `RLM_MbpOrderAdmin` to staff who should see the checkout fields on an Order.
6. Set a verified organization-wide email address if the confirmation should come from a named sender.

Steps 2 to 5 are not wired into a CCI flow yet.

## Regenerating

`python scripts/mbp/build_configurator_rules.py` after the capture changes; `--check` is the drift test.
