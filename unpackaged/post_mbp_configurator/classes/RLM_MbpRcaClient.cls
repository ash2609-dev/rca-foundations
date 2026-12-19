/**
 * The only door from this package to the Revenue Cloud APIs.
 *
 * Product Discovery, Place Sales Transaction and the standard createOrdersFromQuote action are REST resources of this org, so the
 * calls go to the RLM_RcaApi Named Credential (the org's own My Domain, authenticated by the OAuth client
 * credentials flow of the RLM_MbpRcaClient external client app). That is what lets an anonymous site visitor, who has no API
 * session of their own, use the same APIs as a signed-in user: the credential, not the visitor, is the identity.
 *
 * Nothing here decides a rule or a price. It sends a request and returns what Revenue Cloud answered.
 */
public with sharing class RLM_MbpRcaClient {
    public class RcaException extends Exception {
    }

    @TestVisible
    private static final String BASE = 'callout:RLM_RcaApi/services/data/v68.0';

    /** POST a JSON body to a path under /services/data/v68.0 and return the parsed response object. */
    public static Map<String, Object> post(String path, Object body) {
        HttpRequest req = new HttpRequest();
        req.setEndpoint(BASE + path);
        req.setMethod('POST');
        req.setHeader('Content-Type', 'application/json');
        req.setHeader('Accept', 'application/json');
        req.setTimeout(120000);
        req.setBody(JSON.serialize(body));
        HttpResponse res = new Http().send(req);
        Object parsed = String.isBlank(res.getBody()) ? null : JSON.deserializeUntyped(res.getBody());
        if (res.getStatusCode() >= 300) {
            throw new RcaException('Revenue Cloud API ' + path + ' returned ' + res.getStatusCode() + ': ' + firstMessage(parsed));
        }
        if (parsed instanceof List<Object>) {
            // Invocable actions answer with a list, one entry per input.
            return new Map<String, Object>{ 'results' => parsed };
        }
        return parsed == null ? new Map<String, Object>() : (Map<String, Object>) parsed;
    }

    /** The API's own wording, for the log; the page shows a plain message instead. */
    @TestVisible
    private static String firstMessage(Object parsed) {
        if (parsed instanceof List<Object> && !((List<Object>) parsed).isEmpty()) {
            parsed = ((List<Object>) parsed)[0];
        }
        if (parsed instanceof Map<String, Object>) {
            Object m = ((Map<String, Object>) parsed).get('message');
            return m == null ? JSON.serialize(parsed) : String.valueOf(m);
        }
        return String.valueOf(parsed);
    }
}
