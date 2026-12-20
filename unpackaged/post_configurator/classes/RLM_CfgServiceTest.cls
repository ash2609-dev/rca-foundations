@IsTest
private class RLM_CfgServiceTest {
    private static Quote cart() {
        Quote q = new Quote(Name = RLM_CfgCartStore.CART_PREFIX + RLM_CfgRcaTestSupport.TOKEN);
        insert q;
        return q;
    }

    private static RLM_CfgRcaTestSupport.Router router(Id quoteId) {
        RLM_CfgRcaTestSupport.Router r = new RLM_CfgRcaTestSupport.Router();
        r.quoteId = quoteId;
        return r;
    }

    @IsTest
    static void firstPaintShowsWhatProductDiscoveryOffersAndWhatRevenueCloudPriced() {
        Quote q = cart();
        Test.startTest(); // the cart is written first; a callout may not follow uncommitted work in the same transaction
        RLM_CfgRcaTestSupport.Router r = router(q.Id);
        RLM_CfgRcaTestSupport.seam(r, RLM_CfgRcaTestSupport.defaults());
        RLM_CfgService.Result res = RLM_CfgService.getModel(RLM_CfgRcaTestSupport.CODE);

        // Product Discovery supplied the attributes, grouped by Revenue Cloud's own categories, in its own order.
        System.assertEquals(new List<String>{ 'screen_size', 'chip', 'unified_memory', 'storage' }, keys(res));
        System.assertEquals('Display and Design', res.attributes[0].step);
        System.assertEquals('Performance', res.attributes[1].step);
        System.assertEquals('Memory and Storage', res.attributes[2].step);
        System.assertEquals(2, res.attributes[1].options.size());
        // The cart is the Revenue Cloud quote, and the price is the quote's.
        System.assertEquals(String.valueOf(q.Id), res.cartId);
        System.assertEquals(RLM_CfgRcaTestSupport.TOKEN, res.cartToken);
        System.assertEquals('14-inch', res.selection.get('screen_size'));
        System.assertEquals(2000, res.basePrice);
        System.assertEquals(2000, res.total);
        System.assertEquals('70W USB-C Power Adapter', res.extras[0].label);
        System.assertEquals('MBP-ADP-70', res.extras[0].sku);
        // The wording comes from the profile, not from the service.
        System.assertEquals('MacBook Pro', res.profile.label);
        System.assertEquals('In the box', res.profile.extrasLabel);
        System.assertEquals('The silicon that does the work.', res.profile.stepHints.get('Performance'));
        System.assert(res.summary.startsWith('MacBook Pro with PROLED XDR display: '));
        System.assert(res.valid);
        // The constraint model's uiTreatments decide which options are flagged; the selected one never is.
        System.assertEquals(false, res.attributes[1].options[1].compatible);
        System.assertEquals(true, res.attributes[1].options[0].compatible);
        System.assertEquals(0, res.attributes[1].options[0].premium);
        System.assertEquals(null, res.attributes[1].options[1].premium);
        // Nothing but Revenue Cloud API calls: discovery, Place (create), configure (uiTreatments).
        System.assert(r.paths[0].startsWith('/connect/cpq/products/01tWU00000Xjr1xYAB'));
        System.assertEquals('/connect/rev/sales-transaction/actions/place', r.paths[1]);
        System.assert(r.bodies[1].contains('"configurationMethod":"Force"'));
        System.assert(r.bodies[1].contains('"pricingPref":"System"'));
        System.assert(r.bodies[1].contains(RLM_CfgCartStore.CART_PREFIX + RLM_CfgRcaTestSupport.TOKEN));
        System.assertEquals('/connect/cpq/configurator/actions/configure', r.paths[2]);
        System.assertEquals(3, r.paths.size());
    }

