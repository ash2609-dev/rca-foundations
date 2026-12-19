/**
 * Apex behind the rlmMbpConfigurator LWC. A thin wrapper: every rule and price lives in
 * RLM_MbpConfigService so the AI agent action returns the same answers as this page.
 */
public with sharing class RLM_MbpConfiguratorController {
    @AuraEnabled(cacheable=true)
    public static RLM_MbpConfigService.Result getModel() {
        try {
            return RLM_MbpConfigService.getModel();
        } catch (Exception e) {
            throw fail(e);
        }
    }

    @AuraEnabled(cacheable=true)
    public static RLM_MbpConfigService.Result evaluate(Map<String, String> selection) {
        try {
            return RLM_MbpConfigService.evaluate(selection);
        } catch (Exception e) {
            throw fail(e);
        }
    }

    @AuraEnabled(cacheable=true)
    public static RLM_MbpConfigService.Result choose(Map<String, String> selection, String key, String value) {
        try {
            return RLM_MbpConfigService.choose(selection, key, value);
        } catch (Exception e) {
            throw fail(e);
        }
    }

    @AuraEnabled(cacheable=true)
    public static List<Map<String, String>> getPresets() {
        return RLM_MbpConfigService.presets();
    }

    private static AuraHandledException fail(Exception e) {
        AuraHandledException ex = new AuraHandledException(e.getMessage());
        ex.setMessage(e.getMessage());
        return ex;
    }
}
