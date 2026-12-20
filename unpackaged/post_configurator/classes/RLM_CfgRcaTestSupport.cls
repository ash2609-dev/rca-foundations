/**
 * Test support only: a router that answers the Revenue Cloud API calls the configurator makes, with canned
 * responses shaped like the real ones, and records every request so a test can assert what was sent.
 */
@IsTest
public class RLM_CfgRcaTestSupport {
    public class Router implements HttpCalloutMock {
        public List<String> paths = new List<String>();
        public List<String> bodies = new List<String>();
        public Id quoteId;
        public Id orderId;
        public Boolean placeSucceeds = true;
        public Boolean configureFails = false;
        public Boolean orderSucceeds = true;
        public Integer failStatus;
        /** What the saved cart looks like once a Place PATCH has run: the test's stand-in for Revenue Cloud re-pricing. */
        public List<RLM_CfgCartStore.LineRow> afterPatch;

        public HttpResponse respond(HttpRequest req) {
            String path = req.getEndpoint().substringAfter('/services/data/v68.0');
            paths.add(path);
            bodies.add(req.getBody());
            HttpResponse res = new HttpResponse();
            res.setHeader('Content-Type', 'application/json');
            res.setStatusCode(failStatus == null ? 200 : failStatus);
            if (failStatus != null) {
                res.setBody('[{"errorCode":"UNKNOWN_EXCEPTION","message":"boom"}]');
            } else if (path.startsWith('/connect/cpq/products/')) {
                res.setBody(JSON.serialize(new Map<String, Object>{ 'result' => product() }));
            } else if (path.startsWith('/connect/rev/sales-transaction/actions/place')) {
                if (req.getBody().contains('"PATCH"') && afterPatch != null) {
                    RLM_CfgCartStore.readOverride = afterPatch;
                }
                Map<String, Object> out = new Map<String, Object>{ 'isSuccess' => placeSucceeds, 'salesTransactionId' => quoteId };
                if (!placeSucceeds) {
                    out.put('errorResponse', new List<Object>{ new Map<String, Object>{ 'message' => 'constraint refused' } });
                }
                res.setBody(JSON.serialize(out));
            } else if (path.startsWith('/connect/cpq/configurator/actions/configure')) {
                if (configureFails) {
                    res.setStatusCode(500);
                    res.setBody('[{"message":"boom"}]');
                } else {
                    res.setBody(JSON.serialize(new Map<String, Object>{ 'success' => true, 'uiTreatments' => hide() }));
                }
            } else if (path.startsWith('/actions/standard/createOrdersFromQuote')) {
                res.setBody(JSON.serialize(new List<Object>{
                    new Map<String, Object>{
                        'isSuccess' => orderSucceeds,
                        'outputValues' => new Map<String, Object>{ 'orderIds' => orderSucceeds ? new List<Object>{ orderId } : null }
                    }
                }));
            } else {
                res.setStatusCode(404);
                res.setBody('[{"message":"unexpected ' + path + '"}]');
            }
            return res;
        }
    }

    public static final Id SCREEN_ID = '0tjWU000000LsTdYAK';
    public static final Id CHIP_ID = '0tjWU000000LsSRYA0';
    public static final Id V_14 = '0v6WU000000NFB1YAO';
    public static final Id V_16 = '0v6WU000000NFB2YAO';
    public static final Id V_PRO = '0v6WU000000NFB3YAO';
    public static final Id V_MAX = '0v6WU000000NFB4YAO';

    private static Map<String, Object> value(Id id, String v, Integer seq) {
        return new Map<String, Object>{ 'id' => id, 'displayValue' => v, 'name' => v, 'sequence' => seq };
    }

    private static Map<String, Object> picklist(Id attrId, String dev, String label, String name, Integer seq, String dflt, List<Object> values, String cat) {
        return new Map<String, Object>{
            'id' => attrId, 'developerName' => dev, 'label' => label, 'name' => name, 'code' => 'ATTR-' + dev, 'sequence' => seq,
            'dataType' => 'PICKLIST', 'isRequired' => true, 'isReadOnly' => false, 'hidden' => false, 'defaultValue' => dflt,
            'attributePickList' => new Map<String, Object>{ 'values' => values }
        };
    }