    @IsTest
    static void choosingSendsAnAttributePatchAndShowsWhatRevenueCloudSaved() {
        Quote q = cart();
        Test.startTest(); // the cart is written first; a callout may not follow uncommitted work in the same transaction
        RLM_CfgRcaTestSupport.Router r = router(q.Id);
        r.afterPatch = RLM_CfgRcaTestSupport.maxChip();
        RLM_CfgRcaTestSupport.seam(r, RLM_CfgRcaTestSupport.defaults());
        RLM_CfgService.Result res = RLM_CfgService.choose(q.Id, RLM_CfgRcaTestSupport.TOKEN, 'chip', 'M5 Max');

        System.assertEquals('M5 Max', res.selection.get('chip'));
        System.assertEquals(2600, res.total);
        System.assertEquals(1, res.lines.size());
        System.assertEquals('Chip', res.lines[0].label);
        System.assertEquals(600, res.lines[0].amount);
        System.assertEquals('MBP-PRC-CHIP', res.lines[0].sku);
        System.assertEquals(600, res.attributes[1].options[1].premium);
        System.assertEquals('96W USB-C Power Adapter', res.extras[0].label);
        // Memory and storage were moved by the constraint model, not by this class; the page is told.
        System.assertEquals(new List<String>{ 'Storage changed to 2TB', 'Unified Memory changed to 48GB' }, sorted(res.changes));
        String patch = '';
        for (String b : r.bodies) {
            patch += b.contains('"PATCH"') ? b : '';
        }
        System.assert(patch.contains('"method":"PATCH"'));
        System.assert(patch.contains(String.valueOf(RLM_CfgRcaTestSupport.ROOT_LINE)));
        System.assert(patch.contains(String.valueOf(RLM_CfgRcaTestSupport.V_MAX)));
        System.assert(patch.contains('"AttributeValue":"M5 Max"'));
    }

    @IsTest
    static void aChoiceAlreadyInPlaceSendsNothing() {
        Quote q = cart();
        Test.startTest(); // the cart is written first; a callout may not follow uncommitted work in the same transaction
        RLM_CfgRcaTestSupport.Router r = router(q.Id);
        RLM_CfgRcaTestSupport.seam(r, RLM_CfgRcaTestSupport.defaults());
        RLM_CfgService.choose(q.Id, RLM_CfgRcaTestSupport.TOKEN, 'chip', 'M5 Pro');
        for (String p : r.paths) {
            System.assert(!p.contains('/place'), 'no Place call expected');
        }
    }

    @IsTest
    static void aCartOpensOnlyWithItsOwnToken() {
        Quote q = cart();
        Test.startTest(); // the cart is written first; a callout may not follow uncommitted work in the same transaction
        RLM_CfgRcaTestSupport.seam(router(q.Id), RLM_CfgRcaTestSupport.defaults());
        for (String token : new List<String>{ null, '', 'short', 'ffffffffffffffffffffffffffffffff', RLM_CfgRcaTestSupport.TOKEN.toUpperCase() }) {
            try {
                RLM_CfgService.choose(q.Id, token, 'chip', 'M5 Max');
                System.assert(false, 'expected a refusal for ' + token);
            } catch (RLM_CfgService.ConfigException e) {
                System.assert(e.getMessage().contains('session'));
            }
        }
        try {
            RLM_CfgService.choose('not-an-id', RLM_CfgRcaTestSupport.TOKEN, 'chip', 'M5 Max');
            System.assert(false, 'expected a refusal');
        } catch (RLM_CfgService.ConfigException e) {
            System.assert(e.getMessage().contains('session'));
        }
    }

    @IsTest
    static void unknownOptionsAreRejected() {
        Quote q = cart();
        Test.startTest(); // the cart is written first; a callout may not follow uncommitted work in the same transaction
        RLM_CfgRcaTestSupport.seam(router(q.Id), RLM_CfgRcaTestSupport.defaults());
        try {
            RLM_CfgService.choose(q.Id, RLM_CfgRcaTestSupport.TOKEN, 'colour', 'Pink');
            System.assert(false, 'expected an error');
        } catch (RLM_CfgService.ConfigException e) {
            System.assert(e.getMessage().contains('Unknown option'));
        }
        try {
            RLM_CfgService.choose(q.Id, RLM_CfgRcaTestSupport.TOKEN, 'chip', 'M9');
            System.assert(false, 'expected an error');
        } catch (RLM_CfgService.ConfigException e) {
            System.assert(e.getMessage().contains('not an option'));
        }
    }

