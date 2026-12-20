/**
 * Agent action, step 2 of taking an order in chat: save who is buying (Account, Contact) on the held cart.
 *
 * Records only, no callouts, so it must run in its own transaction before the order action: the agent calls it as a
 * separate action. A reused Contact is never updated from what was typed in chat (see RLM_CfgCheckoutService).
 */
public with sharing class RLM_AI_CfgCustomerAction {
    public class Request {
        @InvocableVariable(label='Cart Id' required=true)
        public String cartId;
        @InvocableVariable(label='Cart token' required=true)
        public String cartToken;
        @InvocableVariable(label='First name' required=true)
        public String firstName;
        @InvocableVariable(label='Last name' required=true)
        public String lastName;
        @InvocableVariable(label='Email' required=true)
        public String email;
        @InvocableVariable(label='Phone')
        public String phone;
        @InvocableVariable(label='Company')
        public String company;
    }

    public class Response {
        @InvocableVariable(label='Saved')
        public Boolean saved;
        @InvocableVariable(label='Message' description='Plain-language problem when not saved.')
        public String message;
    }

    @InvocableMethod(label='Save order customer' description='Attaches the buyer (account and contact) to the held cart. Run before placing the order.' category='Revenue Cloud')
    public static List<Response> save(List<Request> requests) {
        List<Response> out = new List<Response>();
        for (Request r : requests) {
            Response resp = new Response();
            try {
                RLM_CfgCheckoutService.prepareCustomer(
                    r.cartId,
                    r.cartToken,
                    new Map<String, String>{
                        'firstName' => r.firstName, 'lastName' => r.lastName, 'email' => r.email, 'phone' => r.phone, 'company' => r.company
                    }
                );
                resp.saved = true;
            } catch (Exception e) {
                resp.saved = false;
                // CheckoutException messages are written for customers; anything else is not shown.
                resp.message = e instanceof RLM_CfgCheckoutService.CheckoutException ? e.getMessage() : 'The details could not be saved. Please try again.';
            }
            out.add(resp);
        }
        return out;
    }
}
