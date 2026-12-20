/**
 * Agent action: what can be chosen for a product. Lists each attribute with its options as Product Discovery returns them, so
 * the agent asks only about real choices and uses the exact names the price action expects. Read-only: no cart is created.
 */
public with sharing class RLM_AI_CfgDescribeAction {
    public class Request {
        @InvocableVariable(label='Product code' description='ProductCode of the product.' required=true)
        public String productCode;
    }

    public class Response {
        @InvocableVariable(label='Found')
        public Boolean found;
        @InvocableVariable(label='Product' description='The product name to use in conversation.')
        public String productLabel;
        @InvocableVariable(label='Choices' description='One line per attribute: name, then its options in order.')
        public String choices;
        @InvocableVariable(label='Message' description='Plain-language problem when not found.')
        public String message;
    }

    @InvocableMethod(label='Describe a configurable product' description='Lists the attributes and options a customer can choose for a Revenue Cloud product.' category='Revenue Cloud')
    public static List<Response> describe(List<Request> requests) {
        List<Response> out = new List<Response>();
        for (Request r : requests) {
            Response resp = new Response();
            try {
                RLM_CfgService.Model m = RLM_CfgService.loadModel(r.productCode);
                List<String> lines = new List<String>();
                for (RLM_CfgService.Attr a : m.attrs) {
                    lines.add(a.label + ': ' + String.join(a.valueOrder, ', '));
                }
                resp.found = true;
                resp.productLabel = m.profile.label;
                resp.choices = String.join(lines, '\n');
            } catch (Exception e) {
                System.debug(LoggingLevel.ERROR, 'Describe action failed: ' + e.getMessage());
                resp.found = false;
                resp.message = e instanceof RLM_CfgService.ConfigException ? e.getMessage() : 'The product could not be read. Please try again.';
            }
            out.add(resp);
        }
        return out;
    }
}