    @IsTest
    static void whenRevenueCloudChangesARequestedValueTheResultSaysSo() {
        Quote q = cart();
        Test.startTest(); // the cart is written first; a callout may not follow uncommitted work in the same transaction
        RLM_CfgRcaTestSupport.Router r = router(q.Id);
        // The caller asks for M5 Max, but the saved cart stays on M5 Pro (the model refused the combination).
        RLM_CfgRcaTestSupport.seam(r, RLM_CfgRcaTestSupport.defaults());
        RLM_CfgService.Result res = RLM_CfgService.evaluate(RLM_CfgRcaTestSupport.CODE, new Map<String, String>{ 'chip' => 'M5 Max' });
        System.assertEquals(false, res.valid);
        System.assertEquals(new List<String>{ 'Chip changed to M5 Pro' }, res.changes);
    }

    @IsTest
    static void pricingForTheAgentLeavesNoCartBehind() {
        Quote q = cart();
        Test.startTest(); // the cart is written first; a callout may not follow uncommitted work in the same transaction
        RLM_CfgRcaTestSupport.Router r = router(q.Id);
        r.afterPatch = RLM_CfgRcaTestSupport.maxChip();
        RLM_CfgRcaTestSupport.seam(r, RLM_CfgRcaTestSupport.defaults());
        RLM_CfgService.Result res = RLM_CfgService.evaluate(RLM_CfgRcaTestSupport.CODE, new Map<String, String>{ 'chip' => 'M5 Max' }, false);
        System.assertEquals(2600, res.total);
        System.assertEquals(null, res.cartId);
        System.assertEquals(null, res.cartToken);
        RLM_CfgService.cleanUp();
        System.assertEquals(0, [SELECT COUNT() FROM Quote WHERE Id = :q.Id]);
    }

    @IsTest
    static void aRefusedPlaceIsReportedPlainly() {
        Quote q = cart();
        Test.startTest(); // the cart is written first; a callout may not follow uncommitted work in the same transaction
        RLM_CfgRcaTestSupport.Router r = router(q.Id);
        r.placeSucceeds = false;
        RLM_CfgRcaTestSupport.seam(r, RLM_CfgRcaTestSupport.defaults());
        try {
            RLM_CfgService.getModel(RLM_CfgRcaTestSupport.CODE);
            System.assert(false, 'expected an error');
        } catch (RLM_CfgService.ConfigException e) {
            System.assert(!e.getMessage().contains('constraint refused'), 'the API wording is logged, not shown');
        }
        // Nothing was created (Place refused the create), so there is nothing to clean up.
        RLM_CfgService.cleanUp();
    }

    @IsTest
    static void withoutUiTreatmentsEveryOptionIsOfferedAndRulesStillRunOnEveryChange() {
        Quote q = cart();
        Test.startTest(); // the cart is written first; a callout may not follow uncommitted work in the same transaction
        RLM_CfgRcaTestSupport.Router r = router(q.Id);
        r.configureFails = true;
        RLM_CfgRcaTestSupport.seam(r, RLM_CfgRcaTestSupport.defaults());
        RLM_CfgService.Result res = RLM_CfgService.getModel(RLM_CfgRcaTestSupport.CODE);
        System.assertEquals(true, res.attributes[1].options[1].compatible);
    }

