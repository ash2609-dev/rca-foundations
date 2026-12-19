@IsTest
private class RLM_MbpConfigServiceTest {
    private static void prices() {
        RLM_MbpConfigService.usePrices(2000, new Map<String, Decimal>{
            'screen_size|16-inch' => 400, 'chip|M5 Max' => 600, 'cpu_cores|18-core' => 200, 'gpu_cores|20-core' => 200,
            'gpu_cores|32-core' => 300, 'gpu_cores|40-core' => 600, 'unified_memory|36GB' => 200, 'unified_memory|48GB' => 400,
            'unified_memory|64GB' => 800, 'unified_memory|128GB' => 1800, 'storage|2TB' => 200, 'storage|4TB' => 600,
            'storage|8TB' => 1400, 'display_glass|Nano-texture' => 150
        });
    }

    @IsTest
    static void defaultsPriceAtTheBasePrice() {
        prices();
        RLM_MbpConfigService.Result r = RLM_MbpConfigService.getModel();
        System.assertEquals(true, r.valid);
        System.assertEquals(2000, r.total);
        System.assertEquals('14-inch', r.selection.get('screen_size'));
        System.assertEquals('70W USB-C Power Adapter', r.adapter);
        System.assertEquals(8, r.attributes.size());
    }

    @IsTest
    static void totalIsBasePlusPremiums() {
        prices();
        RLM_MbpConfigService.Result r = RLM_MbpConfigService.evaluate(new Map<String, String>{
            'screen_size' => '16-inch', 'chip' => 'M5 Pro', 'cpu_cores' => '18-core', 'gpu_cores' => '20-core',
            'unified_memory' => '48GB', 'storage' => '2TB', 'display_glass' => 'Nano-texture'
        });
        System.assertEquals(true, r.valid);
        System.assertEquals(2000 + 400 + 200 + 200 + 400 + 200 + 150, r.total);
        System.assertEquals('140W USB-C Power Adapter', r.adapter);
    }

    @IsTest
    static void invalidCombinationIsRepairedAndExplained() {
        prices();
        // M5 Max is only sold with 18-core CPU and 32/40-core GPU, so the 15-core / 16-core defaults cannot stay.
        RLM_MbpConfigService.Result r = RLM_MbpConfigService.evaluate(new Map<String, String>{ 'chip' => 'M5 Max' });
        System.assertEquals(false, r.valid);
        System.assertEquals('M5 Max', r.selection.get('chip'));
        System.assertEquals('18-core', r.selection.get('cpu_cores'));
        System.assertEquals('32-core', r.selection.get('gpu_cores'));
        System.assertEquals('36GB', r.selection.get('unified_memory'));
        System.assertEquals('2TB', r.selection.get('storage'));
        System.assert(!r.changes.isEmpty());
    }

    @IsTest
    static void choosingKeepsCompatibleChoicesAndChangesTheFewestOthers() {
        prices();
        Map<String, String> cur = RLM_MbpConfigService.getModel().selection;
        RLM_MbpConfigService.Result r = RLM_MbpConfigService.choose(cur, 'screen_size', '16-inch');
        // 16-inch has no 15-core / 16-core configuration, so the silicon steps up; the chip stays M5 Pro.
        System.assertEquals('16-inch', r.selection.get('screen_size'));
        System.assertEquals('M5 Pro', r.selection.get('chip'));
        System.assertEquals('18-core', r.selection.get('cpu_cores'));
        System.assertEquals('1TB', r.selection.get('storage'));
    }

    @IsTest
    static void everyListedConfigurationIsValid() {
        prices();
        for (Object o : (List<Object>) ((Map<String, Object>) JSON.deserializeUntyped(RLM_MbpConfigRules.RULES)).get('configs')) {
            List<Object> c = (List<Object>) o;
            RLM_MbpConfigService.Result r = RLM_MbpConfigService.evaluate(new Map<String, String>{
                'screen_size' => (String) c[0], 'chip' => (String) c[1], 'cpu_cores' => (String) c[2],
                'gpu_cores' => (String) c[3], 'unified_memory' => (String) c[4], 'storage' => (String) c[5]
            });
            System.assertEquals(true, r.valid, JSON.serialize(c));
        }
    }

    @IsTest
    static void compatibilityFlagsMarkOptionsThatNeedOtherChanges() {
        prices();
        RLM_MbpConfigService.Result r = RLM_MbpConfigService.getModel();
        for (RLM_MbpConfigService.Attr a : r.attributes) {
            if (a.key == 'chip') {
                for (RLM_MbpConfigService.Option o : a.options) {
                    // Default is 14-inch / 15-core / 16-core: Max needs other changes, Pro does not.
                    System.assertEquals(o.value == 'M5 Pro', o.compatible, o.value);
                }
            }
        }
    }

    @IsTest
    static void unknownOptionIsRejected() {
        prices();
        try {
            RLM_MbpConfigService.choose(new Map<String, String>(), 'chip', 'M9');
            System.assert(false, 'expected an error');
        } catch (RLM_MbpConfigService.ConfigException e) {
            System.assert(e.getMessage().contains('not an option'));
        }
        try {
            RLM_MbpConfigService.choose(new Map<String, String>(), 'colour', 'red');
            System.assert(false, 'expected an error');
        } catch (RLM_MbpConfigService.ConfigException e) {
            System.assert(e.getMessage().contains('Unknown option'));
        }
    }

