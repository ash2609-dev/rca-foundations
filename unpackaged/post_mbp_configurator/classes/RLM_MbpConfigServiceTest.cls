@IsTest
private class RLM_MbpConfigServiceTest {
    private static Quote cart() {
        Quote q = new Quote(Name = RLM_MbpCartStore.CART_PREFIX + RLM_MbpRcaTestSupport.TOKEN);
        insert q;
        return q;
    }

    private static RLM_MbpRcaTestSupport.Router router(Id quoteId) {
        RLM_MbpRcaTestSupport.Router r = new RLM_MbpRcaTestSupport.Router();
        r.quoteId = quoteId;
        return r;
    }

    @IsTest
    static void firstPaintShowsWhatProductDiscoveryOffersAndWhatRevenueCloudPriced() {
        Quote q = cart();
        Test.startTest(); // the cart is written first; a callout may not follow uncommitted work in the same transaction
        RLM_MbpRcaTestSupport.Router r = router(q.Id);
        RLM_MbpRcaTestSupport.seam(r, RLM_MbpRcaTestSupport.defaults());
        RLM_MbpConfigService.Result res = RLM_MbpConfigService.getModel();

        // Product Discovery supplied the attributes, grouped by Revenue Cloud's own categories, in its own order.
        System.assertEquals(new List<String>{ 'screen_size', 'chip', 'unified_memory', 'storage' }, keys(res));
        System.assertEquals('Display and Design', res.attributes[0].step);
        System.assertEquals('Performance', res.attributes[1].step);
        System.assertEquals('Memory and Storage', res.attributes[2].step);
        System.assertEquals(2, res.attributes[1].options.size());
        // The cart is the Revenue Cloud quote, and the price is the quote's.
        System.assertEquals(String.valueOf(q.Id), res.cartId);
        System.assertEquals(RLM_MbpRcaTestSupport.TOKEN, res.cartToken);
        System.assertEquals('14-inch', res.selection.get('screen_size'));
        System.assertEquals(2000, res.basePrice);
        System.assertEquals(2000, res.total);
        System.assertEquals('70W USB-C Power Adapter', res.adapter);
        System.assertEquals('MBP-ADP-70', res.adapterSku);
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
        System.assert(r.bodies[1].contains(RLM_MbpCartStore.CART_PREFIX + RLM_MbpRcaTestSupport.TOKEN));
        System.assertEquals('/connect/cpq/configurator/actions/configure', r.paths[2]);
        System.assertEquals(3, r.paths.size());
    }

    @IsTest
    static void choosingSendsAnAttributePatchAndShowsWhatRevenueCloudSaved() {
        Quote q = cart();
        Test.startTest(); // the cart is written first; a callout may not follow uncommitted work in the same transaction
        RLM_MbpRcaTestSupport.Router r = router(q.Id);
        r.afterPatch = RLM_MbpRcaTestSupport.maxChip();
        RLM_MbpRcaTestSupport.seam(r, RLM_MbpRcaTestSupport.defaults());
        RLM_MbpConfigService.Result res = RLM_MbpConfigService.choose(q.Id, RLM_MbpRcaTestSupport.TOKEN, 'chip', 'M5 Max');

        System.assertEquals('M5 Max', res.selection.get('chip'));
        System.assertEquals(2600, res.total);
        System.assertEquals(1, res.lines.size());
        System.assertEquals('Chip', res.lines[0].label);
        System.assertEquals(600, res.lines[0].amount);
        System.assertEquals('MBP-PRC-CHIP', res.lines[0].sku);
        System.assertEquals(600, res.attributes[1].options[1].premium);
        System.assertEquals('96W USB-C Power Adapter', res.adapter);
        // Memory and storage were moved by the constraint model, not by this class; the page is told.
        System.assertEquals(new List<String>{ 'Storage changed to 2TB', 'Unified Memory changed to 48GB' }, sorted(res.changes));
        String patch = '';
        for (String b : r.bodies) {
            patch += b.contains('"PATCH"') ? b : '';
        }
        System.assert(patch.contains('"method":"PATCH"'));
        System.assert(patch.contains(String.valueOf(RLM_MbpRcaTestSupport.ROOT_LINE)));
        System.assert(patch.contains(String.valueOf(RLM_MbpRcaTestSupport.V_MAX)));
        System.assert(patch.contains('"AttributeValue":"M5 Max"'));
    }

