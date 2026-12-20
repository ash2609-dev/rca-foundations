/**
 * Product configuration, served by Revenue Cloud. Works for any product in the catalog: the root product is named by its
 * ProductCode, and nothing in this class knows what the product is.
 *
 * One service behind every front end: the community page (RLM_CfgController, rlmProductConfigurator LWC) and the AI agent
 * actions (RLM_AI_Cfg*) all call it.
 *
 * This class contains NO rule and NO price. It asks Revenue Cloud:
 *   - what to show (attributes, labels, groups, options, defaults): Product Discovery, POST /connect/cpq/products/{id};
 *   - which combinations work and what they cost: the cart is a real draft Quote. Place Sales Transaction creates it with
 *     configurationMethod Force, and applies each choice as an attribute PATCH, so the constraint model (CML) and the pricing
 *     procedure run exactly as they do in the quote UI. The result is read back from the quote lines Revenue Cloud saved;
 *   - which options to grey out: the uiTreatments the Configurator API (POST /connect/cpq/configurator/actions/configure) returns.
 * Wording and shortcuts (presets, step hints) come from an optional RLM_ConfiguratorProfile__mdt record (RLM_CfgProfile).
 * Calls go through RLM_CfgRcaClient (Named Credential), reads of the saved cart through RLM_CfgCartStore.
 */