    @IsTest
    static void recommendUsesTheSmallestOptionThatMeetsTheNeedAndRespectsTheBudget() {
        Quote q = cart();
        Test.startTest(); // the cart is written first; a callout may not follow uncommitted work in the same transaction
        RLM_CfgRcaTestSupport.Router r = router(q.Id);
        RLM_CfgRcaTestSupport.seam(r, RLM_CfgRcaTestSupport.defaults());
        RLM_CfgService.Requirements req = new RLM_CfgService.Requirements();
        req.minimums.put('unified_memory', 40);
        req.minimums.put('Storage', 2);
        req.maxBudget = 1500;
        System.assertEquals(null, RLM_CfgService.recommend(RLM_CfgRcaTestSupport.CODE, req), 'over budget');
        System.assert(String.join(r.bodies, ' ').contains('"AttributeValue":"48GB"'), '48GB is the smallest memory of 40GB or more');

        req.maxBudget = null;
        req.minimums.put('unified_memory', 128);
        System.assertEquals(null, RLM_CfgService.recommend(RLM_CfgRcaTestSupport.CODE, req), 'no such memory');

        req = new RLM_CfgService.Requirements();
        req.goal = 'performance';
        r.afterPatch = RLM_CfgRcaTestSupport.maxChip();
        System.assertEquals('M5 Max', RLM_CfgService.recommend(RLM_CfgRcaTestSupport.CODE, req).selection.get('chip'));
    }

    @IsTest
    static void presetsAreOnlyValues() {
        RLM_CfgRcaTestSupport.seam(new RLM_CfgRcaTestSupport.Router(), new List<RLM_CfgCartStore.LineRow>());
        RLM_CfgProfile.Info info = RLM_CfgCartStore.root(RLM_CfgRcaTestSupport.CODE).profile;
        System.assertEquals(2, info.presets.size());
        for (Map<String, String> p : info.presets) {
            System.assert(!p.containsKey('price') && !p.containsKey('total'));
        }
    }