    @IsTest
    static void aChoiceAlreadyInPlaceSendsNothing() {
        Quote q = cart();
        Test.startTest(); // the cart is written first; a callout may not follow uncommitted work in the same transaction
        RLM_MbpRcaTestSupport.Router r = router(q.Id);
        RLM_MbpRcaTestSupport.seam(r, RLM_MbpRcaTestSupport.defaults());
        RLM_MbpConfigService.choose(q.Id, RLM_MbpRcaTestSupport.TOKEN, 'chip', 'M5 Pro');
        for (String p : r.paths) {
            System.assert(!p.contains('/place'), 'no Place call expected');
        }
    }

    @IsTest
    static void aCartOpensOnlyWithItsOwnToken() {
        Quote q = cart();
        Test.startTest(); // the cart is written first; a callout may not follow uncommitted work in the same transaction
        RLM_MbpRcaTestSupport.seam(router(q.Id), RLM_MbpRcaTestSupport.defaults());
        for (String token : new List<String>{ null, '', 'short', 'ffffffffffffffffffffffffffffffff', RLM_MbpRcaTestSupport.TOKEN.toUpperCase() }) {
            try {
                RLM_MbpConfigService.choose(q.Id, token, 'chip', 'M5 Max');
                System.assert(false, 'expected a refusal for ' + token);
            } catch (RLM_MbpConfigService.ConfigException e) {
                System.assert(e.getMessage().contains('session'));
            }
        }
        try {
            RLM_MbpConfigService.choose('not-an-id', RLM_MbpRcaTestSupport.TOKEN, 'chip', 'M5 Max');
            System.assert(false, 'expected a refusal');
        } catch (RLM_MbpConfigService.ConfigException e) {
            System.assert(e.getMessage().contains('session'));
        }
    }

    @IsTest
    static void unknownOptionsAreRejected() {
        Quote q = cart();
        Test.startTest(); // the cart is written first; a callout may not follow uncommitted work in the same transaction
        RLM_MbpRcaTestSupport.seam(router(q.Id), RLM_MbpRcaTestSupport.defaults());
        try {
            RLM_MbpConfigService.choose(q.Id, RLM_MbpRcaTestSupport.TOKEN, 'colour', 'Pink');
            System.assert(false, 'expected an error');
        } catch (RLM_MbpConfigService.ConfigException e) {
            System.assert(e.getMessage().contains('Unknown option'));
        }
        try {
            RLM_MbpConfigService.choose(q.Id, RLM_MbpRcaTestSupport.TOKEN, 'chip', 'M9');
            System.assert(false, 'expected an error');
        } catch (RLM_MbpConfigService.ConfigException e) {
            System.assert(e.getMessage().contains('not an option'));
        }
    }

    @IsTest
    static void whenRevenueCloudChangesARequestedValueTheResultSaysSo() {
        Quote q = cart();
        Test.startTest(); // the cart is written first; a callout may not follow uncommitted work in the same transaction
        RLM_MbpRcaTestSupport.Router r = router(q.Id);
        // The caller asks for M5 Max, but the saved cart stays on M5 Pro (the model refused the combination).
        RLM_MbpRcaTestSupport.seam(r, RLM_MbpRcaTestSupport.defaults());
        RLM_MbpConfigService.Result res = RLM_MbpConfigService.evaluate(new Map<String, String>{ 'chip' => 'M5 Max' });
        System.assertEquals(false, res.valid);
        System.assertEquals(new List<String>{ 'Chip changed to M5 Pro' }, res.changes);
    }

