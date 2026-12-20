@IsTest
private class RLM_CfgCheckoutServiceTest {
    private static Map<String, String> contact(String email) {
        return new Map<String, String>{
            'firstName' => 'Ada', 'lastName' => 'Lovelace', 'email' => email, 'phone' => '555-0100', 'company' => 'Analytical Engines'
        };
    }

    private static Quote cart() {
        Quote q = new Quote(Name = RLM_CfgCartStore.CART_PREFIX + RLM_CfgRcaTestSupport.TOKEN);
        insert q;
        return q;
    }

    /** What Revenue Cloud's createOrdersFromQuote leaves behind: an order on the quote whose lines add up to the cart. */
    private static Order order(Quote q, Decimal lineTotal) {
        Account a = new Account(Name = 'Order holder');
        insert a;
        Product2 p = new Product2(Name = 'Stand-in', IsActive = true);
        insert p;
        PricebookEntry e = new PricebookEntry(Pricebook2Id = Test.getStandardPricebookId(), Product2Id = p.Id, UnitPrice = lineTotal, IsActive = true);
        insert e;
        Order o = new Order(AccountId = a.Id, EffectiveDate = Date.today(), Status = 'Draft', Pricebook2Id = Test.getStandardPricebookId(), QuoteId = q.Id);
        insert o;
        insert new OrderItem(OrderId = o.Id, PricebookEntryId = e.Id, Product2Id = p.Id, Quantity = 1, UnitPrice = lineTotal);
        return o;
    }

    private static RLM_CfgRcaTestSupport.Router router(Quote q, Order o) {
        RLM_CfgRcaTestSupport.Router r = new RLM_CfgRcaTestSupport.Router();
        r.quoteId = q.Id;
        r.orderId = o == null ? null : o.Id;
        RLM_CfgRcaTestSupport.seam(r, RLM_CfgRcaTestSupport.defaults());
        return r;
    }

    @IsTest
    static void asksRevenueCloudForTheOrderAndReportsWhatItMade() {
        Quote q = cart();
        Order o = order(q, 2000);
        RLM_CfgRcaTestSupport.Router r = router(q, o);
        RLM_CfgCheckoutService.prepareCustomer(q.Id, RLM_CfgRcaTestSupport.TOKEN, contact('Ada@Example.com'));
        // The customer exists and is on the quote before any API is called.
        Quote saved = [SELECT Email, ContactId, QuoteAccountId FROM Quote WHERE Id = :q.Id];
        System.assertEquals('ada@example.com', saved.Email);
        System.assertEquals('Analytical Engines', [SELECT Account.Name FROM Contact WHERE Id = :saved.ContactId].Account.Name);

        Test.startTest();
        RLM_CfgCheckoutService.Confirmation c = RLM_CfgCheckoutService.placeOrder(q.Id, RLM_CfgRcaTestSupport.TOKEN);
        Test.stopTest();

        System.assertEquals([SELECT OrderNumber FROM Order WHERE Id = :o.Id].OrderNumber, c.orderNumber);
        System.assertEquals(2000, c.total);
        System.assertEquals('70W USB-C Power Adapter', c.extras[0]);
        System.assertEquals('In the box', c.extrasLabel);
        System.assertEquals('Ada', c.contact.get('firstName'));
        System.assertEquals('14-inch', c.selection.get('screen_size'));
        System.assert(r.paths.contains('/actions/standard/createOrdersFromQuote'));
        System.assert(r.bodies[r.bodies.size() - 1].contains(String.valueOf(q.Id)));

        // The thank-you page finds it by the token and shows what was submitted.
        RLM_CfgCheckoutService.Confirmation again = RLM_CfgCheckoutService.getConfirmation(RLM_CfgRcaTestSupport.TOKEN);
        System.assertEquals(c.orderNumber, again.orderNumber);
        System.assertEquals('Ada', again.contact.get('firstName'));
        System.assertEquals(c.emailSent, again.emailSent);
        for (String bad : new List<String>{ null, '', 'abc', '00000000000000000000000000000000', c.orderNumber }) {
            try {
                RLM_CfgCheckoutService.getConfirmation(bad);
                System.assert(false, 'expected not found for ' + bad);
            } catch (RLM_CfgCheckoutService.CheckoutException e) {
                System.assertEquals('We could not find that order.', e.getMessage());
            }
        }
    }

    @IsTest
    static void aSecondClickShowsTheSameOrderInsteadOfMakingAnother() {
        Quote q = cart();
        Order o = order(q, 2000);
        RLM_CfgRcaTestSupport.Router r = router(q, o);
        RLM_CfgCheckoutService.prepareCustomer(q.Id, RLM_CfgRcaTestSupport.TOKEN, contact('ada@example.com'));
        Test.startTest();
        RLM_CfgCheckoutService.Confirmation first = RLM_CfgCheckoutService.placeOrder(q.Id, RLM_CfgRcaTestSupport.TOKEN);
        Integer calls = r.paths.size();
        RLM_CfgCheckoutService.Confirmation second = RLM_CfgCheckoutService.placeOrder(q.Id, RLM_CfgRcaTestSupport.TOKEN);
        Test.stopTest();
        System.assertEquals(first.orderNumber, second.orderNumber);
        System.assertEquals(calls, r.paths.size(), 'no further API call');
    }

