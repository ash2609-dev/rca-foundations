@IsTest
private class RLM_MbpCheckoutServiceTest {
    private static final List<String> SKUS = new List<String>{
        'MBP-PROLED-XDR', 'MBP-PRC-SCREEN', 'MBP-PRC-CHIP', 'MBP-PRC-CPU', 'MBP-PRC-GPU', 'MBP-PRC-MEMORY', 'MBP-PRC-STORAGE',
        'MBP-PRC-GLASS', 'MBP-PWR-70W', 'MBP-PWR-96W', 'MBP-PWR-140W'
    };

    /** The real SKUs are unique and already in the org, so a test prices from stand-in products and entries. */
    private static void setup(Boolean allEntries) {
        RLM_MbpConfigService.usePrices(2000, new Map<String, Decimal>{
            'screen_size|16-inch' => 400, 'chip|M5 Max' => 600, 'cpu_cores|18-core' => 200, 'gpu_cores|20-core' => 200,
            'gpu_cores|32-core' => 300, 'gpu_cores|40-core' => 600, 'unified_memory|36GB' => 200, 'unified_memory|48GB' => 400,
            'unified_memory|64GB' => 800, 'unified_memory|128GB' => 1800, 'storage|2TB' => 200, 'storage|4TB' => 600,
            'storage|8TB' => 1400, 'display_glass|Nano-texture' => 150
        });
        List<Product2> prods = new List<Product2>();
        for (String sku : SKUS) {
            prods.add(new Product2(Name = 'Test ' + sku, StockKeepingUnit = 'T-' + sku, IsActive = true));
        }
        insert prods;
        List<PricebookEntry> pbes = new List<PricebookEntry>();
        for (Product2 p : prods) {
            pbes.add(new PricebookEntry(Pricebook2Id = Test.getStandardPricebookId(), Product2Id = p.Id, UnitPrice = 0, IsActive = true));
        }
        insert pbes;
        Map<String, PricebookEntry> bySku = new Map<String, PricebookEntry>();
        for (Integer i = 0; i < SKUS.size(); i++) {
            if (allEntries || SKUS[i] == 'MBP-PROLED-XDR') {
                bySku.put(SKUS[i], pbes[i]);
            }
        }
        RLM_MbpCheckoutService.entryOverride = bySku;
    }

    private static Map<String, String> config() {
        return new Map<String, String>{
            'screen_size' => '16-inch', 'chip' => 'M5 Pro', 'cpu_cores' => '18-core', 'gpu_cores' => '20-core',
            'unified_memory' => '48GB', 'storage' => '2TB', 'display_glass' => 'Nano-texture', 'finish' => 'Silver'
        };
    }

    private static Map<String, String> contact(String email) {
        return new Map<String, String>{
            'firstName' => 'Ada', 'lastName' => 'Lovelace', 'email' => email, 'phone' => '555-0100', 'company' => 'Analytical Engines'
        };
    }

    @IsTest
    static void placesAnOrderWithAccountContactAndLinesThatAddUpToTheConfiguredPrice() {
        setup(true);
        RLM_MbpCheckoutService.Confirmation c = RLM_MbpCheckoutService.placeOrder(config(), contact('Ada@Example.com'));

        System.assert(String.isNotBlank(c.orderNumber));
        System.assertEquals(3550, c.total); // 2000 + 400 + 200 + 200 + 400 + 200 + 150
        Order o = [SELECT Status, TotalAmount, AccountId, CustomerAuthorizedById, Confirmation_Token__c FROM Order WHERE Confirmation_Token__c = :c.token];
        System.assertEquals('Draft', o.Status);
        System.assertEquals(3550, o.TotalAmount);
        System.assertEquals(32, o.Confirmation_Token__c.length());
        // bundle + six premium lines + the 140W adapter (16-inch)
        System.assertEquals(8, [SELECT COUNT() FROM OrderItem WHERE OrderId = :o.Id]);
        Contact con = [SELECT Email, FirstName, Account.Name FROM Contact WHERE Id = :o.CustomerAuthorizedById];
        System.assertEquals('ada@example.com', con.Email);
        System.assertEquals('Analytical Engines', con.Account.Name);
    }

    @IsTest
    static void thankYouPageReturnsWhatWasSubmittedAndFoundOnlyByToken() {
        setup(true);
        RLM_MbpCheckoutService.Confirmation placed = RLM_MbpCheckoutService.placeOrder(config(), contact('ada@example.com'));
        RLM_MbpCheckoutService.Confirmation c = RLM_MbpCheckoutService.getConfirmation(placed.token);
        System.assertEquals(placed.orderNumber, c.orderNumber);
        System.assertEquals('Draft', c.status);
        System.assertEquals('Ada', c.contact.get('firstName'));
        System.assertEquals('16-inch', c.selection.get('screen_size'));
        System.assertEquals(3550, c.total);
        System.assertEquals('140W USB-C Power Adapter', c.adapter);
        // Whether the email went out is recorded, so a later visit reports it truthfully.
        System.assertEquals(placed.emailSent, c.emailSent);

        for (String bad : new List<String>{ null, '', 'abc', '00000000000000000000000000000000', placed.orderNumber }) {
            try {
                RLM_MbpCheckoutService.getConfirmation(bad);
                System.assert(false, 'expected not found for ' + bad);
            } catch (RLM_MbpCheckoutService.CheckoutException e) {
                System.assertEquals('We could not find that order.', e.getMessage());
            }
        }
    }

