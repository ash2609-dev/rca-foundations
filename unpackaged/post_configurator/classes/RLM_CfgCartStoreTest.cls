@IsTest
private class RLM_CfgCartStoreTest {
    private static Quote cart(String token) {
        Quote q = new Quote(Name = RLM_CfgCartStore.CART_PREFIX + token);
        insert q;
        return q;
    }

    @IsTest
    static void aMissingCatalogProductIsReportedInWordsAnAdministratorCanActOn() {
        try {
            RLM_CfgCartStore.root('NO-SUCH-PRODUCT');
            System.assert(false, 'expected an error');
        } catch (RLM_CfgService.ConfigException e) {
            System.assert(e.getMessage().contains('NO-SUCH-PRODUCT'));
        }
        // With the product and account in place root() returns their Ids; a test cannot see the standard price book through
        // SOQL, so that happy path is covered by the rootOverride seam elsewhere and by the live run in the README.
    }

    @IsTest
    static void rootFindsTheProductItsPriceBookEntryAndTheCartAccountByTheProfile() {
        Product2 p = new Product2(Name = 'Phone X', ProductCode = 'PHONE-X', IsActive = true);
        insert p;
        insert new PricebookEntry(Pricebook2Id = Test.getStandardPricebookId(), Product2Id = p.Id, UnitPrice = 900, IsActive = true);
        try {
            RLM_CfgCartStore.root('PHONE-X');
            System.assert(false, 'expected a set-up message');
        } catch (RLM_CfgService.ConfigException e) {
            System.assert(e.getMessage().contains('"Web Carts" account is missing'));
        }
        // A profile can name its own cart account; without one the shared default is used.
        insert new Account(Name = 'Web Carts');
        RLM_CfgCartStore.Root r = RLM_CfgCartStore.root('PHONE-X');
        System.assertEquals(p.Id, r.productId);
        System.assertEquals('Phone X', r.productName);
        System.assertEquals('Phone X', r.profile.label);
        System.assertEquals(Test.getStandardPricebookId(), r.pricebookId);
        try {
            RLM_CfgCartStore.root(null);
            System.assert(false, 'expected an error');
        } catch (RLM_CfgService.ConfigException e) {
            System.assert(e.getMessage().contains('No product'));
        }
    }

    @IsTest
    static void tokensAreRandomHexAndOpenOnlyTheirOwnCart() {
        String t1 = RLM_CfgCartStore.newToken();
        System.assertEquals(32, t1.length());
        System.assertNotEquals(t1, RLM_CfgCartStore.newToken());
        Quote q = cart(t1);
        System.assertEquals(q.Id, RLM_CfgCartStore.verify(q.Id, t1).Id);
        System.assertEquals(q.Id, RLM_CfgCartStore.byToken(t1).Id);
        System.assertEquals(null, RLM_CfgCartStore.byToken('nope'));
        System.assertEquals(null, RLM_CfgCartStore.byToken(RLM_CfgCartStore.newToken()));
        Quote notACart = new Quote(Name = 'A real customer quote');
        insert notACart;
        try {
            RLM_CfgCartStore.verify(notACart.Id, t1);
            System.assert(false, 'expected a refusal');
        } catch (RLM_CfgService.ConfigException e) {
            System.assert(e.getMessage().contains('session'));
        }
        // remove() only ever deletes carts.
        RLM_CfgCartStore.remove(notACart.Id);
        System.assertEquals(1, [SELECT COUNT() FROM Quote WHERE Id = :notACart.Id]);
        RLM_CfgCartStore.remove(q.Id);
        System.assertEquals(0, [SELECT COUNT() FROM Quote WHERE Id = :q.Id]);
    }

    @IsTest
    static void aCartIsReadBackWithItsLinesAndAttributes() {
        Quote q = cart(RLM_CfgCartStore.newToken());
        Product2 p = new Product2(Name = 'MacBook Pro', ProductCode = 'T-ROOT', IsActive = true);
        insert p;
        PricebookEntry e = new PricebookEntry(Pricebook2Id = Test.getStandardPricebookId(), Product2Id = p.Id, UnitPrice = 2000, IsActive = true);
        insert e;
        update new Quote(Id = q.Id, Pricebook2Id = Test.getStandardPricebookId());
        QuoteLineItem root = new QuoteLineItem(QuoteId = q.Id, PricebookEntryId = e.Id, Product2Id = p.Id, Quantity = 1, UnitPrice = 2000);
        insert root;
        QuoteLineItem child = new QuoteLineItem(QuoteId = q.Id, PricebookEntryId = e.Id, Product2Id = p.Id, Quantity = 1, UnitPrice = 0);
        insert child;
        List<RLM_CfgCartStore.LineRow> rows = RLM_CfgCartStore.read(q.Id);
        System.assertEquals(2, rows.size());
        System.assertEquals('T-ROOT', rows[0].code);
        System.assertEquals(1, rows[0].quantity);
        System.assertEquals(null, rows[0].parentId);
    }
}