    @IsTest
    static void anExistingContactIsReusedAndNeverOverwritten() {
        Quote q = cart();
        router(q, null);
        Account a = new Account(Name = 'Existing Co');
        insert a;
        Contact existing = new Contact(AccountId = a.Id, FirstName = 'Real', LastName = 'Person', Email = 'ada@example.com', Phone = '111');
        insert existing;

        RLM_CfgCheckoutService.prepareCustomer(q.Id, RLM_CfgRcaTestSupport.TOKEN, contact('ada@example.com'));

        System.assertEquals(1, [SELECT COUNT() FROM Contact WHERE Email = 'ada@example.com']);
        Contact after = [SELECT FirstName, Phone FROM Contact WHERE Id = :existing.Id];
        System.assertEquals('Real', after.FirstName);
        System.assertEquals('111', after.Phone);
        Quote saved = [SELECT ContactId, QuoteAccountId FROM Quote WHERE Id = :q.Id];
        System.assertEquals(existing.Id, saved.ContactId);
        System.assertEquals(a.Id, saved.QuoteAccountId);
    }

    @IsTest
    static void inputIsValidatedOnTheServer() {
        Quote q = cart();
        router(q, null);
        Map<String, String> bad = contact('not-an-email');
        assertRefused(q, bad, 'Please enter a valid email address.');
        bad = contact('ada@example.com');
        bad.put('firstName', '  ');
        assertRefused(q, bad, 'Please enter your first and last name.');
        bad = contact('ada@example.com');
        bad.put('website', 'http://spam.example');
        assertRefused(q, bad, 'We could not place your order. Please try again.');
        assertRefused(q, null, 'Please enter your first and last name.');
        System.assertEquals(0, [SELECT COUNT() FROM Contact]);
    }

    private static void assertRefused(Quote q, Map<String, String> input, String message) {
        try {
            RLM_CfgCheckoutService.prepareCustomer(q.Id, RLM_CfgRcaTestSupport.TOKEN, input);
            System.assert(false, 'expected a refusal: ' + message);
        } catch (RLM_CfgCheckoutService.CheckoutException e) {
            System.assertEquals(message, e.getMessage());
        }
    }

    @IsTest
    static void aWrongTokenTouchesNothing() {
        Quote q = cart();
        router(q, null);
        try {
            RLM_CfgCheckoutService.prepareCustomer(q.Id, 'ffffffffffffffffffffffffffffffff', contact('ada@example.com'));
            System.assert(false, 'expected a refusal');
        } catch (RLM_CfgCheckoutService.CheckoutException e) {
            System.assert(e.getMessage().contains('session'));
        }
        System.assertEquals(0, [SELECT COUNT() FROM Contact]);
    }

    @IsTest
    static void orderingNeedsTheCustomerFirst() {
        Quote q = cart();
        router(q, null);
        Test.startTest();
        try {
            RLM_CfgCheckoutService.placeOrder(q.Id, RLM_CfgRcaTestSupport.TOKEN);
            System.assert(false, 'expected a refusal');
        } catch (RLM_CfgCheckoutService.CheckoutException e) {
            System.assert(e.getMessage().contains('contact details'));
        }
        Test.stopTest();
    }

    @IsTest
    static void ordersPerEmailAreLimited() {
        Quote q = cart();
        router(q, null);
        List<Quote> others = new List<Quote>();
        for (Integer i = 0; i < 5; i++) {
            others.add(new Quote(Name = RLM_CfgCartStore.CART_PREFIX + 'other' + i, Email = 'ada@example.com'));
        }
        insert others;
        try {
            RLM_CfgCheckoutService.prepareCustomer(q.Id, RLM_CfgRcaTestSupport.TOKEN, contact('ada@example.com'));
            System.assert(false, 'expected the limit');
        } catch (RLM_CfgCheckoutService.CheckoutException e) {
            System.assert(e.getMessage().contains('several orders'));
        }
        RLM_CfgCheckoutService.prepareCustomer(q.Id, RLM_CfgRcaTestSupport.TOKEN, contact('grace@example.com'));
    }

    @IsTest
    static void anOrderThatDoesNotMatchThePricedCartIsRemovedNotKept() {
        Quote q = cart();
        Order o = order(q, 1999);
        router(q, o);
        RLM_CfgCheckoutService.prepareCustomer(q.Id, RLM_CfgRcaTestSupport.TOKEN, contact('ada@example.com'));
        Test.startTest();
        try {
            RLM_CfgCheckoutService.placeOrder(q.Id, RLM_CfgRcaTestSupport.TOKEN);
            System.assert(false, 'expected a refusal');
        } catch (RLM_CfgCheckoutService.CheckoutException e) {
            System.assert(e.getMessage().contains('did not match'));
        }
        Test.stopTest();
        System.assertEquals(0, [SELECT COUNT() FROM Order WHERE Id = :o.Id]);
    }

