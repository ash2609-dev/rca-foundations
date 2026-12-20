/**
 * Agent action, step 3 of taking an order in chat: ask Revenue Cloud to create the order from the held, priced cart.
 *
 * Same service as the website's Place order button, so the order, its total check, the confirmation email and the
 * "already ordered" protection are identical. Needs the customer saved first (RLM_AI_CfgCustomerAction), in an earlier
 * transaction. Do not run it for several carts in one call: each order is one callout after record writes.
 */
public with sharing class RLM_AI_CfgPlaceOrderAction {
    public class Request {
        @InvocableVariable(label='Cart Id' required=true)
        public String cartId;
        @InvocableVariable(label='Cart token' required=true)
        public String cartToken;
    }

    public class Response {
        @InvocableVariable(label='Placed')
        public Boolean placed;
        @InvocableVariable(label='Order number')
        public String orderNumber;
        @InvocableVariable(label='Summary')
        public String summary;
        @InvocableVariable(label='Total price')
        public Decimal totalPrice;
        @InvocableVariable(label='Currency')
        public String currencyCode;
        @InvocableVariable(label='Confirmation email sent')
        public Boolean emailSent;
        @InvocableVariable(label='Message' description='Plain-language problem when not placed.')
        public String message;
    }

    @InvocableMethod(label='Place order from held quote' description='Creates the Revenue Cloud order from the held cart and emails the confirmation.' category='Revenue Cloud')
    public static List<Response> place(List<Request> requests) {
        List<Response> out = new List<Response>();
        for (Request r : requests) {
            Response resp = new Response();
            try {
                RLM_CfgCheckoutService.Confirmation c = RLM_CfgCheckoutService.placeOrder(r.cartId, r.cartToken);
                resp.placed = true;
                resp.orderNumber = c.orderNumber;
                resp.summary = c.summary;
                resp.totalPrice = c.total;
                resp.currencyCode = c.currencyCode;
                resp.emailSent = c.emailSent;
            } catch (Exception e) {
                resp.placed = false;
                resp.message = e instanceof RLM_CfgCheckoutService.CheckoutException ? e.getMessage() : 'The order could not be placed. Please try again.';
            }
            out.add(resp);
        }
        return out;
    }
}