    @IsTest
    static void pricingForTheAgentLeavesNoCartBehind() {
        Quote q = cart();
        Test.startTest(); // the cart is written first; a callout may not follow uncommitted work in the same transaction
        RLM_MbpRcaTestSupport.Router r = router(q.Id);
        r.afterPatch = RLM_MbpRcaTestSupport.maxChip();
        RLM_MbpRcaTestSupport.seam(r, RLM_MbpRcaTestSupport.defaults());
        RLM_MbpConfigService.Result res = RLM_MbpConfigService.evaluate(new Map<String, String>{ 'chip' => 'M5 Max' }, false);
        System.assertEquals(2600, res.total);
        System.assertEquals(null, res.cartId);
        System.assertEquals(null, res.cartToken);
        RLM_MbpConfigService.cleanUp();
        System.assertEquals(0, [SELECT COUNT() FROM Quote WHERE Id = :q.Id]);
    }

    @IsTest
    static void aRefusedPlaceIsReportedPlainly() {
        Quote q = cart();
        Test.startTest(); // the cart is written first; a callout may not follow uncommitted work in the same transaction
        RLM_MbpRcaTestSupport.Router r = router(q.Id);
        r.placeSucceeds = false;
        RLM_MbpRcaTestSupport.seam(r, RLM_MbpRcaTestSupport.defaults());
        try {
            RLM_MbpConfigService.getModel();
            System.assert(false, 'expected an error');
        } catch (RLM_MbpConfigService.ConfigException e) {
            System.assert(!e.getMessage().contains('constraint refused'), 'the API wording is logged, not shown');
        }
        // Nothing was created (Place refused the create), so there is nothing to clean up.
        RLM_MbpConfigService.cleanUp();
    }

    @IsTest
    static void withoutUiTreatmentsEveryOptionIsOfferedAndRulesStillRunOnEveryChange() {
        Quote q = cart();
        Test.startTest(); // the cart is written first; a callout may not follow uncommitted work in the same transaction
        RLM_MbpRcaTestSupport.Router r = router(q.Id);
        r.configureFails = true;
        RLM_MbpRcaTestSupport.seam(r, RLM_MbpRcaTestSupport.defaults());
        RLM_MbpConfigService.Result res = RLM_MbpConfigService.getModel();
        System.assertEquals(true, res.attributes[1].options[1].compatible);
    }

    @IsTest
    static void recommendUsesTheSmallestOptionThatMeetsTheNeedAndRespectsTheBudget() {
        Quote q = cart();
        Test.startTest(); // the cart is written first; a callout may not follow uncommitted work in the same transaction
        RLM_MbpRcaTestSupport.Router r = router(q.Id);
        RLM_MbpRcaTestSupport.seam(r, RLM_MbpRcaTestSupport.defaults());
        RLM_MbpConfigService.Requirements req = new RLM_MbpConfigService.Requirements();
        req.minMemoryGb = 40;
        req.minStorageTb = 2;
        req.maxBudget = 1500;
        System.assertEquals(null, RLM_MbpConfigService.recommend(req), 'over budget');
        System.assert(String.join(r.bodies, ' ').contains('"AttributeValue":"48GB"'), '48GB is the smallest memory of 40GB or more');

        req.maxBudget = null;
        req.minMemoryGb = 128;
        System.assertEquals(null, RLM_MbpConfigService.recommend(req), 'no such memory');

        req = new RLM_MbpConfigService.Requirements();
        req.goal = 'performance';
        r.afterPatch = RLM_MbpRcaTestSupport.maxChip();
        System.assertEquals('M5 Max', RLM_MbpConfigService.recommend(req).selection.get('chip'));
    }

    @IsTest
    static void presetsAreOnlyValues() {
        System.assert(!RLM_MbpConfigService.presets().isEmpty());
        for (Map<String, String> p : RLM_MbpConfigService.presets()) {
            System.assert(!p.containsKey('price') && !p.containsKey('total'));
        }
    }