    @IsTest
    static void anExistingContactIsReusedAndNeverOverwritten() {
        setup(true);
        Account a = new Account(Name = 'Existing Co');
        insert a;
        Contact existing = new Contact(AccountId = a.Id, FirstName = 'Real', LastName = 'Person', Email = 'ada@example.com', Phone = '111');
        insert existing;

        RLM_MbpCheckoutService.placeOrder(config(), contact('ada@example.com'));

        System.assertEquals(1, [SELECT COUNT() FROM Contact WHERE Email = 'ada@example.com']);
        System.assertEquals(1, [SELECT COUNT() FROM Account]);
        Contact after = [SELECT FirstName, Phone FROM Contact WHERE Id = :existing.Id];
        System.assertEquals('Real', after.FirstName);
        System.assertEquals('111', after.Phone);
        System.assertEquals(a.Id, [SELECT AccountId FROM Order LIMIT 1].AccountId);
    }

    @IsTest
    static void inputIsValidatedOnTheServer() {
        setup(true);
        Map<String, Map<String, String>> bad = new Map<String, Map<String, String>>();
        Map<String, String> c = contact('ada@example.com');
        c.put('lastName', '  ');
        bad.put('Please enter your first and last name.', c);
        c = contact('not-an-email');
        bad.put('Please enter a valid email address.', c);
        c = contact('ada@example.com');
        c.put('website', 'http://spam.example');
        bad.put('We could not place your order. Please try again.', c);
        for (String message : bad.keySet()) {
            try {
                RLM_MbpCheckoutService.placeOrder(config(), bad.get(message));
                System.assert(false, 'expected: ' + message);
            } catch (RLM_MbpCheckoutService.CheckoutException e) {
                System.assertEquals(message, e.getMessage());
            }
        }
        System.assertEquals(0, [SELECT COUNT() FROM Order]);
        System.assertEquals(0, [SELECT COUNT() FROM Contact]);
    }

    @IsTest
    static void anInvalidConfigurationIsRefusedNotRepairedSilently() {
        setup(true);
        Map<String, String> sel = config();
        sel.put('chip', 'M5 Max'); // M5 Max is not sold with 20-core GPU
        try {
            RLM_MbpCheckoutService.placeOrder(sel, contact('ada@example.com'));
            System.assert(false, 'expected a refusal');
        } catch (RLM_MbpCheckoutService.CheckoutException e) {
            System.assert(e.getMessage().contains('not available'), e.getMessage());
        }
        System.assertEquals(0, [SELECT COUNT() FROM Order]);
    }

    @IsTest
    static void aMissingProductLeavesNothingBehind() {
        setup(false); // only the bundle has a price book entry
        try {
            RLM_MbpCheckoutService.placeOrder(config(), contact('ada@example.com'));
            System.assert(false, 'expected a refusal');
        } catch (RLM_MbpCheckoutService.CheckoutException e) {
            System.assert(e.getMessage().contains('Nothing was ordered'), e.getMessage());
        }
        System.assertEquals(0, [SELECT COUNT() FROM Order]);
        System.assertEquals(0, [SELECT COUNT() FROM Account]);
    }

    @IsTest
    static void ordersPerEmailAreLimited() {
        setup(true);
        for (Integer i = 0; i < 5; i++) {
            RLM_MbpCheckoutService.placeOrder(config(), contact('ada@example.com'));
        }
        try {
            RLM_MbpCheckoutService.placeOrder(config(), contact('ada@example.com'));
            System.assert(false, 'expected the limit');
        } catch (RLM_MbpCheckoutService.CheckoutException e) {
            System.assert(e.getMessage().contains('several orders'), e.getMessage());
        }
        // Another address is unaffected.
        System.assert(String.isNotBlank(RLM_MbpCheckoutService.placeOrder(config(), contact('grace@example.com')).orderNumber));
    }

    @IsTest
    static void confirmationEmailCarriesTheOrderNumberAndEscapesCustomerText() {
        setup(true);
        Map<String, String> c = contact('ada@example.com');
        c.put('firstName', '<b>Ada</b>');
        RLM_MbpCheckoutService.Confirmation conf = RLM_MbpCheckoutService.placeOrder(config(), c);

        Messaging.SingleEmailMessage m = RLM_MbpOrderEmail.build(conf, 'https://shop.example.com/mbp');
        System.assertEquals('Your MacBook Pro order ' + conf.orderNumber, m.getSubject());
        System.assertEquals('ada@example.com', m.getToAddresses()[0]);
        System.assert(m.getPlainTextBody().contains(conf.orderNumber));
        System.assert(m.getPlainTextBody().contains('https://shop.example.com/mbp/thank-you?t=' + conf.token));
        System.assert(m.getHtmlBody().contains('&lt;b&gt;Ada&lt;/b&gt;'));
        System.assert(!m.getHtmlBody().contains('<b>Ada</b>'));

        // Without a site URL there is no link, and sending never throws.
        System.assert(!RLM_MbpOrderEmail.build(conf, null).getPlainTextBody().contains('thank-you'));
        RLM_MbpOrderEmail.send(conf, null);
    }

    @IsTest
    static void controllerWrapsCustomerFacingErrors() {
        setup(true);
        try {
            RLM_MbpCheckoutController.placeOrder(config(), contact('nope'));
            System.assert(false, 'expected an error');
        } catch (AuraHandledException e) {
            System.assertEquals('Please enter a valid email address.', e.getMessage());
        }
        try {
            RLM_MbpCheckoutController.getConfirmation('abc');
            System.assert(false, 'expected an error');
        } catch (AuraHandledException e) {
            System.assertEquals('We could not find that order.', e.getMessage());
        }
        RLM_MbpCheckoutService.Confirmation c = RLM_MbpCheckoutController.placeOrder(config(), contact('ada@example.com'));
        System.assertEquals(c.orderNumber, RLM_MbpCheckoutController.getConfirmation(c.token).orderNumber);
    }
}
