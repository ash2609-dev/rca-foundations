/**
 * Turns a chosen MacBook Pro configuration plus contact details into an Account, a Contact and a Draft
 * Order, and answers the thank-you page.
 *
 * Runs WITHOUT sharing, on purpose: the site is open to guests, who have no object access, so the records
 * must be written in system mode. That makes this the security-sensitive class, so it is narrow:
 *   - it writes only Account, Contact, Order and OrderItem, and only the fields set below;
 *   - it never trusts the client's price: it re-evaluates the selection through RLM_MbpConfigService and
 *     prices the order from that result, then checks the saved order total equals it;
 *   - an existing Contact (matched by email) is reused and never updated from guest input, so a visitor
 *     cannot overwrite a customer's record;
 *   - the thank-you page shows what was SUBMITTED (kept on the order), not a stored contact record, so
 *     knowing someone's email address does not reveal their stored details;
 *   - the order is found only by a random 128-bit token, never by order number;
 *   - a hidden form field and a per-email hourly limit blunt the obvious abuse.
 * There is no CAPTCHA. A site open to the internet should add one before real use.
 *
 * The Order is a Draft with flat lines (the bundle, one line per price premium, the power adapter). It is
 * not a configured bundle placed through the Place Sales Transaction API; that path is blocked in this org
 * (see docs/features/macbook-pro-configurator-and-agent.md).
 */