    @IsTest
    static void controllerWrapsErrorsForTheVisitor() {
        Quote q = cart();
        Test.startTest(); // the cart is written first; a callout may not follow uncommitted work in the same transaction
        RLM_CfgRcaTestSupport.Router r = router(q.Id);
        RLM_CfgRcaTestSupport.seam(r, RLM_CfgRcaTestSupport.defaults());
        System.assertEquals(2000, RLM_CfgController.getModel(RLM_CfgRcaTestSupport.CODE).total);
        System.assertEquals(2000, RLM_CfgController.evaluate(RLM_CfgRcaTestSupport.CODE, new Map<String, String>()).total);
        System.assertEquals(2000, RLM_CfgController.choose(q.Id, RLM_CfgRcaTestSupport.TOKEN, 'chip', 'M5 Pro').total);
        try {
            RLM_CfgController.choose(q.Id, 'bad', 'chip', 'M5 Pro');
            System.assert(false, 'expected an error');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('session'));
        }
        // A service outage is logged, and the visitor sees a plain message.
        r.failStatus = 503;
        try {
            RLM_CfgController.getModel(RLM_CfgRcaTestSupport.CODE);
            System.assert(false, 'expected an error');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('pricing service'));
            System.assert(!e.getMessage().contains('boom'));
        }
    }

    @IsTest
    static void agentActionPricesRecommendsAndReportsFailure() {
        Quote q = cart();
        Test.startTest(); // the cart is written first; a callout may not follow uncommitted work in the same transaction
        RLM_CfgRcaTestSupport.Router r = router(q.Id);
        r.afterPatch = RLM_CfgRcaTestSupport.maxChip();
        RLM_CfgRcaTestSupport.seam(r, RLM_CfgRcaTestSupport.defaults());
        RLM_AI_CfgPriceAction.Request req = new RLM_AI_CfgPriceAction.Request();
        req.productCode = RLM_CfgRcaTestSupport.CODE;
        req.choices = 'Chip=m5 max';
        RLM_AI_CfgPriceAction.Response priced = RLM_AI_CfgPriceAction.configure(new List<RLM_AI_CfgPriceAction.Request>{ req })[0];
        System.assertEquals(true, priced.found);
        System.assertEquals(2600, priced.totalPrice);
        System.assert(priced.breakdown.contains('Chip: M5 Max (+600'));
        System.assert(priced.configurationJson.contains('M5 Max'));
        System.assertEquals('96W USB-C Power Adapter', priced.includedItems);

        req = new RLM_AI_CfgPriceAction.Request();
        req.productCode = RLM_CfgRcaTestSupport.CODE;
        req.mode = 'recommend';
        req.maxBudget = 100;
        System.assertEquals(false, RLM_AI_CfgPriceAction.configure(new List<RLM_AI_CfgPriceAction.Request>{ req })[0].found);

        r.failStatus = 500;
        req = new RLM_AI_CfgPriceAction.Request();
        req.productCode = RLM_CfgRcaTestSupport.CODE;
        RLM_AI_CfgPriceAction.Response failed = RLM_AI_CfgPriceAction.configure(new List<RLM_AI_CfgPriceAction.Request>{ req })[0];
        System.assertEquals(false, failed.found);
    }

    @IsTest
    static void aProductWithNoProfileStillWorksWithNeutralWording() {
        Quote q = cart();
        Test.startTest(); // the cart is written first; a callout may not follow uncommitted work in the same transaction
        RLM_CfgRcaTestSupport.Router r = router(q.Id);
        RLM_CfgRcaTestSupport.seam(r, RLM_CfgRcaTestSupport.defaults());
        // No profile record for this product: its own name is the label, keys keep the full developer name, nothing is preset.
        RLM_CfgProfile.recordsOverride = new List<RLM_ConfiguratorProfile__mdt>();
        RLM_CfgCartStore.rootOverride.profile = RLM_CfgProfile.forProduct('NEW-PHONE', 'Phone X');
        RLM_CfgService.Result res = RLM_CfgService.getModel('NEW-PHONE');
        System.assertEquals('Phone X', res.profile.label);
        System.assertEquals('Build your Phone X', res.profile.heading);
        System.assertEquals('Also included', res.profile.extrasLabel);
        System.assert(res.profile.presets.isEmpty() && res.profile.stepHints.isEmpty());
        System.assert(res.summary.startsWith('Phone X: '));
        System.assertEquals('mbp_screen_size', res.attributes[0].key);
        // The service still finds attributes by label, and options ignoring case and punctuation.
        System.assertEquals(2000, RLM_CfgService.choose(q.Id, RLM_CfgRcaTestSupport.TOKEN, 'Screen Size', '14 INCH').total);
    }

    @IsTest
    static void aPageLinkWithUnknownPartsStillOpensThePage() {
        Quote q = cart();
        Test.startTest(); // the cart is written first; a callout may not follow uncommitted work in the same transaction
        RLM_CfgRcaTestSupport.Router r = router(q.Id);
        RLM_CfgRcaTestSupport.seam(r, RLM_CfgRcaTestSupport.defaults());
        RLM_CfgService.Result res = RLM_CfgController.evaluate(RLM_CfgRcaTestSupport.CODE, new Map<String, String>{ 'utm_source' => 'mail', 'chip' => 'Zzz' });
        System.assertEquals(2000, res.total);
        System.assert(res.valid);
    }

    @IsTest
    static void badProfileJsonIsDroppedAndTheProfileFallsBackToDefaults() {
        RLM_ConfiguratorProfile__mdt rec = RLM_CfgRcaTestSupport.profileRecord();
        rec.StepHints__c = '{not json';
        rec.Presets__c = 'also not json';
        rec.ProductLabel__c = null;
        RLM_CfgProfile.recordsOverride = new List<RLM_ConfiguratorProfile__mdt>{ rec };
        RLM_CfgProfile.Info i = RLM_CfgProfile.forProduct(RLM_CfgRcaTestSupport.CODE, 'Laptop');
        System.assert(i.stepHints.isEmpty() && i.presets.isEmpty());
        System.assertEquals('Laptop', i.label);
        System.assertEquals('Configurator', RLM_CfgProfile.forProduct('x', 'Configurator').label);
    }

    @IsTest
    static void actionTextIsParsedIntoPairs() {
        Map<String, String> p = RLM_AI_CfgPriceAction.pairs('Screen size=16-inch; Storage: 2TB;\n ;bad;=x;y=');
        System.assertEquals(2, p.size());
        System.assertEquals('16-inch', p.get('Screen size'));
        System.assertEquals('2TB', p.get('Storage'));
        System.assert(RLM_AI_CfgPriceAction.pairs(null).isEmpty());
    }

    @IsTest
    static void describeListsTheChoicesAndUnknownAttributesAreRefusedInPlainWords() {
        Quote q = cart();
        Test.startTest(); // the cart is written first; a callout may not follow uncommitted work in the same transaction
        RLM_CfgRcaTestSupport.Router r = router(q.Id);
        RLM_CfgRcaTestSupport.seam(r, RLM_CfgRcaTestSupport.defaults());
        RLM_AI_CfgDescribeAction.Request d = new RLM_AI_CfgDescribeAction.Request();
        d.productCode = RLM_CfgRcaTestSupport.CODE;
        RLM_AI_CfgDescribeAction.Response out = RLM_AI_CfgDescribeAction.describe(new List<RLM_AI_CfgDescribeAction.Request>{ d })[0];
        System.assertEquals(true, out.found);
        System.assertEquals('MacBook Pro', out.productLabel);
        System.assert(out.choices.contains('Chip: M5 Pro, M5 Max'));

        try {
            RLM_CfgService.evaluate(RLM_CfgRcaTestSupport.CODE, new Map<String, String>{ 'chip' => 'M9' }, false);
            System.assert(false, 'expected an error');
        } catch (RLM_CfgService.ConfigException e) {
            System.assertEquals('M9 is not an option for Chip', e.getMessage());
        }
        RLM_AI_CfgPriceAction.Request req = new RLM_AI_CfgPriceAction.Request();
        req.productCode = RLM_CfgRcaTestSupport.CODE;
        req.choices = 'Colour=Red';
        RLM_AI_CfgPriceAction.Response bad = RLM_AI_CfgPriceAction.configure(new List<RLM_AI_CfgPriceAction.Request>{ req })[0];
        System.assertEquals(false, bad.found);
        System.assertEquals('Unknown option: Colour', bad.summary);

    }

    @IsTest
    static void theApiClientReportsFailuresAndListAnswers() {
        RLM_CfgRcaTestSupport.Router r = new RLM_CfgRcaTestSupport.Router();
        Test.setMock(HttpCalloutMock.class, r);
        r.failStatus = 500;
        try {
            RLM_CfgRcaClient.post('/connect/cpq/products/x', new Map<String, Object>());
            System.assert(false, 'expected an error');
        } catch (RLM_CfgRcaClient.RcaException e) {
            System.assert(e.getMessage().contains('500') && e.getMessage().contains('boom'));
        }
        r.failStatus = null;
        r.orderId = '801WU00002PnRSjYAN';
        Map<String, Object> out = RLM_CfgRcaClient.post('/actions/standard/createOrdersFromQuote', new Map<String, Object>());
        System.assertEquals(1, ((List<Object>) out.get('results')).size());
        System.assertEquals('x', RLM_CfgRcaClient.firstMessage('x'));
        System.assert(RLM_CfgRcaClient.firstMessage(new Map<String, Object>{ 'a' => 1 }).contains('"a"'));
    }

    // ---- helpers ------------------------------------------------------------------------------------

    private static List<String> keys(RLM_CfgService.Result res) {
        List<String> out = new List<String>();
        for (RLM_CfgService.Attr a : res.attributes) {
            out.add(a.key);
        }
        return out;
    }

    private static List<String> sorted(List<String> values) {
        values.sort();
        return values;
    }
}