    /** A cut-down Get Product answer: two categories, two picklists, and the read-only identity attribute. */
    public static Map<String, Object> product() {
        return new Map<String, Object>{
            'name' => 'MacBook Pro',
            'attributeCategories' => new List<Object>{
                new Map<String, Object>{
                    'name' => 'Display and Design',
                    'records' => new List<Object>{
                        picklist(SCREEN_ID, 'MBP_Screen_Size', 'Screen Size', 'MBP Screen Size', 20, '14-inch',
                            new List<Object>{ value(V_14, '14-inch', 1), value(V_16, '16-inch', 2) }, 'x')
                    }
                },
                new Map<String, Object>{
                    'name' => 'Performance',
                    'records' => new List<Object>{
                        picklist(CHIP_ID, 'MBP_Chip', 'Chip', 'MBP Chip', 30, 'M5 Pro',
                            new List<Object>{ value(V_PRO, 'M5 Pro', 1), value(V_MAX, 'M5 Max', 2) }, 'x')
                    }
                },
                new Map<String, Object>{
                    'name' => 'Memory and Storage',
                    'records' => new List<Object>{
                        picklist('0tjWU000000LsSWYA0', 'MBP_Unified_Memory', 'Unified Memory', 'MBP Unified Memory', 60, '24GB',
                            new List<Object>{ value('0v6WU000000NFB5YAO', '24GB', 1), value('0v6WU000000NFB6YAO', '48GB', 2), value('0v6WU000000NFB7YAO', '64GB', 3) }, 'x'),
                        picklist('0tjWU000000LsTeYAK', 'MBP_Storage', 'Storage', 'MBP Storage', 70, '1TB',
                            new List<Object>{ value('0v6WU000000NFB8YAO', '1TB', 1), value('0v6WU000000NFB9YAO', '2TB', 2) }, 'x')
                    }
                },
                new Map<String, Object>{
                    'name' => 'Product Identity',
                    'records' => new List<Object>{
                        new Map<String, Object>{
                            'id' => '0tjWU000000LsSbYAK', 'developerName' => 'MBP_Display_Technology', 'dataType' => 'TEXT', 'isReadOnly' => true,
                            'label' => 'Display Technology', 'name' => 'Display Technology', 'sequence' => 10
                        }
                    }
                }
            }
        };
    }

    private static List<Object> hide() {
        return new List<Object>{
            new Map<String, Object>{
                'uiTreatmentType' => 'hide', 'uiTreatmentTarget' => 'attribute_picklist_value',
                'details' => new Map<String, Object>{ 'attributeId' => CHIP_ID, 'attributePicklistValueId' => V_MAX }
            },
            new Map<String, Object>{ 'uiTreatmentType' => 'show', 'uiTreatmentTarget' => 'other', 'details' => new Map<String, Object>() }
        };
    }

    // ---- saved cart rows, as Revenue Cloud leaves them ---------------------------------------------

    private static Integer attrCounter = 0;

    private static RLM_CfgCartStore.AttrRow attr(String name, String value) {
        RLM_CfgCartStore.AttrRow a = new RLM_CfgCartStore.AttrRow();
        attrCounter++;
        a.id = '0zuWU000007U3U' + String.valueOf(Math.mod(attrCounter, 10)); // a 15-character Id: valid, and unique within a cart
        a.name = name;
        a.value = value;
        return a;
    }

    private static RLM_CfgCartStore.LineRow line(Id id, Id parent, String code, String name, Decimal price, List<RLM_CfgCartStore.AttrRow> attrs) {
        RLM_CfgCartStore.LineRow r = new RLM_CfgCartStore.LineRow();
        r.id = id;
        r.parentId = parent;
        r.code = code;
        r.name = name;
        r.quantity = 1;
        r.netUnitPrice = price;
        r.attrs = attrs;
        return r;
    }