public without sharing class RLM_MbpCheckoutService {
    public class CheckoutException extends Exception {
    }

    public class Confirmation {
        @AuraEnabled public String orderNumber;
        @AuraEnabled public String token;
        @AuraEnabled public String status;
        @AuraEnabled public String summary;
        @AuraEnabled public String currencyCode;
        @AuraEnabled public Decimal total;
        @AuraEnabled public String adapter;
        @AuraEnabled public Map<String, String> contact = new Map<String, String>();
        @AuraEnabled public Map<String, String> selection = new Map<String, String>();
        @AuraEnabled public List<RLM_MbpConfigService.Line> lines = new List<RLM_MbpConfigService.Line>();
        @AuraEnabled public Boolean emailSent = false;
    }

    private static final Pattern EMAIL_RE = Pattern.compile('^[A-Za-z0-9._%+\\-]+@[A-Za-z0-9.\\-]+\\.[A-Za-z]{2,}$');
    private static final Pattern TOKEN_RE = Pattern.compile('^[0-9a-f]{32}$');
    private static final Integer MAX_ORDERS_PER_EMAIL_PER_HOUR = 5;

    /** Test seam: the standard price book is not visible to a test, so a test supplies the entries by SKU. */
    @TestVisible
    private static Map<String, PricebookEntry> entryOverride;

    // ---- place an order ----------------------------------------------------------------------------

    public static Confirmation placeOrder(Map<String, String> selection, Map<String, String> contactInput) {
        Map<String, String> c = cleanContact(contactInput);

        RLM_MbpConfigService.Result priced = RLM_MbpConfigService.evaluate(selection);
        if (!priced.valid) {
            throw new CheckoutException('That configuration is not available. Please review your choices and try again.');
        }
        throttle(c.get('email'));

        Map<String, PricebookEntry> entries = entriesFor(priced);
        String token = EncodingUtil.convertToHex(Crypto.generateAesKey(128));
        Confirmation conf = describe(priced, c, token);

        Savepoint sp = Database.setSavepoint();
        Id orderId;
        try {
            Contact con = contactFor(c);
            Order ord = new Order(
                AccountId = con.AccountId,
                CustomerAuthorizedById = con.Id,
                BillToContactId = con.Id,
                Name = 'MacBook Pro PROLED XDR - web order',
                EffectiveDate = Date.today(),
                Status = 'Draft',
                Pricebook2Id = firstEntry(entries).Pricebook2Id,
                Description = priced.summary,
                Confirmation_Token__c = token,
                Checkout_Details__c = JSON.serialize(conf)
            );
            if (currencyIsMulti()) {
                ord.put('CurrencyIsoCode', priced.currencyCode);
            }
            insert ord;
            orderId = ord.Id;
            insert items(ord.Id, priced, entries);

            Order saved = [SELECT OrderNumber, TotalAmount FROM Order WHERE Id = :ord.Id];
            if (saved.TotalAmount != priced.total) {
                throw new CheckoutException('The order total did not match the configured price. Nothing was ordered.');
            }
            conf.orderNumber = saved.OrderNumber;
        } catch (Exception e) {
            Database.rollback(sp);
            if (e instanceof CheckoutException) {
                throw e;
            }
            System.debug(LoggingLevel.ERROR, 'MacBook Pro checkout failed: ' + e.getMessage() + ' ' + e.getStackTraceString());
            throw new CheckoutException('We could not place your order. Please try again in a moment.');
        }
        // Outside the savepoint: a mail problem must not undo an order that was saved.
        conf.emailSent = RLM_MbpOrderEmail.send(conf, baseUrl());
        if (conf.emailSent) {
            // So the thank-you page can say truthfully, on any later visit, that the email went out.
            update new Order(Id = orderId, Checkout_Details__c = JSON.serialize(conf));
        }
        return conf;
    }

    // ---- thank-you page ----------------------------------------------------------------------------

    public static Confirmation getConfirmation(String token) {
        if (String.isBlank(token) || !TOKEN_RE.matcher(token).matches()) {
            throw new CheckoutException('We could not find that order.');
        }
        List<Order> found = [SELECT OrderNumber, Status, Checkout_Details__c FROM Order WHERE Confirmation_Token__c = :token LIMIT 1];
        if (found.isEmpty() || String.isBlank(found[0].Checkout_Details__c)) {
            throw new CheckoutException('We could not find that order.');
        }
        Confirmation conf = (Confirmation) JSON.deserialize(found[0].Checkout_Details__c, Confirmation.class);
        conf.orderNumber = found[0].OrderNumber;
        conf.status = found[0].Status;
        return conf;
    }

    // ---- pieces ------------------------------------------------------------------------------------

    private static Map<String, String> cleanContact(Map<String, String> input) {
        Map<String, String> src = input == null ? new Map<String, String>() : input;
        if (String.isNotBlank(src.get('website'))) {
            // The hidden field only a script fills in.
            throw new CheckoutException('We could not place your order. Please try again.');
        }
        Map<String, String> c = new Map<String, String>();
        c.put('firstName', trim(src.get('firstName'), 40));
        c.put('lastName', trim(src.get('lastName'), 80));
        c.put('email', trim(src.get('email'), 80).toLowerCase());
        c.put('phone', trim(src.get('phone'), 40));
        c.put('company', trim(src.get('company'), 100));
        if (String.isBlank(c.get('firstName')) || String.isBlank(c.get('lastName'))) {
            throw new CheckoutException('Please enter your first and last name.');
        }
        if (!EMAIL_RE.matcher(c.get('email')).matches()) {
            throw new CheckoutException('Please enter a valid email address.');
        }
        return c;
    }

    private static String trim(String s, Integer max) {
        String t = s == null ? '' : s.trim();
        return t.length() > max ? t.substring(0, max) : t;
    }

    private static void throttle(String email) {
        Integer recent = [
            SELECT COUNT()
            FROM Order
            WHERE CustomerAuthorizedBy.Email = :email AND CreatedDate > :Datetime.now().addHours(-1) AND Confirmation_Token__c != NULL
        ];
        if (recent >= MAX_ORDERS_PER_EMAIL_PER_HOUR) {
            throw new CheckoutException('There have been several orders from this email address recently. Please try again later.');
        }
    }

    /** Reuse a contact with this email (never changing it); otherwise create the account and contact. */
    private static Contact contactFor(Map<String, String> c) {
        List<Contact> existing = [SELECT Id, AccountId FROM Contact WHERE Email = :c.get('email') ORDER BY CreatedDate LIMIT 1];
        if (!existing.isEmpty() && existing[0].AccountId != null) {
            return existing[0];
        }
        String full = c.get('firstName') + ' ' + c.get('lastName');
        Account acct = new Account(Name = String.isNotBlank(c.get('company')) ? c.get('company') : full, Phone = c.get('phone'));
        saveAllowingDuplicates(acct);
        if (!existing.isEmpty()) {
            // A contact with no account: attach it rather than create a duplicate person.
            existing[0].AccountId = acct.Id;
            update existing[0];
            return existing[0];
        }
        Contact con = new Contact(
            AccountId = acct.Id, FirstName = c.get('firstName'), LastName = c.get('lastName'), Email = c.get('email'), Phone = c.get('phone')
        );
        saveAllowingDuplicates(con);
        return con;
    }

    /**
     * A second person at the same company, or a shared name, trips the org's standard duplicate rules. A
     * customer must never be told "could not place your order" for that: save anyway and leave de-duplication
     * to the people who own the data.
     */
    private static void saveAllowingDuplicates(SObject record) {
        Database.DMLOptions opts = new Database.DMLOptions();
        opts.duplicateRuleHeader.allowSave = true;
        Database.SaveResult r = Database.insert(record, opts);
        if (!r.isSuccess()) {
            throw new CheckoutException(r.getErrors()[0].getMessage());
        }
    }

    private static Boolean currencyIsMulti() {
        return Schema.getGlobalDescribe().get('Order').getDescribe().fields.getMap().containsKey('currencyisocode');
    }

    private static Set<String> skusFor(RLM_MbpConfigService.Result priced) {
        Set<String> skus = new Set<String>{ RLM_MbpConfigService.rootSku() };
        for (RLM_MbpConfigService.Line ln : priced.lines) {
            if (ln.sku != null && ln.amount > 0) {
                skus.add(ln.sku);
            }
        }
        if (priced.adapterSku != null) {
            skus.add(priced.adapterSku);
        }
        return skus;
    }

    private static Map<String, PricebookEntry> entriesFor(RLM_MbpConfigService.Result priced) {
        Set<String> skus = skusFor(priced);
        Map<String, PricebookEntry> out = new Map<String, PricebookEntry>();
        if (entryOverride != null) {
            for (String sku : skus) {
                if (entryOverride.containsKey(sku)) {
                    out.put(sku, entryOverride.get(sku));
                }
            }
        } else {
            Map<String, Object> binds = new Map<String, Object>{ 'skus' => skus };
            String cur = '';
            if (currencyIsMulti()) {
                binds.put('cur', priced.currencyCode);
                cur = ' AND CurrencyIsoCode = :cur';
            }
            for (SObject o : Database.queryWithBinds(
                'SELECT Id, Pricebook2Id, Product2Id, Product2.StockKeepingUnit FROM PricebookEntry' +
                ' WHERE Product2.StockKeepingUnit IN :skus AND Pricebook2.IsStandard = true AND IsActive = true' + cur,
                binds, AccessLevel.SYSTEM_MODE)) {
                PricebookEntry e = (PricebookEntry) o;
                out.put(e.Product2.StockKeepingUnit, e);
            }
        }
        for (String sku : skus) {
            if (!out.containsKey(sku)) {
                throw new CheckoutException('A product on this order is not available right now. Nothing was ordered.');
            }
        }
        return out;
    }

    private static PricebookEntry firstEntry(Map<String, PricebookEntry> entries) {
        return entries.values()[0];
    }

    private static List<OrderItem> items(Id orderId, RLM_MbpConfigService.Result priced, Map<String, PricebookEntry> entries) {
        List<OrderItem> out = new List<OrderItem>();
        // ListPrice is left to default to the price book entry's price: the platform requires them to match.
        // UnitPrice carries the configured price (base, or a component's premium).
        PricebookEntry root = entries.get(RLM_MbpConfigService.rootSku());
        out.add(new OrderItem(
            OrderId = orderId, PricebookEntryId = root.Id, Product2Id = root.Product2Id, Quantity = 1,
            UnitPrice = priced.basePrice, Description = priced.summary
        ));
        for (RLM_MbpConfigService.Line ln : priced.lines) {
            if (ln.sku != null && ln.amount > 0) {
                PricebookEntry e = entries.get(ln.sku);
                out.add(new OrderItem(
                    OrderId = orderId, PricebookEntryId = e.Id, Product2Id = e.Product2Id, Quantity = 1,
                    UnitPrice = ln.amount, Description = ln.label + ': ' + ln.value
                ));
            }
        }
        if (priced.adapterSku != null) {
            PricebookEntry e = entries.get(priced.adapterSku);
            out.add(new OrderItem(
                OrderId = orderId, PricebookEntryId = e.Id, Product2Id = e.Product2Id, Quantity = 1,
                UnitPrice = 0, Description = 'In the box: ' + priced.adapter
            ));
        }
        return out;
    }

    private static Confirmation describe(RLM_MbpConfigService.Result priced, Map<String, String> c, String token) {
        Confirmation conf = new Confirmation();
        conf.token = token;
        conf.status = 'Draft';
        conf.summary = priced.summary;
        conf.currencyCode = priced.currencyCode;
        conf.total = priced.total;
        conf.adapter = priced.adapter;
        conf.selection = priced.selection;
        conf.lines = priced.lines;
        conf.contact = new Map<String, String>{
            'firstName' => c.get('firstName'), 'lastName' => c.get('lastName'), 'email' => c.get('email'),
            'phone' => c.get('phone'), 'company' => c.get('company')
        };
        return conf;
    }

    /** The site's own base URL, from the platform, never from the browser: it ends up in an email. */
    @TestVisible
    private static String baseUrl() {
        String base = Site.getBaseSecureUrl();
        if (String.isBlank(base)) {
            return null;
        }
        String prefix = Site.getPathPrefix();
        if (String.isNotBlank(prefix) && !base.endsWith(prefix)) {
            base += prefix;
        }
        return base.removeEnd('/');
    }
}
