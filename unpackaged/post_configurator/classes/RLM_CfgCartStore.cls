/**
 * Reads and removes the Revenue Cloud quote that holds a visitor's configuration (the "cart").
 *
 * Runs WITHOUT sharing, on purpose and narrowly: a site visitor has no object access, yet the page must show
 * what Revenue Cloud saved on their cart quote. It
 *   - only ever opens a quote whose Name carries the cart token the caller holds (verify), so a guessed Id opens nothing;
 *   - reads lines and attributes (what Revenue Cloud produced) and never writes them: every change goes through the Place Sales
 *     Transaction API, which is what runs the configuration rules and pricing;
 *   - deletes only a quote that passed verify.
 */
public without sharing class RLM_CfgCartStore {
    public static final String CART_PREFIX = 'Web cart ';
    private static final Pattern TOKEN_RE = Pattern.compile('^[0-9a-f]{32}$');

    public class Root {
        public Id productId;
        public String productCode;
        public String productName;
        public RLM_CfgProfile.Info profile;
        public Id entryId;
        public Id pricebookId;
        public Id accountId;
    }

    public class AttrRow {
        public Id id;
        public String name;
        public String value;
        public Id picklistValueId;
    }

    public class LineRow {
        public Id id;
        public Id parentId;
        public String code;
        public String name;
        public Decimal quantity;
        public Decimal netUnitPrice;
        public List<AttrRow> attrs = new List<AttrRow>();
    }

    /** Test seam: the standard price book and the real SKU are not visible to a test. */
    @TestVisible
    private static Root rootOverride;

    /** The root product with its price book entry and the account that owns its carts. A new product needs only its ProductCode. */
    public static Root root(String productCode) {
        if (rootOverride != null) {
            return rootOverride;
        }
        if (String.isBlank(productCode)) {
            throw new RLM_CfgService.ConfigException('No product was chosen for this page.');
        }
        // A test cannot see the standard price book through a Pricebook2.IsStandard filter; the platform names it for tests.
        Id standard = Test.isRunningTest() ? Test.getStandardPricebookId() : [SELECT Id FROM Pricebook2 WHERE IsStandard = TRUE LIMIT 1].Id;
        List<PricebookEntry> pbe = [
            SELECT Id, Product2Id, Product2.Name, Pricebook2Id
            FROM PricebookEntry
            WHERE Product2.ProductCode = :productCode AND Pricebook2Id = :standard AND IsActive = TRUE
            LIMIT 1
        ];
        if (pbe.isEmpty()) {
            throw new RLM_CfgService.ConfigException('That product is not in the catalog (code ' + productCode + ').');
        }
        RLM_CfgProfile.Info profile = RLM_CfgProfile.forProduct(productCode, pbe[0].Product2.Name);
        String accountName = profile.cartAccountName;
        List<Account> acct = [SELECT Id FROM Account WHERE Name = :accountName ORDER BY CreatedDate LIMIT 1];
        if (acct.isEmpty()) {
            throw new RLM_CfgService.ConfigException('Set-up is incomplete: the "' + accountName + '" account is missing.');
        }
        Root r = new Root();
        r.productId = pbe[0].Product2Id;
        r.productCode = productCode;
        r.productName = pbe[0].Product2.Name;
        r.profile = profile;
        r.entryId = pbe[0].Id;
        r.pricebookId = pbe[0].Pricebook2Id;
        r.accountId = acct[0].Id;
        return r;
    }

    /** Test seams: a test cannot create bundle lines with attributes, and needs to know the token the cart will carry. */
    @TestVisible
    private static String tokenOverride;
    @TestVisible
    private static List<LineRow> readOverride;

    public static String newToken() {
        if (tokenOverride != null) {
            return tokenOverride;
        }
        return EncodingUtil.convertToHex(Crypto.generateAesKey(128));
    }

    /** The cart quote, only when Id and token belong together. */
    public static Quote verify(String cartId, String token) {
        if (String.isBlank(cartId) || String.isBlank(token) || !TOKEN_RE.matcher(token).matches()) {
            throw new RLM_CfgService.ConfigException('Your session has expired. Please start again.');
        }
        Id qid;
        try {
            qid = (Id) cartId;
        } catch (Exception e) {
            throw new RLM_CfgService.ConfigException('Your session has expired. Please start again.');
        }
        String name = CART_PREFIX + token;
        List<Quote> q = [SELECT Id, Name, Status, Description, Email FROM Quote WHERE Id = :qid AND Name = :name LIMIT 1];
        if (q.isEmpty()) {
            throw new RLM_CfgService.ConfigException('Your session has expired. Please start again.');
        }
        return q[0];
    }

    /** The cart found by its token alone (the thank-you page). */
    public static Quote byToken(String token) {
        if (String.isBlank(token) || !TOKEN_RE.matcher(token).matches()) {
            return null;
        }
        String name = CART_PREFIX + token;
        List<Quote> q = [SELECT Id, Name, Status, Description, Email FROM Quote WHERE Name = :name LIMIT 1];
        return q.isEmpty() ? null : q[0];
    }

    /** Every line of the quote with its attributes, root first. */
    public static List<LineRow> read(Id quoteId) {
        if (readOverride != null) {
            return readOverride;
        }
        List<LineRow> rows = new List<LineRow>();
        Map<Id, LineRow> byId = new Map<Id, LineRow>();
        for (QuoteLineItem li : [
            SELECT Id, Quantity, NetUnitPrice, Product2.Name, Product2.ProductCode
            FROM QuoteLineItem
            WHERE QuoteId = :quoteId
            ORDER BY CreatedDate, Id
        ]) {
            LineRow r = new LineRow();
            r.id = li.Id;
            r.code = li.Product2.ProductCode;
            r.name = li.Product2.Name;
            r.quantity = li.Quantity;
            r.netUnitPrice = li.NetUnitPrice == null ? 0 : li.NetUnitPrice;
            byId.put(li.Id, r);
            rows.add(r);
        }
        for (QuoteLineItem li : [SELECT Id, ParentQuoteLineItemId FROM QuoteLineItem WHERE QuoteId = :quoteId]) {
            byId.get(li.Id).parentId = li.ParentQuoteLineItemId;
        }
        for (QuoteLineItemAttribute a : [
            SELECT Id, QuoteLineItemId, AttributeName, AttributeValue, AttributePicklistValueId
            FROM QuoteLineItemAttribute
            WHERE QuoteLineItem.QuoteId = :quoteId
        ]) {
            AttrRow ar = new AttrRow();
            ar.id = a.Id;
            ar.name = a.AttributeName;
            ar.value = a.AttributeValue;
            ar.picklistValueId = a.AttributePicklistValueId;
            byId.get(a.QuoteLineItemId).attrs.add(ar);
        }
        return rows;
    }

    public static void remove(Id quoteId) {
        String pattern = CART_PREFIX + '%';
        delete [SELECT Id FROM Quote WHERE Id = :quoteId AND Name LIKE :pattern];
    }
}
