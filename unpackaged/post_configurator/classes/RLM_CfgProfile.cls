/**
 * Presentation settings for one configurable product: wording, preset starting points, step hints, the sender name on the
 * confirmation email. Read from the RLM_ConfiguratorProfile__mdt record whose Product Code matches.
 *
 * A profile is optional. A product with no record gets neutral defaults (its own name as the label, no presets, no hints), so a
 * new catalog works on the page and with the agents before anyone writes a line of configuration. A profile only ever holds
 * words and shortcuts: options, rules and prices come from Revenue Cloud, never from here.
 */
public with sharing class RLM_CfgProfile {
    /** What the page needs, and nothing else. */
    public class Info {
        @AuraEnabled public String productCode;
        @AuraEnabled public String label;
        @AuraEnabled public String eyebrow;
        @AuraEnabled public String heading;
        @AuraEnabled public String extrasLabel;
        @AuraEnabled public String imageUrl;
        @AuraEnabled public Map<String, String> stepHints = new Map<String, String>();
        @AuraEnabled public List<Map<String, String>> presets = new List<Map<String, String>>();
        public String summaryPrefix;
        public String emailSenderName;
        public String cartAccountName;
        public String attributeKeyPrefix;
        public String performanceAttributeKey;
    }

    public static final String DEFAULT_CART_ACCOUNT = 'Web Carts';

    /** Test seam: a test sets the records it wants instead of depending on what is deployed in the org. */
    @TestVisible
    private static List<RLM_ConfiguratorProfile__mdt> recordsOverride;

    public static Info forProduct(String productCode, String productName) {
        RLM_ConfiguratorProfile__mdt rec = find(productCode);
        String name = String.isBlank(productName) ? productCode : productName;
        Info i = new Info();
        i.productCode = productCode;
        i.label = pick(rec == null ? null : rec.ProductLabel__c, name);
        i.eyebrow = rec == null ? null : rec.Eyebrow__c;
        i.heading = pick(rec == null ? null : rec.Heading__c, 'Build your ' + i.label);
        i.summaryPrefix = pick(rec == null ? null : rec.SummaryPrefix__c, i.label);
        i.extrasLabel = pick(rec == null ? null : rec.ExtrasLabel__c, 'Also included');
        i.emailSenderName = pick(rec == null ? null : rec.EmailSenderName__c, 'Orders');
        i.cartAccountName = pick(rec == null ? null : rec.CartAccountName__c, DEFAULT_CART_ACCOUNT);
        i.attributeKeyPrefix = rec == null ? null : rec.AttributeKeyPrefix__c;
        i.performanceAttributeKey = rec == null ? null : rec.PerformanceAttributeKey__c;
        i.imageUrl = rec == null ? null : rec.ImageUrl__c;
        if (rec != null) {
            i.stepHints = hints(rec.StepHints__c);
            i.presets = presets(rec.Presets__c);
        }
        return i;
    }

    private static RLM_ConfiguratorProfile__mdt find(String productCode) {
        if (String.isBlank(productCode)) {
            return null;
        }
        List<RLM_ConfiguratorProfile__mdt> all = recordsOverride != null
            ? recordsOverride
            : [
                  SELECT ProductCode__c, ProductLabel__c, Eyebrow__c, Heading__c, SummaryPrefix__c, ExtrasLabel__c, EmailSenderName__c,
                         CartAccountName__c, AttributeKeyPrefix__c, PerformanceAttributeKey__c, ImageUrl__c, StepHints__c, Presets__c
                  FROM RLM_ConfiguratorProfile__mdt
              ];
        for (RLM_ConfiguratorProfile__mdt r : all) {
            if (r.ProductCode__c == productCode) {
                return r;
            }
        }
        return null;
    }

    private static String pick(String value, String fallback) {
        return String.isBlank(value) ? fallback : value;
    }

    // Bad JSON in a profile must not take the page down: the shortcut is dropped and the page carries on without it.
    private static Map<String, String> hints(String json) {
        Map<String, String> out = new Map<String, String>();
        if (String.isBlank(json)) {
            return out;
        }
        try {
            for (String k : ((Map<String, Object>) System.JSON.deserializeUntyped(json)).keySet()) {
                out.put(k, String.valueOf(((Map<String, Object>) System.JSON.deserializeUntyped(json)).get(k)));
            }
        } catch (Exception e) {
            System.debug(LoggingLevel.WARN, 'Configurator profile: step hints are not valid JSON: ' + e.getMessage());
            out.clear();
        }
        return out;
    }

    private static List<Map<String, String>> presets(String json) {
        List<Map<String, String>> out = new List<Map<String, String>>();
        if (String.isBlank(json)) {
            return out;
        }
        try {
            for (Object o : (List<Object>) System.JSON.deserializeUntyped(json)) {
                Map<String, String> one = new Map<String, String>();
                for (String k : ((Map<String, Object>) o).keySet()) {
                    one.put(k, String.valueOf(((Map<String, Object>) o).get(k)));
                }
                out.add(one);
            }
        } catch (Exception e) {
            System.debug(LoggingLevel.WARN, 'Configurator profile: presets are not valid JSON: ' + e.getMessage());
            out.clear();
        }
        return out;
    }
}
