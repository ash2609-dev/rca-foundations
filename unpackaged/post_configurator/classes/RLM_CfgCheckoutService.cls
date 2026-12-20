/**
 * Turns the Revenue Cloud cart quote plus contact details into an Account, a Contact and an Order, and answers the thank-you page.
 *
 * Two steps, because Apex cannot call an API after writing records in the same request:
 *   1. prepareCustomer: validates the contact, finds or creates the Account and Contact, and attaches them to the cart quote.
 *      Records only, no callouts.
 *   2. placeOrder: asks Revenue Cloud to create the order from the cart quote (the standard createOrdersFromQuote action, the
 *      same action as the Create Order button on a quote), checks the order total against the priced cart, and sends the email.
 * The order is therefore what Revenue Cloud made of the configured quote: the bundle with its components, priced by the pricing
 * procedure. This class never prices anything and never writes an order line.
 *
 * Runs WITHOUT sharing, on purpose: the site is open to guests, who have no object access, so the records must be written in system
 * mode. That makes this the security-sensitive class, so it is narrow:
 *   - it only touches a quote whose Id AND secret token the caller holds (RLM_CfgCartStore.verify);
 *   - an existing Contact (matched by email) is reused and never updated from guest input, so a visitor cannot overwrite a
 *     customer's record;
 *   - the thank-you page shows what was SUBMITTED (kept on the quote), not a stored contact record, so knowing someone's email
 *     address does not reveal their stored details;
 *   - the order is found only by the random 128-bit token, never by order number;
 *   - a hidden form field and a per-email hourly limit blunt the obvious abuse.
 * There is no CAPTCHA. A site open to the internet should add one before real use.
 */
