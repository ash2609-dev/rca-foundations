/**
 * Apex behind the rlmProductConfigurator LWC. A thin wrapper: every rule and price comes from Revenue Cloud through
 * RLM_CfgService, so the AI agent action returns the same answers as this page.
 *
 * Not cacheable: each call talks to Revenue Cloud and changes the visitor's cart quote.
 */
public with sharing class RLM_CfgController {
    @AuraEnabled
    public static RLM_CfgService.Result getModel(String productCode) {
        try {
            return RLM_CfgService.getModel(productCode);
        } catch (Exception e) {
            throw fail(e);
        } finally {
            RLM_CfgService.cleanUp();
        }
    }

    @AuraEnabled
    public static RLM_CfgService.Result evaluate(String productCode, Map<String, String> selection) {
        try {
            // The selection comes from a page link or a preset: what does not fit this product is ignored, not refused.
            return RLM_CfgService.evaluate(productCode, selection, true, false);
        } catch (Exception e) {
            throw fail(e);
        } finally {
            RLM_CfgService.cleanUp();
        }
    }

    @AuraEnabled
    public static RLM_CfgService.Result choose(String cartId, String cartToken, String key, String value) {
        try {
            return RLM_CfgService.choose(cartId, cartToken, key, value);
        } catch (Exception e) {
            throw fail(e);
        } finally {
            RLM_CfgService.cleanUp();
        }
    }

    private static AuraHandledException fail(Exception e) {
        // A ConfigException is written for the visitor; anything else is logged and replaced by a plain message.
        String message = e instanceof RLM_CfgService.ConfigException ? e.getMessage() : 'We could not reach the pricing service. Please try again in a moment.';
        if (!(e instanceof RLM_CfgService.ConfigException)) {
            System.debug(LoggingLevel.ERROR, 'Product configurator: ' + e.getMessage() + ' ' + e.getStackTraceString());
        }
        AuraHandledException ex = new AuraHandledException(message);
        ex.setMessage(message);
        return ex;
    }
}
