# MacBook Pro configurator: community page now, AI agent next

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
| Permission set | `RLM_MbpConfigurator` | Class access only. |
| Site | `unpackaged/post_mbp_configurator_site/` | "MacBook Configurator" LWR site, Home page holds the component. |

### How selection behaves

Every option is always clickable. If the pick does not fit the rest of the configuration (for
example 16-inch has no 15-core chip), the service keeps what still works, changes the fewest other
choices (the customer's explicit picks outweigh defaults, the cheaper result wins a tie) and the page
says what moved. Options that would move something else are drawn dashed with "Also changes other
options". No dead ends, no silent changes.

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
3. **The site is members only.** Anonymous visitors are sent to login. Opening it to guests needs a
   guest-profile class grant and a security review; that is a product decision, not a default.
4. **"Select" creates nothing.** It fires a `configurationselected` event with the selection, total and
   currency and shows a confirmation. Turning it into a quote or order is the next step, below.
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
| Site | Created, published, Live; anonymous request redirects to login |
| **Not checked** | The page has not been opened in a browser; no logged-in site user was tried; the agent action has not been run by an agent; the dev org's currency vs the USD-authored prices; multi-currency price lookup |

## Setting it up in another org

1. Load `mbp-pcm` and `mbp-pricing` (flow `prepare_macbook_pro_demo`).
2. Deploy `unpackaged/post_mbp_configurator` (classes, LWC, permission set).
3. Create the site: `sf community create -n "MacBook Configurator" -t "Build Your Own (LWR)" -p mbpconfigurator`.
4. Deploy `unpackaged/post_mbp_configurator_site` (swap the Network's placeholder sender email for the
   org's own first; do not commit the real one), publish with `sf community publish`, and set the
   Network `Live`.
5. Assign `RLM_MbpConfigurator` to site users, and add their profile to the Network members.

Steps 2 to 5 are not wired into a CCI flow yet.

## Regenerating

`python scripts/mbp/build_configurator_rules.py` after the capture changes; `--check` is the drift test.