public with sharing class RLM_CfgService {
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

        /** The option this text means, ignoring case, spaces and punctuation ("16 inch" is "16-inch"); null when there is none. */
        public String resolve(String text) {
            if (String.isBlank(text)) {
                return null;
            }
            if (valueIds.containsKey(text)) {
                return text;
            }
            String wanted = RLM_CfgService.norm(text);
            for (String o : valueOrder) {
                if (RLM_CfgService.norm(o) == wanted) {
                    return o;
                }
            }
            return null;
        }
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
        /** Components Revenue Cloud added that are not an attribute choice (for example the power adapter picked for a chip). */
        @AuraEnabled public List<Line> extras = new List<Line>();
        @AuraEnabled public String summary;
        @AuraEnabled public RLM_CfgProfile.Info profile;
        /** The Revenue Cloud quote that holds this configuration, and the secret that opens it. */
        @AuraEnabled public String cartId;
        @AuraEnabled public String cartToken;
    }

    public class Requirements {
        public Map<String, String> fixed = new Map<String, String>();
        /** Attribute (key or label) to the smallest number the customer will accept, for example memory 32 or storage 2. */
        public Map<String, Decimal> minimums = new Map<String, Decimal>();
        public Decimal maxBudget;
        public String goal;
    }

    public class ConfigException extends Exception {
    }

    // ---- public API ------------------------------------------------------------------------------

    /** First paint: a new cart on the defaults. */
    public static Result getModel(String productCode) {
        return evaluate(productCode, new Map<String, String>(), true);
    }

    /** Start a cart on the requested values; Revenue Cloud repairs what does not fit and res.changes says what moved. */
    public static Result evaluate(String productCode, Map<String, String> requested) {
        return evaluate(productCode, requested, true);
    }

    /** keepCart false prices a configuration for the agent and removes the cart again. */
    public static Result evaluate(String productCode, Map<String, String> requested, Boolean keepCart) {
        return evaluate(productCode, requested, keepCart, true);
    }

    /**
     * strict false is for a page link: anything in it that is not an attribute or an option of this product (a campaign tag, a
     * stale value) is ignored instead of refused, so a link never breaks the page.
     */
    public static Result evaluate(String productCode, Map<String, String> requested, Boolean keepCart, Boolean strict) {
        Model model = loadModel(productCode);
        RLM_CfgCartStore.Root root = RLM_CfgCartStore.root(productCode);
        String token = RLM_CfgCartStore.newToken();
        Id cartId = startCart(root, token);
        try {
            Result res = apply(model, cartId, token, requested == null ? new Map<String, String>() : requested, strict);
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
                RLM_CfgCartStore.remove(cartId);
            } catch (Exception e) {
                System.debug(LoggingLevel.WARN, 'Configurator cart cleanup failed: ' + e.getMessage());
            }
        }
    }

    /** The cart as Revenue Cloud saved it, for the order step (price, lines, included items). The product is the cart's own. */
    public static Result describeCart(Id cartId, String token) {
        return describe(modelFor(RLM_CfgCartStore.read(cartId)), cartId, token, new Set<String>());
    }

    private static Model modelFor(List<RLM_CfgCartStore.LineRow> rows) {
        return loadModel(rootOf(rows).code);
    }

    /** Lower case with only letters and digits, so that "16 inch", "16-inch" and "16-Inch" compare equal. */
    public static String norm(String s) {
        return s == null ? '' : s.toLowerCase().replaceAll('[^a-z0-9]', '');
    }

    /** The attribute a caller means, by short key, label or developer name. */
    public static Attr findAttr(Model model, String text) {
        if (String.isBlank(text)) {
            return null;
        }
        if (model.byKey.containsKey(text)) {
            return model.byKey.get(text);
        }
        String wanted = norm(text);
        for (Attr a : model.attrs) {
            if (norm(a.key) == wanted || norm(a.label) == wanted || norm(a.devName) == wanted) {
                return a;
            }
        }
        return null;
    }

    /** What is being asked for, with attributes and options named exactly as the model names them. Refuses what it cannot place. */
    private static Map<String, String> canonical(Model model, Map<String, String> wanted, Boolean strict) {
        Map<String, String> out = new Map<String, String>();
        for (String k : wanted.keySet()) {
            if (String.isBlank(wanted.get(k))) {
                continue;
            }
            Attr a = findAttr(model, k);
            if (a == null) {
                if (strict) {
                    throw new ConfigException('Unknown option: ' + k);
                }
                continue;
            }
            String v = a.resolve(wanted.get(k));
            if (v == null) {
                if (strict) {
                    throw new ConfigException(wanted.get(k) + ' is not an option for ' + a.label);
                }
                continue;
            }
            out.put(a.key, v);
        }
        return out;
    }

    /** The visitor picked key=value on an existing cart. Revenue Cloud moves whatever else has to move. */
    public static Result choose(String cartId, String token, String key, String value) {
        RLM_CfgCartStore.verify(cartId, token);
        List<RLM_CfgCartStore.LineRow> rows = RLM_CfgCartStore.read((Id) cartId);
        Model model = modelFor(rows);
        Map<String, String> pick = canonical(model, new Map<String, String>{ key => value }, true);
        key = new List<String>(pick.keySet())[0];
        Map<String, String> before = selectionOf(model, rows);
        Result res = apply(model, (Id) cartId, token, pick, true);
        res.changes = new List<String>();
        for (String k : res.selection.keySet()) {
            if (k != key && before.get(k) != res.selection.get(k)) {
                res.changes.add(model.byKey.get(k).label + ' changed to ' + res.selection.get(k));
            }
        }
        return res;
    }

    /** Agent entry point: the best configuration for stated needs. Null when nothing fits the budget or a minimum. */
    public static Result recommend(String productCode, Requirements req) {
        Model model = loadModel(productCode);
        Map<String, String> want = canonical(model, req.fixed == null ? new Map<String, String>() : req.fixed, true);
        for (String k : req.minimums.keySet()) {
            Attr a = findAttr(model, k);
            if (a == null) {
                throw new ConfigException('Unknown option: ' + k);
            }
            if (want.containsKey(a.key)) {
                continue;
            }
            String v = smallestAtLeast(a, req.minimums.get(k));
            if (v == null) {
                return null;
            }
            want.put(a.key, v);
        }
        String perf = model.profile.performanceAttributeKey;
        if ('performance'.equalsIgnoreCase(req.goal) && String.isNotBlank(perf)) {
            Attr a = findAttr(model, perf);
            if (a != null && !want.containsKey(a.key) && !a.valueOrder.isEmpty()) {
                want.put(a.key, a.valueOrder[a.valueOrder.size() - 1]);
            }
        }
        Result res = evaluate(productCode, want, false);
        if (req.maxBudget != null && res.total > req.maxBudget) {
            return null;
        }
        return res;
    }

    // ---- Revenue Cloud calls -----------------------------------------------------------------------

    /** Product Discovery: what the page offers. */
    public static Model loadModel(String productCode) {
        RLM_CfgCartStore.Root root = RLM_CfgCartStore.root(productCode);
        Map<String, Object> resp = RLM_CfgRcaClient.post(
            '/connect/cpq/products/' + root.productId,
            new Map<String, Object>{ 'enablePricing' => false, 'enableQualification' => false }
        );
        Model m = new Model();
        m.profile = root.profile;
        return fill((Map<String, Object>) resp.get('result'), m);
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
        body.put('graph', new Map<String, Object>{ 'graphId' => 'cfg', 'records' => records });
        Map<String, Object> resp = RLM_CfgRcaClient.post('/connect/rev/sales-transaction/actions/place', body);
        if (resp.get('isSuccess') != true) {
            List<Object> errs = (List<Object>) resp.get('errorResponse');
            String msg = errs == null || errs.isEmpty() ? JSON.serialize(resp) : String.valueOf(((Map<String, Object>) errs[0]).get('message'));
            System.debug(LoggingLevel.ERROR, 'Configurator Place Sales Transaction refused: ' + msg);
            throw new ConfigException('We could not price that configuration. Please try another choice.');
        }
        return resp;
    }

    private static Id startCart(RLM_CfgCartStore.Root root, String token) {
        Map<String, Object> resp = place(
            true,
            new List<Object>{
                new Map<String, Object>{
                    'referenceId' => 'refQuote',
                    'record' => new Map<String, Object>{
                        'attributes' => new Map<String, Object>{ 'type' => 'Quote', 'method' => 'POST' },
                        'Name' => RLM_CfgCartStore.CART_PREFIX + token,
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
    private static void setAttribute(Id quoteId, RLM_CfgCartStore.LineRow root, RLM_CfgCartStore.AttrRow row, String value, Id valueId) {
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
            Map<String, Object> resp = RLM_CfgRcaClient.post(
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
            System.debug(LoggingLevel.WARN, 'Configurator configurator uiTreatments unavailable: ' + e.getMessage());
        }
        return hidden;
    }

    // ---- cart to result --------------------------------------------------------------------------

    /** Apply the wanted values one at a time (the model's own order), then describe the cart Revenue Cloud saved. */
    private static Result apply(Model model, Id cartId, String token, Map<String, String> asked, Boolean strict) {
        Map<String, String> wanted = canonical(model, asked, strict);
        for (Attr a : model.attrs) {
            String v = wanted.get(a.key);
            if (String.isBlank(v)) {
                continue;
            }
            List<RLM_CfgCartStore.LineRow> rows = RLM_CfgCartStore.read(cartId);
            RLM_CfgCartStore.LineRow root = rootOf(rows);
            RLM_CfgCartStore.AttrRow cur = attrRow(root, a);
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

    private static RLM_CfgCartStore.LineRow rootOf(List<RLM_CfgCartStore.LineRow> rows) {
        for (RLM_CfgCartStore.LineRow r : rows) {
            if (r.parentId == null) {
                return r;
            }
        }
        throw new ConfigException('The configuration could not be read back. Please try again.');
    }

    private static RLM_CfgCartStore.AttrRow attrRow(RLM_CfgCartStore.LineRow line, Attr a) {
        for (RLM_CfgCartStore.AttrRow r : line.attrs) {
            if (r.name == a.name) {
                return r;
            }
        }
        return null;
    }

    private static Map<String, String> selectionOf(Model model, List<RLM_CfgCartStore.LineRow> rows) {
        Map<String, String> sel = new Map<String, String>();
        for (Attr a : model.attrs) {
            RLM_CfgCartStore.AttrRow r = attrRow(rootOf(rows), a);
            if (r != null) {
                sel.put(a.key, r.value);
            }
        }
        return sel;
    }

    private static Result describe(Model model, Id cartId, String token, Set<String> hidden) {
        List<RLM_CfgCartStore.LineRow> rows = RLM_CfgCartStore.read(cartId);
        RLM_CfgCartStore.LineRow root = rootOf(rows);
        Result res = new Result();
        res.cartId = cartId;
        res.cartToken = token;
        res.selection = selectionOf(model, rows);
        res.currencyCode = UserInfo.getDefaultCurrency();
        res.basePrice = root.netUnitPrice * root.quantity;
        Decimal total = res.basePrice;
        Map<String, Decimal> premiumByKey = new Map<String, Decimal>();
        for (RLM_CfgCartStore.LineRow r : rows) {
            if (r.parentId != root.id) {
                continue;
            }
            Decimal amount = r.netUnitPrice * r.quantity;
            total += amount;
            Attr owner = r.attrs.isEmpty() ? null : model.byName.get(r.attrs[0].name);
            if (owner == null) {
                // A component that is not an attribute premium (for example the power adapter Revenue Cloud picked for a chip).
                Line extra = new Line();
                extra.label = r.name;
                extra.amount = amount;
                extra.sku = r.code;
                res.extras.add(extra);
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
        res.profile = model.profile;
        res.summary = model.profile.summaryPrefix + ': ' + String.join(parts, ', ');
        return res;
    }

    /** The smallest option whose number (the digits in its name, so 32GB is 32) is at least min. */
    private static String smallestAtLeast(Attr a, Decimal min) {
        String best;
        Decimal bestN;
        for (String v : a.valueIds.keySet()) {
            String digits = v.replaceAll('[^0-9.]', '');
            if (String.isBlank(digits)) {
                continue;
            }
            Decimal n = Decimal.valueOf(digits);
            if (n >= min && (bestN == null || n < bestN)) {
                best = v;
                bestN = n;
            }
        }
        return best;
    }

    // ---- Product Discovery response to model ------------------------------------------------------

    public class Model {
        public RLM_CfgProfile.Info profile;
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
                a.key = a.devName.toLowerCase();
                String prefix = m.profile == null ? null : m.profile.attributeKeyPrefix;
                if (String.isNotBlank(prefix)) {
                    a.key = a.key.removeStart(prefix.toLowerCase());
                }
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