    private static List<RLM_CfgCartStore.AttrRow> base(String screen, String chip, String mem, String storage) {
        return new List<RLM_CfgCartStore.AttrRow>{
            attr('MBP Screen Size', screen), attr('MBP Chip', chip), attr('MBP Unified Memory', mem), attr('MBP Storage', storage)
        };
    }

    public static final Id ROOT_LINE = '0QLWU0000044QbD4AU';

    /** 14-inch / M5 Pro: base 2,000, no premiums, the 70W adapter. */
    public static List<RLM_CfgCartStore.LineRow> defaults() {
        return new List<RLM_CfgCartStore.LineRow>{
            line(ROOT_LINE, null, 'MBP-PROLED-XDR', 'MacBook Pro', 2000, base('14-inch', 'M5 Pro', '24GB', '1TB')),
            line('0QLWU0000044QbC4AU', ROOT_LINE, 'MBP-PRC-CHIP', 'Chip Premium', 0, new List<RLM_CfgCartStore.AttrRow>{ attr('MBP Chip', 'M5 Pro') }),
            line('0QLWU0000044QbB4AU', ROOT_LINE, 'MBP-ADP-70', '70W USB-C Power Adapter', 0, new List<RLM_CfgCartStore.AttrRow>())
        };
    }

    /** 14-inch / M5 Max: Revenue Cloud priced the chip premium at 600 and swapped in the 96W adapter. */
    public static List<RLM_CfgCartStore.LineRow> maxChip() {
        return new List<RLM_CfgCartStore.LineRow>{
            line(ROOT_LINE, null, 'MBP-PROLED-XDR', 'MacBook Pro', 2000, base('14-inch', 'M5 Max', '48GB', '2TB')),
            line('0QLWU0000044QbC4AU', ROOT_LINE, 'MBP-PRC-CHIP', 'Chip Premium', 600, new List<RLM_CfgCartStore.AttrRow>{ attr('MBP Chip', 'M5 Max') }),
            line('0QLWU0000044QbB4AU', ROOT_LINE, 'MBP-ADP-96', '96W USB-C Power Adapter', 0, new List<RLM_CfgCartStore.AttrRow>())
        };
    }

    public static final String CODE = 'MBP-PROLED-XDR';

    /** The profile an administrator would deploy for this product: wording, presets and the performance attribute. */
    public static RLM_ConfiguratorProfile__mdt profileRecord() {
        return new RLM_ConfiguratorProfile__mdt(
            ProductCode__c = CODE,
            ProductLabel__c = 'MacBook Pro',
            Eyebrow__c = 'MacBook Pro',
            SummaryPrefix__c = 'MacBook Pro with PROLED XDR display',
            ExtrasLabel__c = 'In the box',
            EmailSenderName__c = 'MacBook Configurator',
            AttributeKeyPrefix__c = 'mbp_',
            PerformanceAttributeKey__c = 'chip',
            StepHints__c = '{"Performance":"The silicon that does the work."}',
            Presets__c = '[{"screen_size":"14-inch","chip":"M5 Pro"},{"screen_size":"14-inch","chip":"M5 Max","storage":"2TB"}]'
        );
    }

    public static final String TOKEN = 'abcdef0123456789abcdef0123456789';

    public static void seam(Router router, List<RLM_CfgCartStore.LineRow> rows) {
        RLM_CfgProfile.recordsOverride = new List<RLM_ConfiguratorProfile__mdt>{ profileRecord() };
        RLM_CfgCartStore.Root root = new RLM_CfgCartStore.Root();
        root.productId = '01tWU00000Xjr1xYAB';
        root.productCode = CODE;
        root.productName = 'MacBook Pro';
        root.profile = RLM_CfgProfile.forProduct(CODE, root.productName);
        root.entryId = '01uWU000007s0lNYAQ';
        root.pricebookId = '01sWU00000L3KxNYAV';
        root.accountId = '001WU00002KAMi0YAH';
        RLM_CfgCartStore.rootOverride = root;
        RLM_CfgCartStore.tokenOverride = TOKEN;
        RLM_CfgCartStore.readOverride = rows;
        Test.setMock(HttpCalloutMock.class, router);
    }
}
