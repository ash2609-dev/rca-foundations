/**
 * Agent action, step 1 of taking an order in chat: price a configuration and HOLD it as a Revenue Cloud cart quote.
 *
 * The price action (RLM_AI_CfgPriceAction) throws its carts away; this one keeps the cart so the next two
 * actions can attach the customer and place the order. It returns the cart Id and secret token, which the agent keeps
 * in variables and never says aloud: whoever holds both can order that cart, exactly as on the website.
 */
public with sharing class RLM_AI_CfgHoldQuoteAction {
    public class Request {
        @InvocableVariable(label='Product code' description='ProductCode of the product being ordered.' required=true)
        public String productCode;
        @InvocableVariable(label='Configuration' description='The configurationJson returned by the price action.' required=true)
        public String configurationJson;
    }

    public class Response {
        @InvocableVariable(label='Held' description='False when the configuration could not be priced and held.')
        public Boolean held;
        @InvocableVariable(label='Cart Id' description='Internal. Pass to the next actions. Never show to the customer.')
        public String cartId;
        @InvocableVariable(label='Cart token' description='Internal secret. Pass to the next actions. Never show to the customer.')
        public String cartToken;
        @InvocableVariable(label='Summary' description='Configuration and total price in one sentence.')
        public String summary;
        @InvocableVariable(label='Total price')
        public Decimal totalPrice;
        @InvocableVariable(label='Currency')
        public String currencyCode;
        @InvocableVariable(label='Message' description='Plain-language problem when not held.')
        public String message;
    }

    @InvocableMethod(label='Hold a product quote' description='Prices the configuration with Revenue Cloud and keeps it as a cart, ready for the customer details and the order.' category='Revenue Cloud')
    public static List<Response> hold(List<Request> requests) {
        List<Response> out = new List<Response>();
        for (Request r : requests) {
            out.add(one(r));
        }
        return out;
    }

    private static Response one(Request r) {
        Response resp = new Response();
        try {
            Map<String, String> given = new Map<String, String>();
            if (String.isNotBlank(r.configurationJson)) {
                Map<String, Object> parsed = (Map<String, Object>) JSON.deserializeUntyped(r.configurationJson);
                for (String k : parsed.keySet()) {
                    Object v = parsed.get(k);
                    if (v != null && String.isNotBlank(String.valueOf(v))) {
                        given.put(k, String.valueOf(v));
                    }
                }
            }
            RLM_CfgService.Result res = RLM_CfgService.evaluate(r.productCode, given, true);
            resp.held = true;
            resp.cartId = res.cartId;
            resp.cartToken = res.cartToken;
            resp.summary = res.summary;
            resp.totalPrice = res.total;
            resp.currencyCode = res.currencyCode;
        } catch (Exception e) {
            System.debug(LoggingLevel.ERROR, 'Hold quote failed: ' + e.getMessage());
            resp.held = false;
            resp.message = 'The quote could not be prepared. Please try again in a moment.';
        }
        return resp;
    }
}
