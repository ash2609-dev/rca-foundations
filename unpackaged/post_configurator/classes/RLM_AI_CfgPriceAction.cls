/**
 * Agent action: price a configuration of any catalog product, or find the best one for stated needs.
 *
 * Calls RLM_CfgService, the same service the community page uses, so the agent quotes the same price the customer sees and
 * refuses the same invalid combinations. The action knows no product: the agent names the root product by code and passes
 * choices as "attribute=value" pairs, using the attribute and option names RLM_AI_CfgDescribeAction returned. Attributes and
 * options are matched ignoring case and punctuation. Output is plain text and numbers: no record Ids.
 */
public with sharing class RLM_AI_CfgPriceAction {
    public class Request {
        @InvocableVariable(label='Product code' description='ProductCode of the product being configured.' required=true)
        public String productCode;
        @InvocableVariable(label='Choices' description='What the customer chose, as attribute=value pairs separated by semicolons, for example "Screen size=16-inch; Storage=2TB". Only what the customer said.')
        public String choices;
        @InvocableVariable(label='Minimums' description='Smallest acceptable number per attribute, as attribute=number pairs separated by semicolons, for example "Memory=32; Storage=2". Recommend mode only.')
        public String minimums;
        @InvocableVariable(label='Maximum budget' description='Highest total price the customer will pay. Recommend mode only.')
        public Decimal maxBudget;
        @InvocableVariable(label='Goal' description='cheapest or performance. Recommend mode only. Default cheapest.')
        public String goal;
        @InvocableVariable(label='Mode' description='price to price exactly what was given; recommend to find the best configuration for the needs. Default price.')
        public String mode;
    }

    public class Response {
        @InvocableVariable(label='Found' description='False when no configuration meets the stated needs.')
        public Boolean found;
        @InvocableVariable(label='Valid as requested' description='False when the requested combination was invalid and was adjusted.')
        public Boolean validAsRequested;
        @InvocableVariable(label='Summary' description='Configuration and total price in one sentence.')
        public String summary;
        @InvocableVariable(label='Price breakdown' description='One line per attribute with its price premium.')
        public String breakdown;
        @InvocableVariable(label='Adjustments made' description='What was changed to make the configuration valid.')
        public String adjustments;
        @InvocableVariable(label='Total price')
        public Decimal totalPrice;
        @InvocableVariable(label='Currency')
        public String currencyCode;
        @InvocableVariable(label='Included items' description='Components Revenue Cloud added besides the chosen options.')
        public String includedItems;
        @InvocableVariable(label='Configuration' description='The selection as JSON, to pass to the hold-quote action.')
        public String configurationJson;
    }

    @InvocableMethod(label='Price a configurable product' description='Prices a configuration of a Revenue Cloud product, or recommends one for stated needs. Applies the same rules and prices as the website configurator.' category='Revenue Cloud')
    public static List<Response> configure(List<Request> requests) {
        List<Response> out = new List<Response>();
        try {
            for (Request r : requests) {
                out.add(one(r));
            }
        } finally {
            // Priced carts are throw-away: removed once every request has had its API calls.
            RLM_CfgService.cleanUp();
        }
        return out;
    }

    /** "a=b; c=d" (or one pair per line, or "a: b") to a map. Blank pieces are ignored. */
    @TestVisible
    private static Map<String, String> pairs(String text) {
        Map<String, String> out = new Map<String, String>();
        if (String.isBlank(text)) {
            return out;
        }
        for (String piece : text.split('[;\\n]')) {
            Integer at = piece.indexOf('=') >= 0 ? piece.indexOf('=') : piece.indexOf(':');
            if (at > 0 && at < piece.length() - 1) {
                String k = piece.substring(0, at).trim();
                String v = piece.substring(at + 1).trim();
                if (String.isNotBlank(k) && String.isNotBlank(v)) {
                    out.put(k, v);
                }
            }
        }
        return out;
    }

    private static Response one(Request r) {
        Response resp = new Response();
        try {
            RLM_CfgService.Result res;
            Map<String, String> given = pairs(r.choices);
            if (r.mode == 'recommend') {
                RLM_CfgService.Requirements req = new RLM_CfgService.Requirements();
                req.fixed = given;
                for (String k : pairs(r.minimums).keySet()) {
                    req.minimums.put(k, Decimal.valueOf(pairs(r.minimums).get(k).replaceAll('[^0-9.]', '')));
                }
                req.maxBudget = r.maxBudget;
                req.goal = r.goal;
                res = RLM_CfgService.recommend(r.productCode, req);
                if (res == null) {
                    resp.found = false;
                    resp.summary = 'No configuration meets those needs. Relax the budget or a minimum.';
                    return resp;
                }
            } else {
                res = RLM_CfgService.evaluate(r.productCode, given, false);
            }
            resp.found = true;
            resp.validAsRequested = res.valid;
            resp.summary = res.summary;
            resp.totalPrice = res.total;
            resp.currencyCode = res.currencyCode;
            List<String> extras = new List<String>();
            for (RLM_CfgService.Line x : res.extras) {
                extras.add(x.label);
            }
            resp.includedItems = String.join(extras, ', ');
            resp.adjustments = String.join(res.changes, ' ');
            List<String> lines = new List<String>();
            for (RLM_CfgService.Line ln : res.lines) {
                lines.add(ln.label + ': ' + ln.value + (ln.amount > 0 ? ' (+' + ln.amount.format() + ')' : ' (included)'));
            }
            resp.breakdown = String.join(lines, '; ');
            resp.configurationJson = JSON.serialize(res.selection);
        } catch (Exception e) {
            System.debug(LoggingLevel.ERROR, 'Price action failed: ' + e.getMessage());
            resp.found = false;
            // A ConfigException is written for customers (unknown option, product missing); anything else is not shown.
            resp.summary = e instanceof RLM_CfgService.ConfigException ? e.getMessage() : 'The price could not be worked out. Please try again in a moment.';
        }
        return resp;
    }
}
