# post_mbp_configurator

The MacBook Pro PROLED XDR configurator: Apex service, page controller, AI agent action, the
`rlmMbpConfigurator` LWC and the permission set. Design, decisions and the AI agent plan are in
[docs/features/macbook-pro-configurator-and-agent.md](../../docs/features/macbook-pro-configurator-and-agent.md).

| Path | What |
|---|---|
| `classes/RLM_MbpConfigService` | Rules and pricing. The only place a rule or price is decided. |
| `classes/RLM_MbpConfigRules` | **Generated** by `scripts/mbp/build_configurator_rules.py`. Do not edit. |
| `classes/RLM_MbpConfiguratorController` | `@AuraEnabled` wrapper for the LWC. |
| `classes/RLM_AI_MbpConfiguratorAction` | `@InvocableMethod` for agents. |
| `classes/RLM_MbpCheckoutService` | Contact in; Account, Contact and Draft Order out; thank-you lookup. Runs `without sharing`; read its header. |
| `classes/RLM_MbpCheckoutController`, `RLM_MbpOrderEmail` | `@AuraEnabled` wrapper; the confirmation email. |
| `objects/Order/fields` | `Confirmation_Token__c`, `Checkout_Details__c`. |
| `lwc/rlmMbpConfigurator` | The page component (app, home and Experience Cloud pages), including the checkout form. |
| `lwc/rlmMbpThankYou` | The confirmation page component. |
| `permissionsets/RLM_MbpConfigurator` | Class access. No object access. |
| `permissionsets/RLM_MbpOrderAdmin` | Read the two order fields (staff). |

The site that hosts the page is in `unpackaged/post_mbp_configurator_site/`.

Needs the `mbp-pcm` and `mbp-pricing` data loaded: the service reads the base price and attribute
adjustments from the org and refuses to answer without them.

```bash
# deploy objects/ first: the classes reference its fields
sf project deploy start -o <alias> -d unpackaged/post_mbp_configurator/objects
sf project deploy start -o <alias> -d unpackaged/post_mbp_configurator --test-level RunSpecifiedTests -t RLM_MbpConfigServiceTest -t RLM_MbpCheckoutServiceTest
node node_modules/.bin/sfdx-lwc-jest -- unpackaged/post_mbp_configurator
python scripts/mbp/build_configurator_rules.py --check
```