    @IsTest
    static void aRefusedOrderIsReportedPlainly() {
        Quote q = cart();
        RLM_CfgRcaTestSupport.Router r = router(q, null);
        r.orderSucceeds = false;
        RLM_CfgCheckoutService.prepareCustomer(q.Id, RLM_CfgRcaTestSupport.TOKEN, contact('ada@example.com'));
        Test.startTest();
        try {
            RLM_CfgCheckoutService.placeOrder(q.Id, RLM_CfgRcaTestSupport.TOKEN);
            System.assert(false, 'expected a refusal');
        } catch (RLM_CfgCheckoutService.CheckoutException e) {
            System.assert(e.getMessage().contains('could not place'));
        }
        Test.stopTest();
    }

    @IsTest
    static void confirmationEmailCarriesTheOrderNumberAndEscapesCustomerText() {
        RLM_CfgCheckoutService.Confirmation conf = new RLM_CfgCheckoutService.Confirmation();
        conf.orderNumber = '00000200';
        conf.token = RLM_CfgRcaTestSupport.TOKEN;
        conf.summary = 'MacBook Pro';
        conf.productLabel = 'MacBook Pro';
        conf.senderName = 'MacBook Configurator';
        conf.extrasLabel = 'In the box';
        conf.total = 2600;
        conf.currencyCode = 'USD';
        conf.contact = new Map<String, String>{ 'firstName' => '<b>Ada</b>', 'lastName' => 'L', 'email' => 'ada@example.com' };

        Messaging.SingleEmailMessage m = RLM_CfgOrderEmail.build(conf, 'https://shop.example.com/mbp');
        System.assertEquals('Your MacBook Pro order 00000200', m.getSubject());
        System.assertEquals('ada@example.com', m.getToAddresses()[0]);
        System.assert(m.getPlainTextBody().contains('00000200'));
        System.assert(m.getPlainTextBody().contains('https://shop.example.com/mbp/thank-you?t=' + conf.token));
        System.assert(m.getHtmlBody().contains('&lt;b&gt;Ada&lt;/b&gt;'));
        System.assert(!m.getHtmlBody().contains('<b>Ada</b>'));
        // Without a site URL there is no link, and sending never throws.
        System.assert(!RLM_CfgOrderEmail.build(conf, null).getPlainTextBody().contains('thank-you'));
        RLM_CfgOrderEmail.send(conf, null);
    }

    @IsTest
    static void controllerWrapsCustomerFacingErrors() {
        Quote q = cart();
        Order o = order(q, 2000);
        router(q, o);
        try {
            RLM_CfgCheckoutController.prepareCustomer(q.Id, RLM_CfgRcaTestSupport.TOKEN, contact('nope'));
            System.assert(false, 'expected an error');
        } catch (AuraHandledException e) {
            System.assertEquals('Please enter a valid email address.', e.getMessage());
        }
        try {
            RLM_CfgCheckoutController.getConfirmation('abc');
            System.assert(false, 'expected an error');
        } catch (AuraHandledException e) {
            System.assertEquals('We could not find that order.', e.getMessage());
        }
        RLM_CfgCheckoutController.prepareCustomer(q.Id, RLM_CfgRcaTestSupport.TOKEN, contact('ada@example.com'));
        Test.startTest();
        RLM_CfgCheckoutService.Confirmation c = RLM_CfgCheckoutController.placeOrder(q.Id, RLM_CfgRcaTestSupport.TOKEN);
        Test.stopTest();
        System.assertEquals(c.orderNumber, RLM_CfgCheckoutController.getConfirmation(c.token).orderNumber);
    }

    @IsTest
    static void unexpectedFailuresBecomePlainMessages() {
        // A cart that is not ours: the controllers answer in words a customer can act on, never a stack trace.
        try {
            RLM_CfgCheckoutController.placeOrder('not-an-id', RLM_CfgRcaTestSupport.TOKEN);
            System.assert(false, 'expected an error');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('session'));
        }
        Quote q = cart();
        router(q, null);
        RLM_CfgCartStore.readOverride = null; // the real read path
        Test.startTest();
        try {
            RLM_CfgCheckoutController.prepareCustomer(q.Id, RLM_CfgRcaTestSupport.TOKEN, new Map<String, String>{ 'firstName' => 'A', 'lastName' => 'B', 'email' => 'a@b.co', 'company' => 'x'.repeat(100) });
        } catch (AuraHandledException e) {
            System.assert(false, 'a valid contact must be accepted: ' + e.getMessage());
        }
        Test.stopTest();
    }
}
