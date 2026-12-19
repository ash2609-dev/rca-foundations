/**
 * MacBook Pro PROLED XDR configuration service.
 *
 * One service behind every front end: the community page (RLM_MbpConfiguratorController through the
 * rlmMbpConfigurator LWC) and the AI agent action (RLM_AI_MbpConfiguratorAction) both call it, so a
 * price or a rule is decided in exactly one place.
 *
 * Rules (attributes, defaults, valid combinations, power adapter) come from RLM_MbpConfigRules, which is
 * generated from the same capture that builds the CML constraint model. Prices come from the org:
 * the base price book entry and the attribute-based adjustments loaded by the mbp-pricing plan.
 * The price list is read by a narrow system-mode reader (see PriceReader) because external users cannot
 * see attribute-based adjustments through sharing; the user still needs access to this class, which is
 * what the RLM_MbpConfigurator permission set grants.
 *
 * This service decides what is configurable and what it costs. It does not create a quote or an order.
 */
public with sharing class RLM_MbpConfigService {
    public class Option {
        @AuraEnabled public String value;
        @AuraEnabled public Decimal premium;
        @AuraEnabled public Boolean compatible;
    }

    public class Attr {
        @AuraEnabled public String key;
        @AuraEnabled public String code;
        @AuraEnabled public String label;
        @AuraEnabled public String step;
        @AuraEnabled public Boolean required;
        @AuraEnabled public Boolean constrained;
        @AuraEnabled public String defaultValue;
        @AuraEnabled public List<Option> options = new List<Option>();
    }

    public class Line {
        @AuraEnabled public String label;
        @AuraEnabled public String value;
        @AuraEnabled public Decimal amount;
        /** SKU of the price component product that carries this line's premium; null when the attribute has none. */
        @AuraEnabled public String sku;
    }

    public class Result {
        /** False when the requested selection was not a valid combination and had to be repaired. */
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
    }

    public class Requirements {
        public Map<String, String> fixed = new Map<String, String>();
        public Integer minMemoryGb;
        public Integer minStorageTb;
        public Decimal maxBudget;
        /** 'cheapest' (default) or 'performance'. */
        public String goal;
    }

    public class ConfigException extends Exception {
    }

    /**
     * Reads the price list. This is the one place that runs without sharing and without field-level
     * security, on purpose: for external (site) users the attribute-based adjustment rules and schedules
     * are Private, so a user-mode read would return the base price with every premium silently missing
     * and quote a wrong total. Every query below is fixed to the configurator's own SKUs and returns only
     * list prices, which the configurator shows to its users anyway. Nothing here reads or writes any
     * other record.
     */
    private without sharing class PriceReader {
        List<SObject> run(String soql, Map<String, Object> binds) {
            return Database.queryWithBinds(soql, binds, AccessLevel.SYSTEM_MODE);
        }
    }

    private static List<SObject> priceQuery(String soql, Map<String, Object> binds) {
        return new PriceReader().run(soql, binds);
    }

    private static Map<String, Object> rulesCache;
    private static Map<String, Decimal> premiumCache;
    private static Decimal baseCache;

    // ---- public API ------------------------------------------------------------------------------

    /** The full model for the first paint: attributes, options with premiums, defaults, base price, presets. */
    public static Result getModel() {
        return evaluate(new Map<String, String>());
    }

    public static List<Map<String, String>> presets() {
        List<Map<String, String>> out = new List<Map<String, String>>();
        for (Object p : (List<Object>) rules().get('presets')) {
            Map<String, String> row = new Map<String, String>();
            for (String k : ((Map<String, Object>) p).keySet()) {
                row.put(k, String.valueOf(((Map<String, Object>) p).get(k)));
            }
            out.add(row);
        }
        return out;
    }

    /** Price and validate a selection. Missing values take the default; an invalid combination is repaired. */
    public static Result evaluate(Map<String, String> requested) {
        Map<String, String> sel = normalise(requested);
        Result res = new Result();
        List<List<String>> cfgs = configs();
        if (matches(sel, cfgs).isEmpty()) {
            res.valid = false;
            // A value the caller named outweighs one filled in from the default, so defaults give way first.
            Map<String, Integer> weights = new Map<String, Integer>();
            for (String k : strings(rules().get('constrained'))) {
                weights.put(k, requested != null && String.isNotBlank(requested.get(k)) ? 10 : 1);
            }
            repair(sel, cfgs, weights, res.changes);
        }
        return fill(res, sel);
    }

    /**
     * The user picked key=value. Keep every other choice that still works with it, and change the
     * fewest others (cheapest wins a tie) when it does not. res.changes says what moved.
     */
    public static Result choose(Map<String, String> current, String key, String value) {
        Map<String, Object> attr = attribute(key);
        if (attr == null) {
            throw new ConfigException('Unknown option: ' + key);
        }
        if (!strings(attr.get('values')).contains(value)) {
            throw new ConfigException(value + ' is not an option for ' + attr.get('label'));
        }
        Map<String, String> sel = normalise(current);
        sel.put(key, value);
        Result res = new Result();
        List<List<String>> cfgs = configs();
        if (isConstrained(key) && matches(sel, cfgs).isEmpty()) {
            res.valid = false;
            // The pick is final; the rest of the current selection gives way as little as possible.
            Map<String, Integer> weights = new Map<String, Integer>();
            for (String k : strings(rules().get('constrained'))) {
                weights.put(k, k == key ? 1000 : 10);
            }
            repair(sel, cfgs, weights, res.changes);
        }
        return fill(res, sel);
    }

    /** Find the best configuration for stated needs (agent entry point). Null when nothing fits. */
    public static Result recommend(Requirements req) {
        Map<String, String> base = normalise(req.fixed);
        List<String> constrained = strings(rules().get('constrained'));
        Map<String, String> bestSel = null;
        Decimal bestPrice;
        for (List<String> cfg : configs()) {
            Boolean ok = true;
            for (Integer i = 0; i < constrained.size(); i++) {
                String want = req.fixed == null ? null : req.fixed.get(constrained[i]);
                if (String.isNotBlank(want) && want != cfg[i]) {
                    ok = false;
                }
            }
            if (!ok) {
                continue;
            }
            Map<String, String> sel = base.clone();
            for (Integer i = 0; i < constrained.size(); i++) {
                sel.put(constrained[i], cfg[i]);
            }
            if (req.minMemoryGb != null && leadingInt(sel.get('unified_memory')) < req.minMemoryGb) {
                continue;
            }
            if (req.minStorageTb != null && leadingInt(sel.get('storage')) < req.minStorageTb) {
                continue;
            }
            Decimal price = total(sel);
            if (req.maxBudget != null && price > req.maxBudget) {
                continue;
            }
            if (bestSel == null || better(req.goal, sel, price, bestSel, bestPrice)) {
                bestSel = sel;
                bestPrice = price;
            }
        }
        if (bestSel == null) {
            return null;
        }
        return fill(new Result(), bestSel);
    }

    // ---- rules and prices ------------------------------------------------------------------------

    private static Map<String, Object> rules() {
        if (rulesCache == null) {
            rulesCache = (Map<String, Object>) JSON.deserializeUntyped(RLM_MbpConfigRules.RULES);
        }
        return rulesCache;
    }

    private static List<Map<String, Object>> attributes() {
        List<Map<String, Object>> out = new List<Map<String, Object>>();
        for (Object o : (List<Object>) rules().get('attributes')) {
            out.add((Map<String, Object>) o);
        }
        return out;
    }

    private static Map<String, Object> attribute(String key) {
        for (Map<String, Object> a : attributes()) {
            if (a.get('key') == key) {
                return a;
            }
        }
        return null;
    }

    private static Boolean isConstrained(String key) {
        return strings(rules().get('constrained')).contains(key);
    }

    private static List<List<String>> configs() {
        List<List<String>> out = new List<List<String>>();
        for (Object row : (List<Object>) rules().get('configs')) {
            out.add(strings(row));
        }
        return out;
    }

    private static List<String> strings(Object listOfStrings) {
        List<String> out = new List<String>();
        for (Object o : (List<Object>) listOfStrings) {
            out.add(String.valueOf(o));
        }
        return out;
    }

    private static Boolean multiCurrency() {
        return Schema.getGlobalDescribe().get('PricebookEntry').getDescribe().fields.getMap().containsKey('currencyisocode');
    }

    /** Test seam: the real SKU is unique and already loaded in the org, so a test cannot create it. */
    @TestVisible
    private static String skuOverride;

    /** Test seam: the standard price book is not visible to a test, so a test names the book to read. */
    @TestVisible
    private static Id pricebookOverride;

    public static String rootSku() {
        return skuOverride != null ? skuOverride : String.valueOf(rules().get('sku'));
    }

    /** Test seam: the price query needs Revenue Cloud setup data, so tests inject the price table instead. */
    @TestVisible
    private static void usePrices(Decimal base, Map<String, Decimal> premiums) {
        baseCache = base;
        premiumCache = premiums;
    }

    /** Loads the base price and every attribute premium once per transaction. */
    private static void loadPrices() {
        if (premiumCache != null) {
            return;
        }
        Map<String, Object> binds = new Map<String, Object>{ 'sku' => rootSku() };
        String cur = UserInfo.getDefaultCurrency();
        String curFilter = '';
        if (multiCurrency()) {
            binds.put('cur', cur);
            curFilter = ' AND CurrencyIsoCode = :cur';
        }
        String bookFilter = 'Pricebook2.IsStandard = true';
        if (pricebookOverride != null) {
            binds.put('book', pricebookOverride);
            bookFilter = 'Pricebook2Id = :book';
        }
        List<SObject> pbe = priceQuery(
            'SELECT UnitPrice FROM PricebookEntry WHERE Product2.StockKeepingUnit = :sku AND ' + bookFilter +
            ' AND IsActive = true' + curFilter + ' ORDER BY UnitPrice DESC LIMIT 1',
            binds);
        if (pbe.isEmpty()) {
            throw new ConfigException('No active standard price book entry for ' + binds.get('sku') + '. Load the mbp-pricing plan.');
        }
        baseCache = (Decimal) pbe[0].get('UnitPrice');

        Set<String> skus = new Set<String>();
        Map<String, String> keyByCode = new Map<String, String>();
        for (Map<String, Object> a : attributes()) {
            if (a.get('priceSku') != null) {
                skus.add(String.valueOf(a.get('priceSku')));
                keyByCode.put(String.valueOf(a.get('code')), String.valueOf(a.get('key')));
            }
        }
        binds.put('skus', skus);
        List<SObject> conds = priceQuery(
            'SELECT AttributeBasedAdjRuleId, StringValue, AttributeDefinition.Code FROM AttributeAdjustmentCondition' +
            ' WHERE Product.StockKeepingUnit IN :skus',
            binds);
        Map<Id, String> labelByRule = new Map<Id, String>();
        for (SObject c : conds) {
            String code = (String) c.getSObject('AttributeDefinition').get('Code');
            if (keyByCode.containsKey(code)) {
                labelByRule.put((Id) c.get('AttributeBasedAdjRuleId'), keyByCode.get(code) + '|' + c.get('StringValue'));
            }
        }
        binds.put('rules', labelByRule.keySet());
        List<SObject> adjs = priceQuery(
            'SELECT AttributeBasedAdjRuleId, AdjustmentType, AdjustmentValue FROM AttributeBasedAdjustment' +
            ' WHERE AttributeBasedAdjRuleId IN :rules AND Product.StockKeepingUnit IN :skus' + curFilter,
            binds);
        premiumCache = new Map<String, Decimal>();
        for (SObject adj : adjs) {
            // Every adjustment the plan loads is an Override on a zero-priced component line, so the
            // adjustment value is the premium. Anything else would need real price-waterfall logic.
            if ((String) adj.get('AdjustmentType') == 'Override') {
                premiumCache.put(labelByRule.get((Id) adj.get('AttributeBasedAdjRuleId')), (Decimal) adj.get('AdjustmentValue'));
            }
        }
        // A configurator with a base price and no premiums would quote every option as included. Refuse
        // to answer rather than show a total that is wrong.
        if (premiumCache.isEmpty()) {
            baseCache = null;
            premiumCache = null;
            throw new ConfigException('No attribute price adjustments found for ' + binds.get('sku') + '. Load the mbp-pricing plan.');
        }
    }

    private static Decimal premium(String key, String value) {
        loadPrices();
        Decimal p = premiumCache.get(key + '|' + value);
        return p == null ? 0 : p;
    }

    private static Decimal total(Map<String, String> sel) {
        loadPrices();
        Decimal t = baseCache;
        for (Map<String, Object> a : attributes()) {
            if (a.get('priceSku') != null) {
                t += premium(String.valueOf(a.get('key')), sel.get(String.valueOf(a.get('key'))));
            }
        }
        return t;
    }

    // ---- selection logic -------------------------------------------------------------------------

    private static Map<String, String> normalise(Map<String, String> requested) {
        Map<String, String> sel = new Map<String, String>();
        for (Map<String, Object> a : attributes()) {
            String key = String.valueOf(a.get('key'));
            String v = requested == null ? null : requested.get(key);
            sel.put(key, String.isNotBlank(v) && strings(a.get('values')).contains(v) ? v : String.valueOf(a.get('default')));
        }
        return sel;
    }

    private static List<List<String>> matches(Map<String, String> sel, List<List<String>> cfgs) {
        List<String> constrained = strings(rules().get('constrained'));
        List<List<String>> out = new List<List<String>>();
        for (List<String> cfg : cfgs) {
            if (mismatches(sel, cfg, constrained).isEmpty()) {
                out.add(cfg);
            }
        }
        return out;
    }

    private static List<String> mismatches(Map<String, String> sel, List<String> cfg, List<String> constrained) {
        List<String> bad = new List<String>();
        for (Integer i = 0; i < constrained.size(); i++) {
            if (sel.get(constrained[i]) != cfg[i]) {
                bad.add(constrained[i]);
            }
        }
        return bad;
    }

    /**
     * Move sel onto the valid configuration that costs least to reach: the cost of a configuration is the sum
     * of the weights of the attributes it changes, and the cheaper price wins a tie.
     */
    private static void repair(Map<String, String> sel, List<List<String>> cfgs, Map<String, Integer> weights, List<String> changes) {
        List<String> constrained = strings(rules().get('constrained'));
        List<String> best = null;
        Integer bestCost = 999999;
        Decimal bestPrice;
        for (List<String> cfg : cfgs) {
            Integer cost = 0;
            for (String k : mismatches(sel, cfg, constrained)) {
                cost += weights.get(k);
            }
            Map<String, String> trial = sel.clone();
            for (Integer i = 0; i < constrained.size(); i++) {
                trial.put(constrained[i], cfg[i]);
            }
            Decimal price = total(trial);
            if (cost < bestCost || (cost == bestCost && price < bestPrice)) {
                best = cfg;
                bestCost = cost;
                bestPrice = price;
            }
        }
        if (best == null) {
            throw new ConfigException('No valid configuration exists for the choice made.');
        }
        for (Integer i = 0; i < constrained.size(); i++) {
            String key = constrained[i];
            if (sel.get(key) != best[i]) {
                changes.add(labelOf(key) + ' changed from ' + sel.get(key) + ' to ' + best[i] + ' to keep the configuration valid.');
                sel.put(key, best[i]);
            }
        }
    }

    private static String labelOf(String key) {
        return String.valueOf(attribute(key).get('label'));
    }

    private static Boolean better(String goal, Map<String, String> sel, Decimal price, Map<String, String> cur, Decimal curPrice) {
        if (goal == 'performance') {
            Integer a = leadingInt(sel.get('gpu_cores'));
            Integer b = leadingInt(cur.get('gpu_cores'));
            if (a != b) {
                return a > b;
            }
            a = leadingInt(sel.get('unified_memory'));
            b = leadingInt(cur.get('unified_memory'));
            if (a != b) {
                return a > b;
            }
            a = leadingInt(sel.get('storage'));
            b = leadingInt(cur.get('storage'));
            if (a != b) {
                return a > b;
            }
        }
        return price < curPrice;
    }

    private static Integer leadingInt(String s) {
        return Integer.valueOf(s.replaceAll('[^0-9].*$', ''));
    }

    // ---- result assembly -------------------------------------------------------------------------

    private static Result fill(Result res, Map<String, String> sel) {
        loadPrices();
        res.selection = sel;
        res.currencyCode = UserInfo.getDefaultCurrency();
        res.basePrice = baseCache;
        res.total = baseCache;

        List<String> constrained = strings(rules().get('constrained'));
        Map<String, Set<String>> compatible = new Map<String, Set<String>>();
        for (String k : constrained) {
            compatible.put(k, new Set<String>());
        }
        for (List<String> cfg : configs()) {
            List<String> bad = mismatches(sel, cfg, constrained);
            if (bad.size() <= 1) {
                for (Integer i = 0; i < constrained.size(); i++) {
                    if (bad.isEmpty() || bad[0] == constrained[i]) {
                        compatible.get(constrained[i]).add(cfg[i]);
                    }
                }
            }
        }

        List<String> parts = new List<String>();
        for (Map<String, Object> a : attributes()) {
            String key = String.valueOf(a.get('key'));
            Attr attr = new Attr();
            attr.key = key;
            attr.code = String.valueOf(a.get('code'));
            attr.label = String.valueOf(a.get('label'));
            attr.step = String.valueOf(a.get('step'));
            attr.required = (Boolean) a.get('required');
            attr.constrained = (Boolean) a.get('constrained');
            attr.defaultValue = String.valueOf(a.get('default'));
            for (String v : strings(a.get('values'))) {
                Option o = new Option();
                o.value = v;
                o.premium = a.get('priceSku') == null ? 0 : premium(key, v);
                o.compatible = !attr.constrained || compatible.get(key).contains(v);
                attr.options.add(o);
            }
            res.attributes.add(attr);
            Line ln = new Line();
            ln.label = attr.label;
            ln.value = sel.get(key);
            ln.amount = a.get('priceSku') == null ? 0 : premium(key, sel.get(key));
            ln.sku = a.get('priceSku') == null ? null : String.valueOf(a.get('priceSku'));
            res.lines.add(ln);
            res.total += ln.amount;
            parts.add(ln.value);
        }
        Map<String, Object> adapter = adapterFor(sel);
        res.adapter = adapter == null ? null : adapter.get('watts') + 'W USB-C Power Adapter';
        res.adapterSku = adapter == null ? null : String.valueOf(adapter.get('sku'));
        res.summary = String.valueOf(rules().get('name')) + ': ' + String.join(parts, ', ') + '. ' + res.currencyCode + ' ' +
            res.total.setScale(2).format() + '.';
        return res;
    }

    private static Map<String, Object> adapterFor(Map<String, String> sel) {
        for (Object o : (List<Object>) rules().get('adapters')) {
            Map<String, Object> ad = (Map<String, Object>) o;
            if (whenMatches((Map<String, Object>) ad.get('when'), sel)) {
                return ad;
            }
        }
        return null;
    }

    private static Boolean whenMatches(Map<String, Object> cond, Map<String, String> sel) {
        for (String k : cond.keySet()) {
            if (k == 'any_of') {
                Boolean anyOk = false;
                for (Object alt : (List<Object>) cond.get(k)) {
                    if (whenMatches((Map<String, Object>) alt, sel)) {
                        anyOk = true;
                    }
                }
                if (!anyOk) {
                    return false;
                }
            } else if (!strings(cond.get(k)).contains(sel.get(k))) {
                return false;
            }
        }
        return true;
    }
}