    @IsTest
    static void controllerWrapsErrorsForTheVisitor() {
        Quote q = cart();
        Test.startTest(); // the cart is written first; a callout may not follow uncommitted work in the same transaction
        RLM_MbpRcaTestSupport.Router r = router(q.Id);
        RLM_MbpRcaTestSupport.seam(r, RLM_MbpRcaTestSupport.defaults());
        System.assertEquals(2000, RLM_MbpConfiguratorController.getModel().total);
        System.assertEquals(2000, RLM_MbpConfiguratorController.evaluate(new Map<String, String>()).total);
        System.assertEquals(2000, RLM_MbpConfiguratorController.choose(q.Id, RLM_MbpRcaTestSupport.TOKEN, 'chip', 'M5 Pro').total);
        System.assert(!RLM_MbpConfiguratorController.getPresets().isEmpty());
        try {
            RLM_MbpConfiguratorController.choose(q.Id, 'bad', 'chip', 'M5 Pro');
            System.assert(false, 'expected an error');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('session'));
        }
        // A service outage is logged, and the visitor sees a plain message.
        r.failStatus = 503;
        try {
            RLM_MbpConfiguratorController.getModel();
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
        RLM_MbpRcaTestSupport.Router r = router(q.Id);
        r.afterPatch = RLM_MbpRcaTestSupport.maxChip();
        RLM_MbpRcaTestSupport.seam(r, RLM_MbpRcaTestSupport.defaults());
        RLM_AI_MbpConfiguratorAction.Request req = new RLM_AI_MbpConfiguratorAction.Request();
        req.chip = 'M5 Max';
        RLM_AI_MbpConfiguratorAction.Response priced = RLM_AI_MbpConfiguratorAction.configure(new List<RLM_AI_MbpConfiguratorAction.Request>{ req })[0];
        System.assertEquals(true, priced.found);
        System.assertEquals(2600, priced.totalPrice);
        System.assert(priced.breakdown.contains('Chip: M5 Max (+600'));
        System.assert(priced.configurationJson.contains('M5 Max'));
        System.assertEquals('96W USB-C Power Adapter', priced.powerAdapter);

        req = new RLM_AI_MbpConfiguratorAction.Request();
        req.mode = 'recommend';
        req.maxBudget = 100;
        System.assertEquals(false, RLM_AI_MbpConfiguratorAction.configure(new List<RLM_AI_MbpConfiguratorAction.Request>{ req })[0].found);

        r.failStatus = 500;
        req = new RLM_AI_MbpConfiguratorAction.Request();
        RLM_AI_MbpConfiguratorAction.Response failed = RLM_AI_MbpConfiguratorAction.configure(new List<RLM_AI_MbpConfiguratorAction.Request>{ req })[0];
        System.assertEquals(false, failed.found);
    }

    @IsTest
    static void theApiClientReportsFailuresAndListAnswers() {
        RLM_MbpRcaTestSupport.Router r = new RLM_MbpRcaTestSupport.Router();
        Test.setMock(HttpCalloutMock.class, r);
        r.failStatus = 500;
        try {
            RLM_MbpRcaClient.post('/connect/cpq/products/x', new Map<String, Object>());
            System.assert(false, 'expected an error');
        } catch (RLM_MbpRcaClient.RcaException e) {
            System.assert(e.getMessage().contains('500') && e.getMessage().contains('boom'));
        }
        r.failStatus = null;
        r.orderId = '801WU00002PnRSjYAN';
        Map<String, Object> out = RLM_MbpRcaClient.post('/actions/standard/createOrdersFromQuote', new Map<String, Object>());
        System.assertEquals(1, ((List<Object>) out.get('results')).size());
        System.assertEquals('x', RLM_MbpRcaClient.firstMessage('x'));
        System.assert(RLM_MbpRcaClient.firstMessage(new Map<String, Object>{ 'a' => 1 }).contains('"a"'));
    }

    // ---- helpers ------------------------------------------------------------------------------------

    private static List<String> keys(RLM_MbpConfigService.Result res) {
        List<String> out = new List<String>();
        for (RLM_MbpConfigService.Attr a : res.attributes) {
            out.add(a.key);
        }
        return out;
    }

    private static List<String> sorted(List<String> values) {
        values.sort();
        return values;
    }
}
