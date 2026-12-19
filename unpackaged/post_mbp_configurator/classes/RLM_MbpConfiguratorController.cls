/**
 * Apex behind the rlmMbpConfigurator LWC. A thin wrapper: every rule and price comes from Revenue Cloud through
 * RLM_MbpConfigService, so the AI agent action returns the same answers as this page.
 *
 * Not cacheable: each call talks to Revenue Cloud and changes the visitor's cart quote.
 */
public with sharing class RLM_MbpConfiguratorController {
    @AuraEnabled
    public static RLM_MbpConfigService.Result getModel() {
        try {
            return RLM_MbpConfigService.getModel();
        } catch (Exception e) {
            throw fail(e);
        } finally {
            RLM_MbpConfigService.cleanUp();
        }
    }

    @AuraEnabled
    public static RLM_MbpConfigService.Result evaluate(Map<String, String> selection) {
        try {
            return RLM_MbpConfigService.evaluate(selection);
        } catch (Exception e) {
            throw fail(e);
        } finally {
            RLM_MbpConfigService.cleanUp();
        }
    }

    @AuraEnabled
    public static RLM_MbpConfigService.Result choose(String cartId, String cartToken, String key, String value) {
        try {
            return RLM_MbpConfigService.choose(cartId, cartToken, key, value);
        } catch (Exception e) {
            throw fail(e);
        } finally {
            RLM_MbpConfigService.cleanUp();
        }
    }

    @AuraEnabled(cacheable=true)
    public static List<Map<String, String>> getPresets() {
        return RLM_MbpConfigService.presets();
    }

    private static AuraHandledException fail(Exception e) {
        // A ConfigException is written for the visitor; anything else is logged and replaced by a plain message.
        String message = e instanceof RLM_MbpConfigService.ConfigException ? e.getMessage() : 'We could not reach the pricing service. Please try again in a moment.';
        if (!(e instanceof RLM_MbpConfigService.ConfigException)) {
            System.debug(LoggingLevel.ERROR, 'MacBook configurator: ' + e.getMessage() + ' ' + e.getStackTraceString());
        }
        AuraHandledException ex = new AuraHandledException(message);
        ex.setMessage(message);
        return ex;
    }
}
