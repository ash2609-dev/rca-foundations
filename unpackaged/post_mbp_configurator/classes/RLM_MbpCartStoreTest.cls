@IsTest
private class RLM_MbpCartStoreTest {
    private static Quote cart(String token) {
        Quote q = new Quote(Name = RLM_MbpCartStore.CART_PREFIX + token);
        insert q;
        return q;
    }

    @IsTest
    static void aMissingCatalogProductIsReportedInWordsAnAdministratorCanActOn() {
        try {
            RLM_MbpCartStore.root();
            System.assert(false, 'expected an error');
        } catch (RLM_MbpConfigService.ConfigException e) {
            System.assert(e.getMessage().contains(RLM_MbpCartStore.ROOT_SKU));
        }
        // With the product and account in place root() returns their Ids; a test cannot see the standard price book through
        // SOQL, so that happy path is covered by the rootOverride seam elsewhere and by the live run in the README.
    }

    @IsTest
    static void tokensAreRandomHexAndOpenOnlyTheirOwnCart() {
        String t1 = RLM_MbpCartStore.newToken();
        System.assertEquals(32, t1.length());
        System.assertNotEquals(t1, RLM_MbpCartStore.newToken());
        Quote q = cart(t1);
        System.assertEquals(q.Id, RLM_MbpCartStore.verify(q.Id, t1).Id);
        System.assertEquals(q.Id, RLM_MbpCartStore.byToken(t1).Id);
        System.assertEquals(null, RLM_MbpCartStore.byToken('nope'));
        System.assertEquals(null, RLM_MbpCartStore.byToken(RLM_MbpCartStore.newToken()));
        Quote notACart = new Quote(Name = 'A real customer quote');
        insert notACart;
        try {
            RLM_MbpCartStore.verify(notACart.Id, t1);
            System.assert(false, 'expected a refusal');
        } catch (RLM_MbpConfigService.ConfigException e) {
            System.assert(e.getMessage().contains('session'));
        }
        // remove() only ever deletes carts.
        RLM_MbpCartStore.remove(notACart.Id);
        System.assertEquals(1, [SELECT COUNT() FROM Quote WHERE Id = :notACart.Id]);
        RLM_MbpCartStore.remove(q.Id);
        System.assertEquals(0, [SELECT COUNT() FROM Quote WHERE Id = :q.Id]);
    }

    @IsTest
    static void aCartIsReadBackWithItsLinesAndAttributes() {
        Quote q = cart(RLM_MbpCartStore.newToken());
        Product2 p = new Product2(Name = 'MacBook Pro', ProductCode = 'T-ROOT', IsActive = true);
        insert p;
        PricebookEntry e = new PricebookEntry(Pricebook2Id = Test.getStandardPricebookId(), Product2Id = p.Id, UnitPrice = 2000, IsActive = true);
        insert e;
        update new Quote(Id = q.Id, Pricebook2Id = Test.getStandardPricebookId());
        QuoteLineItem root = new QuoteLineItem(QuoteId = q.Id, PricebookEntryId = e.Id, Product2Id = p.Id, Quantity = 1, UnitPrice = 2000);
        insert root;
        QuoteLineItem child = new QuoteLineItem(QuoteId = q.Id, PricebookEntryId = e.Id, Product2Id = p.Id, Quantity = 1, UnitPrice = 0);
        insert child;
        List<RLM_MbpCartStore.LineRow> rows = RLM_MbpCartStore.read(q.Id);
        System.assertEquals(2, rows.size());
        System.assertEquals('T-ROOT', rows[0].code);
        System.assertEquals(1, rows[0].quantity);
        System.assertEquals(null, rows[0].parentId);
    }
}
