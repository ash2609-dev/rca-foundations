/**
 * The order confirmation email. Built from the Confirmation the customer sees, so the email and the
 * thank-you page always say the same thing. Every customer-supplied value is HTML-escaped.
 */
public with sharing class RLM_CfgOrderEmail {
    public static final String THANK_YOU_PATH = '/thank-you';

    /** Sends the email; false (never an exception) when it could not be sent, so a mail problem cannot undo an order. */
    public static Boolean send(RLM_CfgCheckoutService.Confirmation conf, String baseUrl) {
        try {
            Messaging.SingleEmailMessage m = build(conf, baseUrl);
            List<Messaging.SendEmailResult> res = Messaging.sendEmail(new List<Messaging.SingleEmailMessage>{ m }, false);
            return res[0].isSuccess();
        } catch (Exception e) {
            System.debug(LoggingLevel.WARN, 'Order confirmation email not sent: ' + e.getMessage());
            return false;
        }
    }

    public static Messaging.SingleEmailMessage build(RLM_CfgCheckoutService.Confirmation conf, String baseUrl) {
        Messaging.SingleEmailMessage m = new Messaging.SingleEmailMessage();
        m.setToAddresses(new List<String>{ conf.contact.get('email') });
        m.setSubject('Your ' + conf.productLabel + ' order ' + conf.orderNumber);
        m.setSenderDisplayName(conf.senderName);
        m.setSaveAsActivity(false);
        m.setUseSignature(false);
        String link = linkFor(conf, baseUrl);
        m.setPlainTextBody(plain(conf, link));
        m.setHtmlBody(html(conf, link));
        return m;
    }

    private static String linkFor(RLM_CfgCheckoutService.Confirmation conf, String baseUrl) {
        return String.isBlank(baseUrl) ? null : baseUrl + THANK_YOU_PATH + '?t=' + conf.token;
    }

    private static String money(RLM_CfgCheckoutService.Confirmation conf, Decimal amount) {
        return conf.currencyCode + ' ' + amount.setScale(2).format();
    }

    private static String plain(RLM_CfgCheckoutService.Confirmation conf, String link) {
        List<String> out = new List<String>();
        out.add('Hello ' + conf.contact.get('firstName') + ',');
        out.add('');
        out.add('Thank you for your order. Your order number is ' + conf.orderNumber + '.');
        out.add('');
        for (RLM_CfgService.Line ln : conf.lines) {
            out.add(ln.label + ': ' + ln.value + (ln.amount > 0 ? ' (+' + money(conf, ln.amount) + ')' : ''));
        }
        if (!conf.extras.isEmpty()) {
            out.add(conf.extrasLabel + ': ' + String.join(conf.extras, ', '));
        }
        out.add('');
        out.add('Total: ' + money(conf, conf.total));
        out.add('');
        out.add('Contact: ' + conf.contact.get('firstName') + ' ' + conf.contact.get('lastName') + ', ' + conf.contact.get('email'));
        if (link != null) {
            out.add('');
            out.add('View your order: ' + link);
        }
        return String.join(out, '\n');
    }

    private static String html(RLM_CfgCheckoutService.Confirmation conf, String link) {
        String rows = '';
        for (RLM_CfgService.Line ln : conf.lines) {
            rows += '<tr><td style="padding:4px 12px 4px 0;color:#6e6e73">' + e(ln.label) + '</td><td style="padding:4px 0">' + e(ln.value) +
                (ln.amount > 0 ? ' <span style="color:#6e6e73">(+' + e(money(conf, ln.amount)) + ')</span>' : '') + '</td></tr>';
        }
        String body = '<div style="font-family:-apple-system,Segoe UI,Arial,sans-serif;color:#1d1d1f;max-width:560px">' +
            '<p>Hello ' + e(conf.contact.get('firstName')) + ',</p>' +
            '<p>Thank you for your order.</p>' +
            '<p style="font-size:13px;color:#6e6e73;margin-bottom:0">Order number</p>' +
            '<p style="font-size:26px;font-weight:700;margin-top:0">' + e(conf.orderNumber) + '</p>' +
            '<table style="border-collapse:collapse;font-size:14px">' + rows + '</table>' +
            (conf.extras.isEmpty() ? '' : '<p style="font-size:14px">' + e(conf.extrasLabel) + ': ' + e(String.join(conf.extras, ', ')) + '</p>') +
            '<p style="font-size:18px"><b>Total ' + e(money(conf, conf.total)) + '</b></p>' +
            '<p style="font-size:14px;color:#6e6e73">Contact: ' + e(conf.contact.get('firstName') + ' ' + conf.contact.get('lastName')) + ', ' +
            e(conf.contact.get('email')) + '</p>';
        if (link != null) {
            body += '<p><a href="' + e(link) + '">View your order</a></p>';
        }
        return body + '</div>';
    }

    private static String e(String s) {
        return s == null ? '' : s.escapeHtml4();
    }
}