public without sharing class RLM_CfgCheckoutService {
    public class CheckoutException extends Exception {
    }

    public class Confirmation {
        @AuraEnabled public String orderNumber;
        @AuraEnabled public String token;
        @AuraEnabled public String status;
        @AuraEnabled public String summary;
        @AuraEnabled public String currencyCode;
        @AuraEnabled public Decimal total;
        @AuraEnabled public String productLabel;
        @AuraEnabled public String extrasLabel;
        @AuraEnabled public String senderName;
        /** Names of the components Revenue Cloud added besides the chosen options (for example the power adapter). */
        @AuraEnabled public List<String> extras = new List<String>();
        @AuraEnabled public Map<String, String> contact = new Map<String, String>();
        @AuraEnabled public Map<String, String> selection = new Map<String, String>();
        @AuraEnabled public List<RLM_CfgService.Line> lines = new List<RLM_CfgService.Line>();
        @AuraEnabled public Boolean emailSent = false;
    }

    private static final Pattern EMAIL_RE = Pattern.compile('^[A-Za-z0-9._%+\\-]+@[A-Za-z0-9.\\-]+\\.[A-Za-z]{2,}$');
    private static final Integer MAX_ORDERS_PER_EMAIL_PER_HOUR = 5;

    // ---- step 1: the customer ----------------------------------------------------------------------

    public static void prepareCustomer(String cartId, String token, Map<String, String> contactInput) {
        Map<String, String> c = cleanContact(contactInput);
        Quote cart = verified(cartId, token);
        throttle(c.get('email'), cart.Id);
        Savepoint sp = Database.setSavepoint();
        try {
            Contact con = contactFor(c);
            update new Quote(
                Id = cart.Id,
                QuoteAccountId = con.AccountId,
                ContactId = con.Id,
                Email = c.get('email'),
                Phone = c.get('phone'),
                Description = JSON.serialize(c)
            );
        } catch (Exception e) {
            Database.rollback(sp);
            System.debug(LoggingLevel.ERROR, 'Checkout (customer) failed: ' + e.getMessage() + ' ' + e.getStackTraceString());
            if (e instanceof CheckoutException) {
                throw e;
            }
            throw new CheckoutException('We could not save your details. Please try again in a moment.');
        }
    }

    // ---- step 2: the order -------------------------------------------------------------------------

    public static Confirmation placeOrder(String cartId, String token) {
        Quote cart = verified(cartId, token);
        if (String.isBlank(cart.Email)) {
            throw new CheckoutException('Please enter your contact details first.');
        }
        if (cart.Description.contains('"confirmation"')) {
            // A second click, or a retry after a slow answer: show the order that already exists.
            return getConfirmation(token);
        }
        Map<String, String> contact = (Map<String, String>) JSON.deserialize(cart.Description, Map<String, String>.class);
        RLM_CfgService.Result priced = RLM_CfgService.describeCart(cart.Id, token);

        Id orderId = createOrder(cart.Id);
        Order saved = [SELECT OrderNumber, TotalAmount, Status FROM Order WHERE Id = :orderId];
        if (saved.TotalAmount != priced.total) {
            delete saved;
            System.debug(LoggingLevel.ERROR, 'Order total ' + saved.TotalAmount + ' differs from the priced cart ' + priced.total);
            throw new CheckoutException('The order total did not match the configured price. Nothing was ordered.');
        }
        Confirmation conf = describe(priced, contact, token);
        conf.orderNumber = saved.OrderNumber;
        conf.status = saved.Status;
        // Outside any rollback: a mail problem must not undo an order that was saved.
        conf.emailSent = RLM_CfgOrderEmail.send(conf, baseUrl());
        update new Quote(Id = cart.Id, Description = JSON.serialize(new Map<String, Object>{ 'contact' => contact, 'confirmation' => conf }));
        return conf;
    }

    /** Ask Revenue Cloud for the order: the standard createOrdersFromQuote action, which answers with the new order's Id. */
    private static Id createOrder(Id quoteId) {
        Map<String, Object> resp = RLM_CfgRcaClient.post(
            '/actions/standard/createOrdersFromQuote',
            new Map<String, Object>{ 'inputs' => new List<Object>{ new Map<String, Object>{ 'quoteId' => quoteId } } }
        );
        List<Object> results = (List<Object>) resp.get('results');
        Map<String, Object> first = results == null || results.isEmpty() ? new Map<String, Object>() : (Map<String, Object>) results[0];
        Map<String, Object> out = (Map<String, Object>) first.get('outputValues');
        List<Object> ids = out == null ? null : (List<Object>) out.get('orderIds');
        if (first.get('isSuccess') != true || ids == null || ids.isEmpty()) {
            System.debug(LoggingLevel.ERROR, 'createOrdersFromQuote refused: ' + JSON.serialize(first));
            throw new CheckoutException('We could not place your order. Please try again in a moment.');
        }
        return (Id) ids[0];
    }

    // ---- thank-you page ----------------------------------------------------------------------------

    public static Confirmation getConfirmation(String token) {
        Quote cart = RLM_CfgCartStore.byToken(token);
        if (cart == null || String.isBlank(cart.Description)) {
            throw new CheckoutException('We could not find that order.');
        }
        List<Order> orders = [SELECT OrderNumber, Status FROM Order WHERE QuoteId = :cart.Id ORDER BY CreatedDate LIMIT 1];
        Map<String, Object> saved = (Map<String, Object>) JSON.deserializeUntyped(cart.Description);
        if (orders.isEmpty() || !saved.containsKey('confirmation')) {
            throw new CheckoutException('We could not find that order.');
        }
        Confirmation conf = (Confirmation) JSON.deserialize(JSON.serialize(saved.get('confirmation')), Confirmation.class);
        conf.orderNumber = orders[0].OrderNumber;
        conf.status = orders[0].Status;
        return conf;
    }

    // ---- pieces ------------------------------------------------------------------------------------

    private static Quote verified(String cartId, String token) {
        try {
            return RLM_CfgCartStore.verify(cartId, token);
        } catch (RLM_CfgService.ConfigException e) {
            throw new CheckoutException(e.getMessage());
        }
    }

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

    private static void throttle(String email, Id cartId) {
        String pattern = RLM_CfgCartStore.CART_PREFIX + '%';
        Datetime since = Datetime.now().addHours(-1);
        Integer recent = [SELECT COUNT() FROM Quote WHERE Email = :email AND Id != :cartId AND CreatedDate > :since AND Name LIKE :pattern];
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

    private static Confirmation describe(RLM_CfgService.Result priced, Map<String, String> c, String token) {
        Confirmation conf = new Confirmation();
        conf.token = token;
        conf.summary = priced.summary;
        conf.currencyCode = priced.currencyCode;
        conf.total = priced.total;
        conf.productLabel = priced.profile.label;
        conf.extrasLabel = priced.profile.extrasLabel;
        conf.senderName = priced.profile.emailSenderName;
        for (RLM_CfgService.Line x : priced.extras) {
            conf.extras.add(x.label);
        }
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
