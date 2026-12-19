/**
 * MacBook Pro PROLED XDR configuration, served by Revenue Cloud.
 *
 * One service behind every front end: the community page (RLM_MbpConfiguratorController, rlmMbpConfigurator LWC) and the AI
 * agent action (RLM_AI_MbpConfiguratorAction) both call it.
 *
 * This class contains NO rule and NO price. It asks Revenue Cloud:
 *   - what to show (attributes, labels, groups, options, defaults): Product Discovery, POST /connect/cpq/products/{id};
 *   - which combinations work and what they cost: the cart is a real draft Quote. Place Sales Transaction creates it with
 *     configurationMethod Force, and applies each choice as an attribute PATCH, so the constraint model (CML) and the pricing
 *     procedure run exactly as they do in the quote UI. The result is read back from the quote lines Revenue Cloud saved;
 *   - which options to grey out: the uiTreatments the Configurator API (POST /connect/cpq/configurator/actions/configure) returns.
 * Calls go through RLM_MbpRcaClient (Named Credential), reads of the saved cart through RLM_MbpCartStore.
 */
public with sharing class RLM_MbpConfigService {
    public class Option {
        @AuraEnabled public String value;
        /** Price of this option when it is the selected one (what Revenue Cloud priced); null for the others. */
        @AuraEnabled public Decimal premium;
        /** False when the constraint model says this value does not work with the current choices. */
        @AuraEnabled public Boolean compatible = true;
    }

    public class Attr {
        @AuraEnabled public String key;
        @AuraEnabled public String code;
        @AuraEnabled public String label;
        @AuraEnabled public String step;
        @AuraEnabled public Boolean required;
        @AuraEnabled public Boolean constrained = true;
        @AuraEnabled public String defaultValue;
        @AuraEnabled public List<Option> options = new List<Option>();
        public Integer sequence;
        public Id definitionId;
        public String devName;
        public String name;
        public Map<String, Id> valueIds = new Map<String, Id>();
        public List<String> valueOrder = new List<String>();
    }

    public class Line {
        @AuraEnabled public String label;
        @AuraEnabled public String value;
        @AuraEnabled public Decimal amount;
        @AuraEnabled public String sku;
    }

    public class Result {
        @AuraEnabled public Boolean valid = true;
        @AuraEnabled public Map<String, String> selection = new Map<String, String>();
        @AuraEnabled public List<String> changes = new List<String>();
        @AuraEnabled public List<Attr> attributes = new List<Attr>();
        @AuraEnabled public List<Line> lines = new List<Line>();
        @AuraEnabled public Decimal basePrice;
        @AuraEnabled public Decimal total;
        @AuraEnabled public String currencyCode;
        @AuraEnabled public String adapter;
        @AuraEnabled public String adapterSku;
        @AuraEnabled public String summary;
        /** The Revenue Cloud quote that holds this configuration, and the secret that opens it. */
        @AuraEnabled public String cartId;
        @AuraEnabled public String cartToken;
    }

    public class Requirements {
        public Map<String, String> fixed = new Map<String, String>();
        public Integer minMemoryGb;
        public Integer minStorageTb;
        public Decimal maxBudget;
        public String goal;
    }

    public class ConfigException extends Exception {
    }

    /** Ready-made starting points shown as chips. Only values: every one is applied through Revenue Cloud, which has the final say. */
    private static final List<Map<String, String>> PRESETS = new List<Map<String, String>>{
        new Map<String, String>{ 'screen_size' => '14-inch', 'chip' => 'M5 Pro', 'unified_memory' => '24GB', 'storage' => '1TB' },
        new Map<String, String>{ 'screen_size' => '16-inch', 'chip' => 'M5 Pro', 'unified_memory' => '48GB', 'storage' => '1TB' },
        new Map<String, String>{ 'screen_size' => '14-inch', 'chip' => 'M5 Max', 'unified_memory' => '36GB', 'storage' => '2TB' },
        new Map<String, String>{ 'screen_size' => '16-inch', 'chip' => 'M5 Max', 'gpu_cores' => '40-core', 'unified_memory' => '48GB', 'storage' => '2TB' }
    };

    // ---- public API ------------------------------------------------------------------------------

    public static List<Map<String, String>> presets() {
        return PRESETS;
    }

    /** First paint: a new cart on the defaults. */
    public static Result getModel() {
        return evaluate(new Map<String, String>(), true);
    }

    /** Start a cart on the requested values; Revenue Cloud repairs what does not fit and res.changes says what moved. */
    public static Result evaluate(Map<String, String> requested) {
        return evaluate(requested, true);
    }

    /** keepCart false prices a configuration for the agent and removes the cart again. */
    public static Result evaluate(Map<String, String> requested, Boolean keepCart) {
        Model model = loadModel();
        RLM_MbpCartStore.Root root = RLM_MbpCartStore.root();
        String token = RLM_MbpCartStore.newToken();
        Id cartId = startCart(root, token);
        try {
            Result res = apply(model, cartId, token, requested == null ? new Map<String, String>() : requested);
            if (!keepCart) {
                ephemeral.add(cartId);
                res.cartId = null;
                res.cartToken = null;
            }
            return res;
        } catch (Exception e) {
            // Do not leave a half-made cart behind.
            ephemeral.add(cartId);
            throw e;
        }
    }

    /**
     * Carts to delete once the request's API calls are done. Deleting at once would be a write before the next callout, which
     * Apex forbids, and an agent action may price several requests in one transaction. The entry points call cleanUp last.
     */
    private static List<Id> ephemeral = new List<Id>();

    public static void cleanUp() {
        List<Id> ids = ephemeral;
        ephemeral = new List<Id>();
        for (Id cartId : ids) {
            try {
                RLM_MbpCartStore.remove(cartId);
            } catch (Exception e) {
                System.debug(LoggingLevel.WARN, 'MBP cart cleanup failed: ' + e.getMessage());
            }
        }
    }

    /** The cart as Revenue Cloud saved it, for the order step (price, lines, adapter). */
    public static Result describeCart(Id cartId, String token) {
        return describe(loadModel(), cartId, token, new Set<String>());
    }

    /** The visitor picked key=value on an existing cart. Revenue Cloud moves whatever else has to move. */
    public static Result choose(String cartId, String token, String key, String value) {
        RLM_MbpCartStore.verify(cartId, token);
        Model model = loadModel();
        Attr a = model.byKey.get(key);
        if (a == null) {
            throw new ConfigException('Unknown option: ' + key);
        }
        if (!a.valueIds.containsKey(value)) {
            throw new ConfigException(value + ' is not an option for ' + a.label);
        }
        Map<String, String> before = selectionOf(model, RLM_MbpCartStore.read((Id) cartId));
        Result res = apply(model, (Id) cartId, token, new Map<String, String>{ key => value });
        res.changes = new List<String>();
        for (String k : res.selection.keySet()) {
            if (k != key && before.get(k) != res.selection.get(k)) {
                res.changes.add(model.byKey.get(k).label + ' changed to ' + res.selection.get(k));
            }
        }
        return res;
    }

    /** Agent entry point: the best configuration for stated needs. Null when nothing fits the budget. */
    public static Result recommend(Requirements req) {
        Model model = loadModel();
        Map<String, String> want = new Map<String, String>(req.fixed == null ? new Map<String, String>() : req.fixed);
        if (req.minMemoryGb != null && !want.containsKey('unified_memory')) {
            String v = smallestAtLeast(model.byKey.get('unified_memory'), req.minMemoryGb);
            if (v == null) {
                return null;
            }
            want.put('unified_memory', v);
        }
        if (req.minStorageTb != null && !want.containsKey('storage')) {
            String v = smallestAtLeast(model.byKey.get('storage'), req.minStorageTb);
            if (v == null) {
                return null;
            }
            want.put('storage', v);
        }
        if ('performance'.equalsIgnoreCase(req.goal) && !want.containsKey('chip')) {
            List<String> chips = model.byKey.get('chip').valueOrder;
            want.put('chip', chips[chips.size() - 1]);
        }
        Result res = evaluate(want, false);
        if (req.maxBudget != null && res.total > req.maxBudget) {
            return null;
        }
        return res;
    }

    // ---- Revenue Cloud calls -----------------------------------------------------------------------

    /** Product Discovery: what the page offers. */
    private static Model loadModel() {
        RLM_MbpCartStore.Root root = RLM_MbpCartStore.root();
        Map<String, Object> resp = RLM_MbpRcaClient.post(
            '/connect/cpq/products/' + root.productId,
            new Map<String, Object>{ 'enablePricing' => false, 'enableQualification' => false }
        );
        return fill((Map<String, Object>) resp.get('result'), new Model());
    }

    private static final Map<String, Object> PLACE_PREFS = new Map<String, Object>{
        'pricingPref' => 'System',
        'catalogRatesPref' => 'Skip',
        'taxPref' => 'Skip'
    };

    private static Map<String, Object> configurationPref(Boolean addDefaults) {
        return new Map<String, Object>{
            'configurationMethod' => 'Force',
            'configurationOptions' => new Map<String, Object>{
                'executeConfigurationRules' => true,
                'validateProductCatalog' => true,
                'validateAmendRenewCancel' => false,
                'addDefaultConfiguration' => addDefaults
            }
        };
    }

    private static Map<String, Object> place(Boolean addDefaults, List<Object> records) {
        Map<String, Object> body = new Map<String, Object>(PLACE_PREFS);
        body.put('configurationPref', configurationPref(addDefaults));
        body.put('graph', new Map<String, Object>{ 'graphId' => 'mbp', 'records' => records });
        Map<String, Object> resp = RLM_MbpRcaClient.post('/connect/rev/sales-transaction/actions/place', body);
        if (resp.get('isSuccess') != true) {
            List<Object> errs = (List<Object>) resp.get('errorResponse');
            String msg = errs == null || errs.isEmpty() ? JSON.serialize(resp) : String.valueOf(((Map<String, Object>) errs[0]).get('message'));
            System.debug(LoggingLevel.ERROR, 'MBP Place Sales Transaction refused: ' + msg);
            throw new ConfigException('We could not price that configuration. Please try another choice.');
        }
        return resp;
    }

    private static Id startCart(RLM_MbpCartStore.Root root, String token) {
        Map<String, Object> resp = place(
            true,
            new List<Object>{
                new Map<String, Object>{
                    'referenceId' => 'refQuote',
                    'record' => new Map<String, Object>{
                        'attributes' => new Map<String, Object>{ 'type' => 'Quote', 'method' => 'POST' },
                        'Name' => RLM_MbpCartStore.CART_PREFIX + token,
                        'QuoteAccountId' => root.accountId,
                        'Pricebook2Id' => root.pricebookId
                    }
                },
                new Map<String, Object>{
                    'referenceId' => 'refLine',
                    'record' => new Map<String, Object>{
                        'attributes' => new Map<String, Object>{ 'type' => 'QuoteLineItem', 'method' => 'POST' },
                        'QuoteId' => '@{refQuote.id}',
                        'Product2Id' => root.productId,
                        'PricebookEntryId' => root.entryId,
                        'Quantity' => 1
                    }
                }
            }
        );
        return (Id) resp.get('salesTransactionId');
    }

    /** Change one attribute of the root line through Place Sales Transaction (rules and pricing re-run on the platform). */
    private static void setAttribute(Id quoteId, RLM_MbpCartStore.LineRow root, RLM_MbpCartStore.AttrRow row, String value, Id valueId) {
        place(
            false,
            new List<Object>{
                new Map<String, Object>{
                    'referenceId' => 'q',
                    'record' => new Map<String, Object>{ 'attributes' => new Map<String, Object>{ 'type' => 'Quote', 'method' => 'PATCH', 'id' => quoteId } }
                },
                new Map<String, Object>{
                    'referenceId' => 'l',
                    'record' => new Map<String, Object>{ 'attributes' => new Map<String, Object>{ 'type' => 'QuoteLineItem', 'method' => 'PATCH', 'id' => root.id } }
                },
                new Map<String, Object>{
                    'referenceId' => 'a',
                    'record' => new Map<String, Object>{
                        'attributes' => new Map<String, Object>{ 'type' => 'QuoteLineItemAttribute', 'method' => 'PATCH', 'id' => row.id },
                        'AttributeValue' => value,
                        'AttributePicklistValueId' => valueId
                    }
                }
            }
        );
    }

    /** The Configurator API reports which picklist values the constraint model hides for the cart as it stands. */
    private static Set<String> hiddenValues(Id quoteId) {
        Set<String> hidden = new Set<String>();
        try {
            Map<String, Object> resp = RLM_MbpRcaClient.post(
                '/connect/cpq/configurator/actions/configure',
                new Map<String, Object>{
                    'transactionId' => quoteId,
                    'configuratorOptions' => new Map<String, Object>{
                        'executeConfigurationRules' => true,
                        'executePricing' => false,
                        'addDefaultConfiguration' => false,
                        'returnProductCatalogData' => false
                    }
                }
            );
            for (Object o : (List<Object>) (resp.get('uiTreatments') == null ? new List<Object>() : resp.get('uiTreatments'))) {
                Map<String, Object> t = (Map<String, Object>) o;
                Map<String, Object> d = (Map<String, Object>) t.get('details');
                if ('hide' == t.get('uiTreatmentType') && 'attribute_picklist_value' == t.get('uiTreatmentTarget') && d != null) {
                    hidden.add(d.get('attributeId') + '|' + d.get('attributePicklistValueId'));
                }
            }
        } catch (Exception e) {
            // The rules still run on every change (Place enforces them); only the greying-out is lost.
            System.debug(LoggingLevel.WARN, 'MBP configurator uiTreatments unavailable: ' + e.getMessage());
        }
        return hidden;
    }

    // ---- cart to result --------------------------------------------------------------------------

    /** Apply the wanted values one at a time (the model's own order), then describe the cart Revenue Cloud saved. */
    private static Result apply(Model model, Id cartId, String token, Map<String, String> wanted) {
        for (Attr a : model.attrs) {
            String v = wanted.get(a.key);
            if (String.isBlank(v)) {
                continue;
            }
            if (!a.valueIds.containsKey(v)) {
                throw new ConfigException(v + ' is not an option for ' + a.label);
            }
            List<RLM_MbpCartStore.LineRow> rows = RLM_MbpCartStore.read(cartId);
            RLM_MbpCartStore.LineRow root = rootOf(rows);
            RLM_MbpCartStore.AttrRow cur = attrRow(root, a);
            if (cur == null) {
                throw new ConfigException('The configuration could not be read back. Please try again.');
            }
            if (cur.value == v) {
                continue;
            }
            setAttribute(cartId, root, cur, v, a.valueIds.get(v));
        }
        Result res = describe(model, cartId, token, hiddenValues(cartId));
        for (String k : wanted.keySet()) {
            if (String.isNotBlank(wanted.get(k)) && res.selection.get(k) != wanted.get(k)) {
                res.valid = false;
            }
        }
        if (!res.valid) {
            for (String k : wanted.keySet()) {
                if (String.isNotBlank(wanted.get(k)) && res.selection.get(k) != wanted.get(k)) {
                    res.changes.add(model.byKey.get(k).label + ' changed to ' + res.selection.get(k));
                }
            }
        }
        return res;
    }

    private static RLM_MbpCartStore.LineRow rootOf(List<RLM_MbpCartStore.LineRow> rows) {
        for (RLM_MbpCartStore.LineRow r : rows) {
            if (r.parentId == null) {
                return r;
            }
        }
        throw new ConfigException('The configuration could not be read back. Please try again.');
    }

    private static RLM_MbpCartStore.AttrRow attrRow(RLM_MbpCartStore.LineRow line, Attr a) {
        for (RLM_MbpCartStore.AttrRow r : line.attrs) {
            if (r.name == a.name) {
                return r;
            }
        }
        return null;
    }

    private static Map<String, String> selectionOf(Model model, List<RLM_MbpCartStore.LineRow> rows) {
        Map<String, String> sel = new Map<String, String>();
        for (Attr a : model.attrs) {
            RLM_MbpCartStore.AttrRow r = attrRow(rootOf(rows), a);
            if (r != null) {
                sel.put(a.key, r.value);
            }
        }
        return sel;
    }

    private static Result describe(Model model, Id cartId, String token, Set<String> hidden) {
        List<RLM_MbpCartStore.LineRow> rows = RLM_MbpCartStore.read(cartId);
        RLM_MbpCartStore.LineRow root = rootOf(rows);
        Result res = new Result();
        res.cartId = cartId;
        res.cartToken = token;
        res.selection = selectionOf(model, rows);
        res.currencyCode = UserInfo.getDefaultCurrency();
        res.basePrice = root.netUnitPrice * root.quantity;
        Decimal total = res.basePrice;
        Map<String, Decimal> premiumByKey = new Map<String, Decimal>();
        for (RLM_MbpCartStore.LineRow r : rows) {
            if (r.parentId != root.id) {
                continue;
            }
            Decimal amount = r.netUnitPrice * r.quantity;
            total += amount;
            Attr owner = r.attrs.isEmpty() ? null : model.byName.get(r.attrs[0].name);
            if (owner == null) {
                // A component that is not an attribute premium: the power adapter Revenue Cloud picked for this chip.
                res.adapter = r.name;
                res.adapterSku = r.code;
                continue;
            }
            premiumByKey.put(owner.key, amount);
            if (amount != 0) {
                Line ln = new Line();
                ln.label = owner.label;
                ln.value = r.attrs[0].value;
                ln.amount = amount;
                ln.sku = r.code;
                res.lines.add(ln);
            }
        }
        res.total = total;
        for (Attr a : model.attrs) {
            Attr out = new Attr();
            out.key = a.key;
            out.code = a.code;
            out.label = a.label;
            out.step = a.step;
            out.required = a.required;
            out.defaultValue = a.defaultValue;
            for (String v : a.valueOrder) {
                Option o = new Option();
                o.value = v;
                o.compatible = !hidden.contains(a.definitionId + '|' + a.valueIds.get(v));
                if (v == res.selection.get(a.key)) {
                    o.premium = premiumByKey.containsKey(a.key) ? premiumByKey.get(a.key) : 0;
                    o.compatible = true;
                }
                out.options.add(o);
            }
            res.attributes.add(out);
        }
        List<String> parts = new List<String>();
        for (Attr a : model.attrs) {
            parts.add(res.selection.get(a.key));
        }
        res.summary = 'MacBook Pro with PROLED XDR display: ' + String.join(parts, ', ');
        return res;
    }

    private static String smallestAtLeast(Attr a, Integer min) {
        String best;
        Integer bestN;
        for (String v : a.valueIds.keySet()) {
            Integer n = Integer.valueOf(v.replaceAll('[^0-9]', ''));
            if (n >= min && (bestN == null || n < bestN)) {
                best = v;
                bestN = n;
            }
        }
        return best;
    }

    // ---- Product Discovery response to model ------------------------------------------------------

    public class Model {
        public List<Attr> attrs = new List<Attr>();
        public Map<String, Attr> byKey = new Map<String, Attr>();
        public Map<String, Attr> byName = new Map<String, Attr>();

        public Attr add(Attr a) {
            attrs.add(a);
            byKey.put(a.key, a);
            byName.put(a.name, a);
            return a;
        }
    }

    /** Picklist attributes a customer can change, grouped by their attribute category, in Revenue Cloud's order. */
    private static Model fill(Map<String, Object> product, Model m) {
        List<Attr> all = new List<Attr>();
        for (Object co : (List<Object>) product.get('attributeCategories')) {
            Map<String, Object> cat = (Map<String, Object>) co;
            for (Object ro : (List<Object>) cat.get('records')) {
                Map<String, Object> rec = (Map<String, Object>) ro;
                if ('PICKLIST' != rec.get('dataType') || rec.get('isReadOnly') == true || rec.get('hidden') == true) {
                    continue;
                }
                Attr a = new Attr();
                a.devName = String.valueOf(rec.get('developerName'));
                a.key = a.devName.toLowerCase().removeStart('mbp_');
                a.code = String.valueOf(rec.get('code'));
                a.label = String.valueOf(rec.get('label'));
                a.name = String.valueOf(rec.get('name'));
                a.step = String.valueOf(cat.get('name'));
                a.required = rec.get('isRequired') == true;
                a.defaultValue = String.valueOf(rec.get('defaultValue'));
                a.definitionId = (Id) rec.get('id');
                a.sequence = Integer.valueOf(rec.get('sequence'));
                Map<String, Object> pl = (Map<String, Object>) rec.get('attributePickList');
                for (Object vo : (List<Object>) pl.get('values')) {
                    Map<String, Object> v = (Map<String, Object>) vo;
                    a.valueIds.put(String.valueOf(v.get('displayValue')), (Id) v.get('id'));
                    a.valueOrder.add(String.valueOf(v.get('displayValue')));
                }
                all.add(a);
            }
        }
        // Sort by Revenue Cloud's own sequence (insertion sort: a handful of attributes).
        for (Integer i = 1; i < all.size(); i++) {
            Attr x = all[i];
            Integer j = i - 1;
            while (j >= 0 && all[j].sequence > x.sequence) {
                all[j + 1] = all[j];
                j--;
            }
            all[j + 1] = x;
        }
        for (Attr a : all) {
            m.add(a);
        }
        return m;
    }
}
