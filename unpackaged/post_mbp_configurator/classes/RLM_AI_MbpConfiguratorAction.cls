/**
 * Agent action: price a MacBook Pro PROLED XDR configuration, or find the best one for stated needs.
 *
 * Calls RLM_MbpConfigService, the same service the community page uses, so the agent quotes the same
 * price the customer sees and refuses the same invalid combinations. The agent supplies whatever the
 * customer said (any attribute value, a minimum memory or storage, a budget, a goal); blank fields
 * are left to the service. Output is plain text and numbers: no record Ids.
 */
public with sharing class RLM_AI_MbpConfiguratorAction {
    public class Request {
        @InvocableVariable(label='Screen size' description='14-inch or 16-inch')
        public String screenSize;
        @InvocableVariable(label='Chip' description='M5 Pro or M5 Max')
        public String chip;
        @InvocableVariable(label='CPU cores' description='15-core or 18-core')
        public String cpuCores;
        @InvocableVariable(label='GPU cores' description='16-core, 20-core, 32-core or 40-core')
        public String gpuCores;
        @InvocableVariable(label='Unified memory' description='24GB, 36GB, 48GB, 64GB or 128GB')
        public String unifiedMemory;
        @InvocableVariable(label='Storage' description='1TB, 2TB, 4TB or 8TB')
        public String storage;
        @InvocableVariable(label='Display glass' description='Standard or Nano-texture')
        public String displayGlass;
        @InvocableVariable(label='Finish' description='Space Black or Silver')
        public String finish;
        @InvocableVariable(label='Minimum memory (GB)' description='Smallest unified memory the customer will accept. Recommend mode only.')
        public Integer minMemoryGb;
        @InvocableVariable(label='Minimum storage (TB)' description='Smallest storage the customer will accept. Recommend mode only.')
        public Integer minStorageTb;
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
        @InvocableVariable(label='Power adapter in the box')
        public String powerAdapter;
        @InvocableVariable(label='Configuration' description='The selection as JSON, to pass to the page link or to a later quote step.')
        public String configurationJson;
    }

    @InvocableMethod(label='Configure MacBook Pro PROLED XDR' description='Price or recommend a MacBook Pro with PROLED XDR display. Applies the same rules and prices as the website configurator.' category='Revenue Cloud')
    public static List<Response> configure(List<Request> requests) {
        List<Response> out = new List<Response>();
        try {
            for (Request r : requests) {
                out.add(one(r));
            }
        } finally {
            // Priced carts are throw-away: removed once every request has had its API calls.
            RLM_MbpConfigService.cleanUp();
        }
        return out;
    }

    private static Response one(Request r) {
        Response resp = new Response();
        Map<String, String> given = new Map<String, String>{
            'screen_size' => r.screenSize, 'chip' => r.chip, 'cpu_cores' => r.cpuCores, 'gpu_cores' => r.gpuCores,
            'unified_memory' => r.unifiedMemory, 'storage' => r.storage, 'display_glass' => r.displayGlass, 'finish' => r.finish
        };
        for (String k : new List<String>(given.keySet())) {
            if (String.isBlank(given.get(k))) {
                given.remove(k);
            }
        }
        try {
            RLM_MbpConfigService.Result res;
            if (r.mode == 'recommend') {
                RLM_MbpConfigService.Requirements req = new RLM_MbpConfigService.Requirements();
                req.fixed = given;
                req.minMemoryGb = r.minMemoryGb;
                req.minStorageTb = r.minStorageTb;
                req.maxBudget = r.maxBudget;
                req.goal = r.goal;
                res = RLM_MbpConfigService.recommend(req);
                if (res == null) {
                    resp.found = false;
                    resp.summary = 'No MacBook Pro PROLED XDR configuration meets those needs. Relax the budget, memory or storage minimum.';
                    return resp;
                }
            } else {
                res = RLM_MbpConfigService.evaluate(given, false);
            }
            resp.found = true;
            resp.validAsRequested = res.valid;
            resp.summary = res.summary;
            resp.totalPrice = res.total;
            resp.currencyCode = res.currencyCode;
            resp.powerAdapter = res.adapter;
            resp.adjustments = String.join(res.changes, ' ');
            List<String> lines = new List<String>();
            for (RLM_MbpConfigService.Line ln : res.lines) {
                lines.add(ln.label + ': ' + ln.value + (ln.amount > 0 ? ' (+' + ln.amount.format() + ')' : ' (included)'));
            }
            resp.breakdown = String.join(lines, '; ');
            resp.configurationJson = JSON.serialize(res.selection);
        } catch (Exception e) {
            resp.found = false;
            resp.summary = 'Could not configure the MacBook Pro: ' + e.getMessage();
        }
        return resp;
    }
}