    @IsTest
    static void recommendPicksCheapestThatMeetsNeedsOrNull() {
        prices();
        RLM_MbpConfigService.Requirements req = new RLM_MbpConfigService.Requirements();
        req.minMemoryGb = 64;
        req.minStorageTb = 2;
        RLM_MbpConfigService.Result r = RLM_MbpConfigService.recommend(req);
        System.assertEquals('64GB', r.selection.get('unified_memory'));
        System.assertEquals('14-inch', r.selection.get('screen_size'));
        System.assertEquals('M5 Pro', r.selection.get('chip'));
        System.assertEquals('2TB', r.selection.get('storage'));

        req.maxBudget = 2500;
        System.assertEquals(null, RLM_MbpConfigService.recommend(req));

        req = new RLM_MbpConfigService.Requirements();
        req.goal = 'performance';
        System.assertEquals('40-core', RLM_MbpConfigService.recommend(req).selection.get('gpu_cores'));
    }

    @IsTest
    static void agentActionPricesRecommendsAndReportsFailure() {
        prices();
        RLM_AI_MbpConfiguratorAction.Request q = new RLM_AI_MbpConfiguratorAction.Request();
        q.chip = 'M5 Max';
        RLM_AI_MbpConfiguratorAction.Response priced = RLM_AI_MbpConfiguratorAction.configure(new List<RLM_AI_MbpConfiguratorAction.Request>{ q })[0];
        System.assertEquals(true, priced.found);
        System.assertEquals(false, priced.validAsRequested);
        System.assert(String.isNotBlank(priced.adjustments));
        System.assert(priced.configurationJson.contains('M5 Max'));

        q = new RLM_AI_MbpConfiguratorAction.Request();
        q.mode = 'recommend';
        q.maxBudget = 100;
        System.assertEquals(false, RLM_AI_MbpConfiguratorAction.configure(new List<RLM_AI_MbpConfiguratorAction.Request>{ q })[0].found);

        q = new RLM_AI_MbpConfiguratorAction.Request();
        q.mode = 'recommend';
        q.minMemoryGb = 128;
        RLM_AI_MbpConfiguratorAction.Response rec = RLM_AI_MbpConfiguratorAction.configure(new List<RLM_AI_MbpConfiguratorAction.Request>{ q })[0];
        System.assertEquals(true, rec.found);
        System.assert(rec.summary.contains('128GB'));
    }

    @IsTest
    static void controllerReturnsModelAndWrapsErrors() {
        prices();
        System.assertEquals(2000, RLM_MbpConfiguratorController.getModel().total);
        System.assertEquals(14, RLM_MbpConfiguratorController.getPresets().size());
        try {
            RLM_MbpConfiguratorController.choose(new Map<String, String>(), 'chip', 'M9');
            System.assert(false, 'expected an error');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('not an option'));
        }
    }

    @IsTest
    static void missingPriceBookEntryIsReportedClearly() {
        RLM_MbpConfigService.skuOverride = 'MBP-TEST-NOPRICE';
        try {
            RLM_MbpConfigService.getModel();
            System.assert(false, 'expected an error');
        } catch (RLM_MbpConfigService.ConfigException e) {
            System.assert(e.getMessage().contains('mbp-pricing'), e.getMessage());
        }
    }

    @IsTest
    static void aBasePriceWithoutPremiumsIsRefusedNotQuotedAsIncluded() {
        RLM_MbpConfigService.skuOverride = 'MBP-TEST-SKU';
        Product2 p = new Product2(Name = 'MacBook Pro test', StockKeepingUnit = 'MBP-TEST-SKU', IsActive = true);
        insert p;
        insert new PricebookEntry(Pricebook2Id = Test.getStandardPricebookId(), Product2Id = p.Id, UnitPrice = 1234, IsActive = true);
        RLM_MbpConfigService.pricebookOverride = Test.getStandardPricebookId();
        try {
            RLM_MbpConfigService.getModel();
            System.assert(false, 'expected an error');
        } catch (RLM_MbpConfigService.ConfigException e) {
            // The price book entry was found; the missing adjustments are what stop the answer.
            System.assert(e.getMessage().contains('attribute price adjustments'), e.getMessage());
        }
    }

    @IsTest
    static void controllerEvaluatesAndWrapsPriceErrors() {
        prices();
        RLM_MbpConfigService.Result r = RLM_MbpConfiguratorController.evaluate(new Map<String, String>{ 'chip' => 'M5 Max' });
        System.assertEquals('M5 Max', r.selection.get('chip'));
        System.assertEquals('M5 Max', RLM_MbpConfiguratorController.choose(r.selection, 'chip', 'M5 Max').selection.get('chip'));

        // With no price loaded, both reads surface a readable AuraHandledException.
        RLM_MbpConfigService.usePrices(null, null);
        RLM_MbpConfigService.skuOverride = 'MBP-TEST-NOPRICE';
        RLM_MbpConfigService.pricebookOverride = Test.getStandardPricebookId();
        try {
            RLM_MbpConfiguratorController.getModel();
            System.assert(false, 'expected an error');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('mbp-pricing'), e.getMessage());
        }
        try {
            RLM_MbpConfiguratorController.evaluate(new Map<String, String>());
            System.assert(false, 'expected an error');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('mbp-pricing'), e.getMessage());
        }
    }
}
