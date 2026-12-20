@IsTest
private class RLM_AI_CfgOrderActionsTest {
    private static Order order(Quote q, Decimal total) {
        Account a = new Account(Name = 'Order holder');
        insert a;
        Product2 p = new Product2(Name = 'Stand-in', IsActive = true);
        insert p;
        PricebookEntry e = new PricebookEntry(Pricebook2Id = Test.getStandardPricebookId(), Product2Id = p.Id, UnitPrice = total, IsActive = true);
        insert e;
        Order o = new Order(AccountId = a.Id, EffectiveDate = Date.today(), Status = 'Draft', Pricebook2Id = Test.getStandardPricebookId(), QuoteId = q.Id);
        insert o;
        insert new OrderItem(OrderId = o.Id, PricebookEntryId = e.Id, Product2Id = p.Id, Quantity = 1, UnitPrice = total);
        return o;
    }

    @IsTest
    static void holdsThePricedCartInsteadOfThrowingItAway() {
        Quote q = new Quote(Name = RLM_CfgCartStore.CART_PREFIX + RLM_CfgRcaTestSupport.TOKEN);
        insert q;
        RLM_CfgRcaTestSupport.Router r = new RLM_CfgRcaTestSupport.Router();
        r.quoteId = q.Id;
        RLM_CfgRcaTestSupport.seam(r, RLM_CfgRcaTestSupport.defaults());
        Test.startTest();
        RLM_AI_CfgHoldQuoteAction.Request hold = new RLM_AI_CfgHoldQuoteAction.Request();
        hold.productCode = RLM_CfgRcaTestSupport.CODE;
        hold.configurationJson = '{"screen_size":"14-inch","chip":null}';
        RLM_AI_CfgHoldQuoteAction.Response held = RLM_AI_CfgHoldQuoteAction.hold(new List<RLM_AI_CfgHoldQuoteAction.Request>{ hold })[0];
        Test.stopTest();
        System.assertEquals(true, held.held);
        System.assertEquals(String.valueOf(q.Id), held.cartId);
        System.assertEquals(RLM_CfgRcaTestSupport.TOKEN, held.cartToken);
        System.assertEquals(2000, held.totalPrice);
        System.assertEquals(1, [SELECT COUNT() FROM Quote WHERE Id = :q.Id]);
    }

    @IsTest
    static void savesTheCustomerThenPlacesTheOrderOnlyOnce() {
        Quote q = new Quote(Name = RLM_CfgCartStore.CART_PREFIX + RLM_CfgRcaTestSupport.TOKEN);
        insert q;
        Order o = order(q, 2000);
        RLM_CfgRcaTestSupport.Router r = new RLM_CfgRcaTestSupport.Router();
        r.quoteId = q.Id;
        r.orderId = o.Id;
        RLM_CfgRcaTestSupport.seam(r, RLM_CfgRcaTestSupport.defaults());

        // The customer step writes records and calls nothing. A bad email is refused in words meant for the customer.
        RLM_AI_CfgCustomerAction.Request cust = new RLM_AI_CfgCustomerAction.Request();
        cust.cartId = q.Id;
        cust.cartToken = RLM_CfgRcaTestSupport.TOKEN;
        cust.firstName = 'Ada';
        cust.lastName = 'Lovelace';
        cust.email = 'not-an-email';
        RLM_AI_CfgCustomerAction.Response bad = RLM_AI_CfgCustomerAction.save(new List<RLM_AI_CfgCustomerAction.Request>{ cust })[0];
        System.assertEquals(false, bad.saved);
        System.assert(String.isNotBlank(bad.message));
        cust.email = 'ada@example.com';
        cust.company = 'Analytical Engines';
        System.assertEquals(true, RLM_AI_CfgCustomerAction.save(new List<RLM_AI_CfgCustomerAction.Request>{ cust })[0].saved);

        // The order step is a separate action, so a separate transaction in the agent.
        Test.startTest();
        RLM_AI_CfgPlaceOrderAction.Request place = new RLM_AI_CfgPlaceOrderAction.Request();
        place.cartId = q.Id;
        place.cartToken = RLM_CfgRcaTestSupport.TOKEN;
        RLM_AI_CfgPlaceOrderAction.Response done = RLM_AI_CfgPlaceOrderAction.place(new List<RLM_AI_CfgPlaceOrderAction.Request>{ place })[0];
        System.assertEquals(true, done.placed);
        System.assertEquals([SELECT OrderNumber FROM Order WHERE Id = :o.Id].OrderNumber, done.orderNumber);
        System.assertEquals(2000, done.totalPrice);
        // Asking again returns the same order rather than a second one.
        System.assertEquals(done.orderNumber, RLM_AI_CfgPlaceOrderAction.place(new List<RLM_AI_CfgPlaceOrderAction.Request>{ place })[0].orderNumber);
        Test.stopTest();
    }

    @IsTest
    static void aWrongTokenGetsAPlainRefusalAndNeverAnInternalError() {
        Quote q = new Quote(Name = RLM_CfgCartStore.CART_PREFIX + RLM_CfgRcaTestSupport.TOKEN);
        insert q;
        RLM_AI_CfgPlaceOrderAction.Request place = new RLM_AI_CfgPlaceOrderAction.Request();
        place.cartId = q.Id;
        place.cartToken = '00000000000000000000000000000000';
        RLM_AI_CfgPlaceOrderAction.Response r = RLM_AI_CfgPlaceOrderAction.place(new List<RLM_AI_CfgPlaceOrderAction.Request>{ place })[0];
        System.assertEquals(false, r.placed);
        System.assert(String.isNotBlank(r.message));

        RLM_AI_CfgCustomerAction.Request cust = new RLM_AI_CfgCustomerAction.Request();
        cust.cartId = q.Id;
        cust.cartToken = '00000000000000000000000000000000';
        cust.firstName = 'A';
        cust.lastName = 'B';
        cust.email = 'a@example.com';
        System.assertEquals(false, RLM_AI_CfgCustomerAction.save(new List<RLM_AI_CfgCustomerAction.Request>{ cust })[0].saved);

        RLM_CfgRcaTestSupport.Router failing = new RLM_CfgRcaTestSupport.Router();
        failing.failStatus = 500;
        Test.setMock(HttpCalloutMock.class, failing);
        RLM_AI_CfgHoldQuoteAction.Request hold = new RLM_AI_CfgHoldQuoteAction.Request();
        RLM_AI_CfgHoldQuoteAction.Response h = RLM_AI_CfgHoldQuoteAction.hold(new List<RLM_AI_CfgHoldQuoteAction.Request>{ hold })[0];
        System.assertEquals(false, h.held);
        System.assert(!h.message.contains('500'));
    }
}
