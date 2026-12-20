# Product sales agents

Two Agent Script bundles that recommend and price a configuration of a catalog product in chat, share the price, and take the
order. They sell **whatever product their `productCode` variable names** (default `MBP-PROLED-XDR`); nothing in them knows a
product. They call the Apex actions in `unpackaged/post_configurator`, which use the Revenue Cloud APIs, so prices and orders
match the community page (design: `docs/features/macbook-pro-configurator-and-agent.md`).

| Bundle | Agent type | Audience |
|---|---|---|
| `RLM_Product_Advisor` | `AgentforceEmployeeAgent` | Sales colleagues quoting and ordering for a customer |
| `RLM_Product_Concierge` | `AgentforceServiceAgent` | Customers on the community site |

The two files are the same flow with a different persona, welcome message and agent type. The Concierge has a placeholder
`default_agent_user` (`RUN-AS-AGENT-USERNAME`); set it before publishing.

**Actions:** `DescribeProduct` (what can be chosen, read from the catalog), `PriceProduct` (price or recommend),
`HoldQuote`, `SaveCustomer`, `PlaceOrder` (the order, in separate steps because Apex cannot call an API after writing records).
The agent learns the choices from `DescribeProduct`, so a new catalog needs no change to the agent.

## Status

- Both bundles pass `sf agent validate authoring-bundle` on the dev org; the Advisor's source is deployed there as a draft.
- **Not published, activated or tried in conversation.** The dev org refused `sf agent publish` (Agent API 404). Run the
  steps below in an org with Agentforce enabled, then hold a real conversation: price, recommend, change a choice after
  holding, order, repeat an order, and a product other than the MacBook.

## Set up

1. Deploy `unpackaged/post_mbp_configurator_auth`, `unpackaged/post_configurator` and the product's profile (for the MacBook,
   `unpackaged/post_mbp_configurator`).
2. Publish a bundle. `sf agent publish` looks for the bundle in the project's default package directory, so stage it the way
   `tasks/rlm_publish_agents.py` does (a temporary project with `force-app/main/default/aiAuthoringBundles/<Name>`), or run
   `cci task run publish_agents -o bundles_path unpackaged/post_agent_product_sales/aiAuthoringBundles` (this publishes both; fix
   the Concierge's agent user first). Then `sf agent activate --api-name <Name>`.
3. Employee agent: assign `RLM_Configurator` and `RLM_MbpRcaApiAccess` to the sales users and give them access to the agent.
4. Customer agent: create an Einstein Agent User, assign it `RLM_Configurator` and `RLM_MbpRcaApiAccess`, put its username in
   `default_agent_user`, then add the agent to a Messaging for Web deployment and embed that on the site. Embedding on a
   public site is a guest-access decision: read decision 4 in the design doc first.
5. To sell another product, change the `productCode` variable's default (or set it per channel).

## Rules the agents follow

- Quote only what `PriceProduct` returns; say what was adjusted when a combination is not possible.
- The cart Id, cart token and product code are internal and never shown.
- Order only after the customer's details were read back and a final yes. `SaveCustomer` and `PlaceOrder` are separate steps.
- Anything beyond the product's configuration, price and order (other products, discounts, delivery, payment) is declined.

## Regenerating

The bundles are the same text apart from audience; edit both `.agent` files when you change a shared rule.
